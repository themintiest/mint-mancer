"""The precision PyTorch computes in: FP16 on a GPU that is fast at it, FP32 elsewhere, and FP32
again for a tile that FP16 can't hold.

Marked `gpu`: run with `uv run pytest -m gpu` on a machine with an NVIDIA GPU and PyTorch.
The Models here are tiny RRDBNets made by the tests, except where the development Packages
are named.
"""

import math
import re
from collections.abc import Callable
from pathlib import Path

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import NVIDIA, hello_devices
from gpu_memory import (
    largest_tile_pixels,
    memory_held_elsewhere,
    memory_used,
    peak_memory_used,
    require_torch,
)
from job_requests import assert_job_failed, assert_no_output, job_run, read_image, run_job
from output_comparison import assert_matches
from package_folders import LICENSE_TEXT, model_manifest, write_package
from real_models import copy_dev_package, install_dev_package, install_ncnn, write_sample
from tiny_rrdbnet import tiny_rrdbnet_x2_weights

pytestmark = pytest.mark.gpu

type StartEngine = Callable[..., EngineProcess]

MODEL = "tiny_rrdbnet_x2"
# Its compute capability says that it has fast FP16, but PyTorch gets NaN from it.
GTX_16 = {"cuda_capability": "7.5", "cuda_name": "NVIDIA GeForce GTX 1660 Ti"}
# Scales of tiny_rrdbnet_x2's weights that give values past FP16's largest, 65504, inside the
# network only: FP32 holds them, and the output is an ordinary image.
OVERFLOWS_FP16 = {
    "conv_first": 2000,
    "conv_body": 2000,
    "conv_up1": 1e-3,
    "conv_up2": 1e-3,
    "conv_last": 30,
}
# The same, with weights that are past it themselves.
WEIGHTS_OVERFLOW_FP16 = {"conv_first": 4e6, "conv_up1": 1e-3, "conv_up2": 1e-3, "conv_last": 30}
TILE_SIZE = re.compile(r"Tiled: tile size (\d+) px")
FELL_BACK = "running it again in FP32"
# FP16 against FP32 measured at least 57.9 dB on four photos.
MIN_PSNR = 50.0
OLD_GPU = "6.1"  # A compute capability from before fast FP16.


def install_tiny(packages_dir: Path, model_id: str = MODEL, **scales: float) -> None:
    require_torch()
    models = [
        {
            "id": model_id,
            "architecture": "realesrgan",
            "native_scale": 2,
            "content_type": "photo",
            "license": {"id": "MIT", "files": ["LICENSE.txt"]},
            "weights": {"torch": ["tiny_x2.pth"]},
        }
    ]
    files = {"LICENSE.txt": LICENSE_TEXT, "tiny_x2.pth": tiny_rrdbnet_x2_weights(**scales)}
    write_package(
        packages_dir, *model_manifest(model_id.replace("_", "-"), models=models, files=files)
    )


def nvidia_gpu(engine: EngineProcess) -> str:
    for id, device in hello_devices(engine).items():
        if device.get("vendor_id") == NVIDIA and device["status"] == "usable":
            return id
    pytest.skip("No usable NVIDIA GPU")


@pytest.mark.parametrize(
    ("gpu_reported", "precision"),
    [
        ({}, "FP16"),
        ({"cuda_capability": "7.0"}, "FP16"),
        ({"cuda_capability": OLD_GPU}, "FP32"),
        (GTX_16, "FP32"),
        ({**GTX_16, "cuda_name": "nvidia geforce gtx 1650 with max-q design"}, "FP32"),
    ],
)
def test_pytorch_computes_in_fp16_only_on_a_gpu_that_is_fast_at_it(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    gpu_reported: dict[str, str],
    precision: str,
):
    install_tiny(packages_dir)
    engine = start_engine_with_fake(packages=packages_dir, **gpu_reported)
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 48)

    for request_id, device in enumerate((gpu, "cpu"), start=1):
        _, response = run_job(engine, job_run(tmp_path, request_id, model=MODEL, device=device))
        assert_valid(response, "JobRunResponse")

    assert f"PyTorch network loaded on {gpu} in {precision}" in engine.log()
    assert "PyTorch network loaded on cpu in FP32" in engine.log()
    assert FELL_BACK not in engine.log()


