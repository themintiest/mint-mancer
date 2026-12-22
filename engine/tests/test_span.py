"""SPAN on PyTorch with the real 4xNomos8k_span_otf_medium Model, on the CUDA and CPU Devices.

Marked `gpu`: run with `uv run pytest -m gpu` on a machine with an NVIDIA GPU, PyTorch
(`uv sync --group torch-cuda`) and the development Model package
(`uv run python scripts/build_model_packages.py`). Each test installs that Model package
into its own temporary packages folder, and is skipped when PyTorch or the package is
missing (see real_models.py).
"""

import math
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
from conftest import EngineProcess, assert_valid
from gpu_memory import cuda_device, memory_free, memory_held_elsewhere, memory_total
from job_requests import HELLO, job_run, read_image, run_job
from real_models import assert_upscaled, install_dev_package, write_sample

pytestmark = pytest.mark.gpu

type StartEngine = Callable[..., EngineProcess]

MODEL = "4xNomos8k_span_otf_medium"
# tiled()'s share of a GPU's free memory that its first tile may plan to use.
GPU_MEMORY_SHARE = 0.5
# Below this side, a tile is sized by another limit instead, which counts its context.
SMALLEST_SIDE_FROM_ITS_SHARE = 290
# What the Engine logs when a tile runs out of memory and it backs off.
RAN_OUT = "Out of memory at tile size"


@pytest.fixture
def span_packages(packages_dir: Path) -> Path:
    """A packages folder with the development Model package of 4xNomos8k_span_otf_medium."""
    return install_dev_package(packages_dir, "span-nomos8k-otf-medium")


def run(
    engine: EngineProcess, tmp_path: Path, request_id: int, device: str, target_scale: int = 4
) -> list[Any]:
    """Run a Job on `input.png` and return its progress notifications."""
    request = job_run(tmp_path, request_id, model=MODEL, target_scale=target_scale, device=device)
    progress, response = run_job(engine, request)
    assert_valid(response, "JobRunResponse")
    return progress


def test_hello_reports_the_span_model_usable(start_engine: StartEngine, span_packages: Path):
    response = start_engine(span_packages).request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    model = next(m for m in response["result"]["models"] if m["id"] == MODEL)
    assert model["status"] == "usable"
    assert model["architecture"] == "span"
    assert model["runtimes"] == ["torch"]
    assert model["native_scale"] == 4


@pytest.mark.parametrize("device_kind", ["cuda", "cpu"])
def test_a_job_upscales_with_the_span_model(
    start_engine: StartEngine, span_packages: Path, tmp_path: Path, device_kind: str
):
    engine = start_engine(span_packages)
    device = cuda_device(engine) if device_kind == "cuda" else "cpu"
    # Wider than one CPU tile, so the image is split into tiles on the CPU.
    source = write_sample(tmp_path / "input.png", 300, 64)

    run(engine, tmp_path, 1, device)

    assert_upscaled(read_image(tmp_path / "output.png"), source, 4)


def test_its_bytes_per_pixel_are_its_measured_memory_use_per_pixel(
    start_engine: StartEngine, span_packages: Path, tmp_path: Path
):
    """Measures the Device memory a tile uses per input pixel, and reads back the estimate
    the Engine sizes its first tile with: the Model's bytes per pixel in the registry."""
    cuda = cuda_device(start_engine(span_packages))
    measured = memory_per_pixel(start_engine, span_packages, tmp_path, cuda)

    registered = registered_bytes_per_pixel(start_engine(span_packages), tmp_path, cuda)

    # Never less than the measurement, so that the first tile fits, and not much more. The
    # measurement leaves out what doesn't grow with the tile, so a tile's peak, which
    # test_torch_precision.py measures, is higher.
    print(f"KiB per pixel: registered {registered / 1024:.2f}, measured {measured / 1024:.2f}")  # noqa: T201  # for the record, with `pytest -s`
    assert measured <= registered < 1.2 * measured, (measured, registered)


def memory_per_pixel(start: StartEngine, packages: Path, tmp_path: Path, cuda: str) -> float:
    """The extra memory a tile needs per extra input pixel.

    PyTorch is allowed a fixed amount of the GPU's memory, and a Job on a square image
    either runs in one tile or runs out of memory and backs off to smaller tiles. For two
    allowances, the largest square that fits in one tile is found; the difference between
    the allowances over the difference between the squares' areas leaves out what doesn't
    grow with the tile, such as the Model's weights.
    """
    total = memory_total(cuda)
    largest = {}
    for allowance in (int(0.75 * 2**30), int(1.75 * 2**30)):
        engine = start(
            packages,
            {"PYTORCH_CUDA_ALLOC_CONF": f"per_process_memory_fraction:{allowance / total}"},
        )
        largest[allowance] = largest_side_in_one_tile(engine, tmp_path, cuda)
    (small, small_side), (large, large_side) = sorted(largest.items())
    return (large - small) / (large_side**2 - small_side**2)


def largest_side_in_one_tile(engine: EngineProcess, tmp_path: Path, cuda: str) -> int:
    """The largest side, to within 2 px, of a square image that a Job upscales in one tile.

    Progress is reported once per tile, so a Job that backed off reports more than once,
    and the Engine logs that it ran out of memory. A Job split into tiles from the start,
    because the GPU's free memory was too little for one, would measure the free memory
    instead. The log is shared by every Engine of a test, so only the lines a Job added
    count. The output is kept at the input's size (Target scale 1), as it isn't looked at.
    """
    fits, too_large = 64, 1024
    request_id = 0
    while too_large - fits > 2:
        side = (fits + too_large) // 2
        write_sample(tmp_path / "input.png", side, side)
        request_id += 1
        ran_out_before = engine.log().count(RAN_OUT)
        progress = run(engine, tmp_path, request_id, cuda, target_scale=1)
        if len(progress) == 1:
            fits = side
        elif engine.log().count(RAN_OUT) > ran_out_before:
            too_large = side
        else:
            pytest.skip(f"Too little free GPU memory for one tile of {side} px")
    # Both ends moved, so the answer lies inside the range searched.
    assert 64 < fits < 1022, fits
    return fits


def registered_bytes_per_pixel(engine: EngineProcess, tmp_path: Path, cuda: str) -> float:
    """The bytes per pixel the Engine sizes its first tile with, read back from that tile.

    With under 2 GiB of the GPU free, the first tile is smaller than the image, and its side
    is the square root of the free memory's planned share over the bytes per pixel. A Job's
    first progress report counts the input pixels of its first tile.
    """
    write_sample(tmp_path / "input.png", 64, 64)
    # The Model and PyTorch's CUDA context are loaded before the free memory is taken.
    run(engine, tmp_path, 1, cuda, target_scale=1)
    write_sample(tmp_path / "input.png", 800, 800)

    with memory_held_elsewhere(cuda, leave_free=2 * 2**30):
        free = memory_free(cuda)
        progress = run(engine, tmp_path, 2, cuda, target_scale=1)

    side = math.isqrt(progress[0]["params"]["done"])
    assert side**2 == progress[0]["params"]["done"]
    assert SMALLEST_SIDE_FROM_ITS_SHARE <= side < 800, (side, free)
    return free * GPU_MEMORY_SHARE / side**2
