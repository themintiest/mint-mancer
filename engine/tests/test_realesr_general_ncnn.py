"""realesr-general-x4v3 (SRVGGNetCompact) on ncnn: the real Model, with the ncnn weights that
`scripts/build_model_packages.py` makes from Real-ESRGAN's PyTorch checkpoint.

The tests that aren't marked `gpu` run in CI, on the CPU, as test_realesrgan_ncnn.py's do.
"""

import math
from collections.abc import Callable
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import hello_devices
from gpu_memory import largest_tile_pixels, memory_used, peak_memory_used
from job_requests import HELLO, job_run, read_image, run_job
from output_comparison import assert_matches
from PIL import Image
from real_models import install_ncnn, write_sample

type StartEngine = Callable[..., EngineProcess]

MODEL = "realesr-general-x4v3"
# The Engine's figure for this Model on Vulkan.
REGISTERED_GPU_BYTES_PER_PIXEL = 6 * 1024
REFERENCES = Path(__file__).resolve().parent / "references"
# How closely ncnn's 8-bit output matches PyTorch's. On the CPU both compute in FP32: they
# differ by at most one level. On Vulkan ncnn computes in FP16: 58 dB on a software driver.
CPU_MIN_PSNR = 50.0
VULKAN_MIN_PSNR = 45.0


def reference(width: int) -> np.ndarray:
    """PyTorch's output, as one tile, for the sample of `width` x 40: see references/README.md."""
    path = REFERENCES / f"realesr_general_x4v3_{width}x40.png"
    return np.asarray(Image.open(path).convert("RGB"))


def run(engine: EngineProcess, tmp_path: Path, device: str, request_id: int = 1) -> list[Any]:
    progress, response = run_job(
        engine, job_run(tmp_path, request_id, model=MODEL, target_scale=4, device=device)
    )
    assert_valid(response, "JobRunResponse")
    return progress


def test_the_engine_reports_the_model_usable_on_ncnn(start_engine: StartEngine, packages_dir: Path):
    import_paths = install_ncnn(packages_dir, MODEL)

    response = start_engine(packages_dir, import_paths=import_paths).request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    model = next(m for m in response["result"]["models"] if m["id"] == MODEL)
    assert model["status"] == "usable"
    assert model["runtimes"] == ["ncnn"]
    assert model["native_scale"] == 4


@pytest.mark.parametrize(("width", "tiles"), [(200, "one"), (600, "several")])
def test_the_model_on_the_cpu_matches_pytorch(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path, width: int, tiles: str
):
    """The converted weights against PyTorch's output of the original checkpoint, on one tile
    for the arithmetic alone, and on several with their seams."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir, MODEL))
    write_sample(tmp_path / "input.png", width, 40)

    progress = run(engine, tmp_path, "cpu")

    assert (len(progress) == 1) is (tiles == "one")
    assert_matches(read_image(tmp_path / "output.png"), reference(width), CPU_MIN_PSNR)


def usable_gpu(engine: EngineProcess) -> str:
    for id, device in hello_devices(engine).items():
        if device["kind"] == "gpu" and device["status"] == "usable":
            return id
    pytest.skip("No usable GPU")


@pytest.mark.gpu
def test_the_model_on_vulkan_matches_pytorch(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir, MODEL))
    gpu = usable_gpu(engine)
    write_sample(tmp_path / "input.png", 600, 40)

    run(engine, tmp_path, gpu)

    assert_matches(read_image(tmp_path / "output.png"), reference(600), VULKAN_MIN_PSNR)


@pytest.mark.gpu
def test_the_model_on_vulkan_uses_at_most_its_registered_memory_per_pixel(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    """As test_realesrgan_ncnn.py measures RealESRGAN_x4plus."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir, MODEL))
    gpu = usable_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 64)
    run(engine, tmp_path, gpu)  # The network is loaded and its pools emptied.
    write_sample(tmp_path / "input.png", 2500, 2500)

    baseline = memory_used(gpu)
    with peak_memory_used(gpu) as peak:
        progress = run(engine, tmp_path, gpu, request_id=2)

    side = math.isqrt(progress[0]["params"]["done"])
    assert side**2 == progress[0]["params"]["done"] and side < 2500
    per_pixel = (peak.value - baseline) / largest_tile_pixels(2500, side)
    assert per_pixel <= REGISTERED_GPU_BYTES_PER_PIXEL, per_pixel