@pytest.mark.parametrize(
    ("gpu_reported", "runtime"),
    [
        ({"cuda_capability": "7.0"}, "torch"),
        ({"cuda_capability": OLD_GPU}, "ncnn"),
        (GTX_16, "ncnn"),
    ],
)
def test_pytorch_goes_before_ncnn_only_on_a_gpu_with_fast_fp16(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    gpu_reported: dict[str, str],
    runtime: str,
):
    """The real Runtimes, with a Model that has weights for both."""
    require_torch()
    import_paths = install_ncnn(packages_dir, model_package=None)
    copy_dev_package(packages_dir, "realesrgan-x4plus")
    engine = start_engine_with_fake(
        packages=packages_dir, import_paths=import_paths, **gpu_reported
    )
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 48)

    request = job_run(tmp_path, model="RealESRGAN_x4plus", target_scale=4, device=gpu)
    _, response = run_job(engine, request)

    assert_valid(response, "JobRunResponse")
    assert f" on {gpu}, Runtime {runtime}\n" in engine.log()


@pytest.mark.parametrize(
    "scales",
    [
        pytest.param(OVERFLOWS_FP16, id="values"),
        pytest.param(WEIGHTS_OVERFLOW_FP16, id="weights"),
    ],
)
def test_a_tile_that_overflows_fp16_is_run_again_in_fp32(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    scales: dict[str, float],
):
    install_tiny(packages_dir, **scales)
    engine = start_engine_with_fake(packages=packages_dir)
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 48)
    outputs = []

    for request_id, device in enumerate(("cpu", gpu, gpu), start=1):
        _, response = run_job(engine, job_run(tmp_path, request_id, model=MODEL, device=device))
        assert_valid(response, "JobRunResponse")
        outputs.append(read_image(tmp_path / "output.png").astype(int))

    # Once a network has overflowed it stays in FP32, so the second Job doesn't fall back.
    assert engine.log().count(FELL_BACK) == 1
    assert outputs[0].std() > 5, "The expected output is flat, so it can't show a fault"
    for output in outputs[1:]:
        assert np.abs(output - outputs[0]).max() <= 2
    # The second Job's tiles are sized for FP32, which takes three times the memory.
    _, in_fp16, in_fp32 = (int(size) for size in TILE_SIZE.findall(engine.log()))
    assert in_fp32 < 0.7 * in_fp16


def test_a_tile_planned_for_fp16_that_wouldnt_fit_in_fp32_is_split(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    """Windows would let PyTorch spill into system memory, which is very slow, instead of
    failing, so the tile must be sized again before it runs in FP32."""
    install_tiny(packages_dir, **OVERFLOWS_FP16)
    engine = start_engine_with_fake(packages=packages_dir)
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 290, 290)

    # PyTorch's CUDA context takes some of this. One tile of the image needs 0.6 GiB in FP16,
    # and about all that is left in FP32.
    with memory_held_elsewhere(gpu, leave_free=int(2.3 * 2**30)):
        progress, response = run_job(engine, job_run(tmp_path, model=MODEL, device=gpu))

    assert_valid(response, "JobRunResponse")
    assert engine.log().count(FELL_BACK) == 1
    assert len(progress) > 1


def test_after_a_fallback_every_model_loaded_on_that_gpu_starts_in_fp32(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    """A GPU whose FP16 is faulty fails on every Model, so the Engine doesn't try again until
    it restarts."""
    install_tiny(packages_dir, **OVERFLOWS_FP16)
    install_tiny(packages_dir, "tiny_other")
    engine = start_engine_with_fake(packages=packages_dir)
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 48)

    for request_id, model in enumerate(("tiny_other", MODEL, "tiny_other", MODEL), start=1):
        _, response = run_job(engine, job_run(tmp_path, request_id, model=model, device=gpu))
        assert_valid(response, "JobRunResponse")

    loaded = re.findall(rf"PyTorch network loaded on {gpu} in (FP\d+)", engine.log())
    assert loaded == ["FP16", "FP16", "FP32", "FP32"]
    assert engine.log().count(FELL_BACK) == 1


def test_a_model_that_fails_in_fp32_too_doesnt_keep_others_out_of_fp16(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    """Its weights are at fault, not the GPU's FP16."""
    install_tiny(packages_dir, conv_last=float("nan"))
    install_tiny(packages_dir, "tiny_other")
    engine = start_engine_with_fake(packages=packages_dir)
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 48)

    _, failed = run_job(engine, job_run(tmp_path, 1, model=MODEL, device=gpu))
    _, response = run_job(engine, job_run(tmp_path, 2, model="tiny_other", device=gpu))

    assert_job_failed(failed, "internal")
    assert_valid(response, "JobRunResponse")
    assert engine.log().count(f"PyTorch network loaded on {gpu} in FP16") == 2


