"""Real-ESRGAN on PyTorch with the real RealESRGAN_x4plus Model, on the CUDA and CPU Devices.

Marked `gpu`: run with `uv run pytest -m gpu` on a machine with an NVIDIA GPU, PyTorch
(`uv sync --group torch-cuda`) and the development Model package
(`uv run python scripts/build_model_packages.py`). Each test installs that Model package
into its own temporary packages folder, and is skipped when PyTorch or the package is
missing (see real_models.py).
"""

from collections.abc import Callable
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from gpu_memory import cuda_device, memory_used, require_torch
from job_requests import HELLO, job_run, read_image, run_job
from package_folders import LICENSE_TEXT, model_manifest, write_package
from PIL import Image
from real_models import assert_upscaled, install_dev_package, write_sample
from tiny_rrdbnet import tiny_rrdbnet_x2_weights

pytestmark = pytest.mark.gpu

type StartEngine = Callable[..., EngineProcess]

MODEL = "RealESRGAN_x4plus"
# PyTorch's own setting: the share of the GPU's memory the Engine's PyTorch may allocate.
# Above it PyTorch raises the same out-of-memory error as a full GPU.
SMALL_MEMORY_SHARE = {"PYTORCH_CUDA_ALLOC_CONF": "per_process_memory_fraction:0.05"}


@pytest.fixture
def realesrgan_packages(packages_dir: Path) -> Path:
    """A packages folder with the development Model package of RealESRGAN_x4plus installed."""
    return install_dev_package(packages_dir, "realesrgan-x4plus")


def run(engine: EngineProcess, tmp_path: Path, request_id: int, device: str, **kw: Any) -> Any:
    _, response = run_job(
        engine, job_run(tmp_path, request_id, model=MODEL, target_scale=4, device=device, **kw)
    )
    assert_valid(response, "JobRunResponse")
    return response


def test_hello_reports_realesrgan_x4plus_usable(
    start_engine: StartEngine, realesrgan_packages: Path
):
    response = start_engine(realesrgan_packages).request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    model = next(m for m in response["result"]["models"] if m["id"] == MODEL)
    assert model["status"] == "usable"
    assert model["architecture"] == "realesrgan"
    assert "torch" in model["runtimes"]


@pytest.mark.parametrize("device_kind", ["cuda", "cpu"])
def test_a_job_upscales_with_realesrgan_x4plus(
    start_engine: StartEngine, realesrgan_packages: Path, tmp_path: Path, device_kind: str
):
    engine = start_engine(realesrgan_packages)
    device = cuda_device(engine) if device_kind == "cuda" else "cpu"
    # Wider than one CPU tile, so the image is split into tiles on the CPU.
    source = write_sample(tmp_path / "input.png", 300, 64)

    run(engine, tmp_path, 1, device)

    assert_upscaled(read_image(tmp_path / "output.png"), source, 4)


def test_jobs_on_another_device_load_the_model_again_and_agree(
    start_engine: StartEngine, realesrgan_packages: Path, tmp_path: Path
):
    engine = start_engine(realesrgan_packages)
    cuda = cuda_device(engine)
    write_sample(tmp_path / "input.png", 160, 96)
    outputs = {}

    for request_id, device in enumerate([cuda, "cpu", "cpu"], start=1):
        run(engine, tmp_path, request_id, device)
        outputs[device] = read_image(tmp_path / "output.png").astype(int)

    log = engine.log()
    assert log.count(f"Loading Model {MODEL} on {cuda}") == 1
    assert log.count(f"Loading Model {MODEL} on cpu") == 1
    assert log.count(f"Model {MODEL} is already loaded on cpu") == 1
    # Measured: a mean difference of about 0.06 (0-255 scale) between the two Devices.
    assert np.abs(outputs[cuda] - outputs["cpu"]).mean() < 0.5


def test_out_of_memory_on_the_gpu_backs_off_to_smaller_tiles(
    start_engine: StartEngine, realesrgan_packages: Path, tmp_path: Path
):
    # The first tile is sized for the GPU's free memory, far more than the small share
    # allowed here, so it runs out of memory and the tiles shrink until they fit.
    engine = start_engine(realesrgan_packages, SMALL_MEMORY_SHARE)
    cuda = cuda_device(engine)
    source = write_sample(tmp_path / "input.png", 600, 400)

    run(engine, tmp_path, 1, cuda)

    assert "Out of memory at tile size" in engine.log()
    assert_upscaled(read_image(tmp_path / "output.png"), source, 4)


def test_the_engine_gives_back_the_gpu_memory_its_tiles_used(
    start_engine: StartEngine, realesrgan_packages: Path, tmp_path: Path
):
    engine = start_engine(realesrgan_packages)
    cuda = cuda_device(engine)
    write_sample(tmp_path / "input.png", 64, 64)
    # The Engine now holds its Model and PyTorch's CUDA context, and nothing for its tiles.
    run(engine, tmp_path, 1, cuda)
    before = memory_used(cuda)
    # One tile of 700 px, whose working memory is several GB.
    write_sample(tmp_path / "input.png", 700, 700)

    run(engine, tmp_path, 2, cuda)

    # The rest is left to other programs and the next Job's snapshot of free memory. The
    # tile's output alone takes 90 MiB.
    held = (memory_used(cuda) - before) / 2**20
    print(f"MiB held after the Job: {held:.0f}")  # noqa: T201  # for the record, with `pytest -s`
    if "largest tile 700x700 px" not in engine.log():
        pytest.skip("Too little free GPU memory for one tile of 700 px")
    assert held < 60


def test_an_rrdbnet_model_of_another_shape_runs_with_the_same_implementation(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    """An x2 RRDBNet with fewer, narrower blocks: its sizes come from its weights alone."""
    require_torch()
    weights = tiny_rrdbnet_x2_weights()
    models = [
        {
            "id": "tiny_rrdbnet_x2",
            "architecture": "realesrgan",
            "native_scale": 2,
            "content_type": "photo",
            "license": {"id": "MIT", "files": ["LICENSE.txt"]},
            "weights": {"torch": ["tiny_x2.pth"]},
        }
    ]
    files = {"LICENSE.txt": LICENSE_TEXT, "tiny_x2.pth": weights}
    write_package(packages_dir, *model_manifest("tiny-rrdbnet", models=models, files=files))
    engine = start_engine(packages_dir)
    # Odd sides, which pixel-unshuffle can't take without padding.
    Image.new("RGB", (37, 23), (200, 40, 90)).save(tmp_path / "input.png")

    _, response = run_job(
        engine, job_run(tmp_path, model="tiny_rrdbnet_x2", target_scale=2, device="cpu")
    )

    assert_valid(response, "JobRunResponse")
    assert read_image(tmp_path / "output.png").shape == (46, 74, 3)