def test_running_out_of_memory_while_moving_to_fp32_leaves_the_network_usable(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    install_tiny(packages_dir, **OVERFLOWS_FP16)
    engine = start_engine_with_fake(packages=packages_dir, cuda_oom_at_weight=5)
    gpu = nvidia_gpu(engine)
    write_sample(tmp_path / "input.png", 96, 64)

    # The first Job backs off to smaller tiles and moves to FP32 again.
    for request_id in (1, 2):
        _, response = run_job(engine, job_run(tmp_path, request_id, model=MODEL, device=gpu))
        assert_valid(response, "JobRunResponse")

    assert engine.log().count("Out of memory at tile size") == 1
    assert engine.log().count(FELL_BACK) == 2


@pytest.mark.parametrize("device_kind", ["gpu", "cpu"])
def test_a_tile_that_isnt_finite_in_fp32_either_fails_the_job(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path, device_kind: str
):
    install_tiny(packages_dir, conv_last=float("nan"))
    engine = start_engine_with_fake(packages=packages_dir)
    device = nvidia_gpu(engine) if device_kind == "gpu" else "cpu"
    write_sample(tmp_path / "input.png", 64, 48)

    _, response = run_job(engine, job_run(tmp_path, model=MODEL, device=device))

    assert_job_failed(response, "internal")
    assert "NonFiniteOutput" in engine.log()
    assert_no_output(tmp_path)


REAL_ESRGAN = ("RealESRGAN_x4plus", "realesrgan-x4plus")
SPAN = ("4xNomos8k_span_otf_medium", "span-nomos8k-otf-medium")


@pytest.mark.parametrize("model", [REAL_ESRGAN, SPAN], ids=lambda m: m[0])
def test_fp16_matches_fp32(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    model: tuple[str, str],
):
    """The same image as one tile in each precision, on the same GPU."""
    model_id, package = model
    install_dev_package(packages_dir, package)
    write_sample(tmp_path / "input.png", 400, 300)
    outputs = []

    for capability in (OLD_GPU, "7.0"):
        engine = start_engine_with_fake(packages=packages_dir, cuda_capability=capability)
        request = job_run(tmp_path, model=model_id, target_scale=4, device=nvidia_gpu(engine))
        progress, response = run_job(engine, request)
        assert_valid(response, "JobRunResponse")
        if len(progress) > 1:
            pytest.skip("Too little free GPU memory for one tile")
        outputs.append(read_image(tmp_path / "output.png"))
        engine.close()

    assert_matches(outputs[1], outputs[0], MIN_PSNR)


@pytest.mark.parametrize(
    ("model", "capability", "registered_kib"),
    [
        pytest.param(REAL_ESRGAN, "7.0", 8, id="realesrgan-fp16"),
        pytest.param(REAL_ESRGAN, OLD_GPU, 26, id="realesrgan-fp32"),
        pytest.param(SPAN, "7.0", 2.25, id="span-fp16"),
        pytest.param(SPAN, OLD_GPU, 4.25, id="span-fp32"),
    ],
)
def test_a_job_uses_at_most_its_registered_gpu_memory_per_pixel(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    model: tuple[str, str],
    capability: str,
    registered_kib: float,
):
    """The GPU memory a Job takes over the Model's own, per input pixel of its largest tile."""
    model_id, package = model
    install_dev_package(packages_dir, package)
    engine = start_engine_with_fake(packages=packages_dir, cuda_capability=capability)
    gpu = nvidia_gpu(engine)
    image_side = 1200
    write_sample(tmp_path / "input.png", 64, 64)
    run_job(engine, job_run(tmp_path, 1, model=model_id, target_scale=4, device=gpu))
    write_sample(tmp_path / "input.png", image_side, image_side)

    baseline = memory_used(gpu)
    with peak_memory_used(gpu) as peak:
        request = job_run(tmp_path, 2, model=model_id, target_scale=1, device=gpu)
        progress, response = run_job(engine, request)

    assert_valid(response, "JobRunResponse")
    side = math.isqrt(progress[0]["params"]["done"])
    assert side**2 == progress[0]["params"]["done"] and side < image_side
    per_pixel = (peak.value - baseline) / largest_tile_pixels(image_side, side) / 1024
    print(f"KiB per pixel: registered {registered_kib}, measured {per_pixel:.2f}")  # noqa: T201  # for the record, with `pytest -s`
    # Close to it too, or the tiles would be needlessly small.
    assert 0.75 * registered_kib <= per_pixel <= registered_kib, per_pixel
