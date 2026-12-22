"""Which Runtime a Job runs on when its Model has weights for both PyTorch and ncnn. The fake
upscaler stands in for both Runtimes (tests/fakes), and the Engine's log names the one used.
"""

from collections.abc import Callable
from pathlib import Path

import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import GPU_UUID, NVIDIA, physical_device, probe_output
from job_requests import job_run, run_job, write_image
from package_folders import fake_model, model_manifest, write_package

type StartEngine = Callable[..., EngineProcess]


@pytest.mark.parametrize(
    ("device", "runtimes", "expected"),
    [
        pytest.param(GPU_UUID, "torch_fast", "torch", id="gpu-pytorch-fast"),
        # A GPU without fast FP16, on which PyTorch computes in FP32.
        pytest.param(GPU_UUID, "torch_slow", "ncnn", id="gpu-pytorch-slow"),
        # The basic install has no PyTorch.
        pytest.param(GPU_UUID, "no_torch", "ncnn", id="gpu-no-pytorch"),
        pytest.param("cpu", "torch_fast", "ncnn", id="cpu"),
    ],
)
@pytest.mark.parametrize("listed_first", ["torch", "ncnn"])
def test_a_model_with_weights_for_both_runs_on_the_preferred_runtime(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    device: str,
    runtimes: str,
    expected: str,
    listed_first: str,
):
    weights = {"torch": ["weights/a.pth"], "ncnn": ["weights/a.param", "weights/a.bin"]}
    if listed_first == "ncnn":
        weights = dict(reversed(weights.items()))
    models = [fake_model("fake_x2", 2, weights=weights)]
    write_package(packages_dir, *model_manifest(models=models))
    gpu = physical_device(vendor_id=NVIDIA, name="NVIDIA GeForce")
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, gpu), real_runtimes=runtimes
    )
    write_image(tmp_path / "input.png", 8, 8)

    _, response = run_job(engine, job_run(tmp_path, device=device))

    assert_valid(response, "JobRunResponse")
    assert f" on {device}, Runtime {expected}\n" in engine.log()


def test_without_ncnn_weights_a_job_runs_on_pytorch_even_where_it_is_slow(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    models = [fake_model("fake_x2", 2, weights={"torch": ["weights/a.pth"]})]
    write_package(packages_dir, *model_manifest(models=models))
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, physical_device(vendor_id=NVIDIA)),
        real_runtimes="torch_slow",
    )
    write_image(tmp_path / "input.png", 8, 8)

    _, response = run_job(engine, job_run(tmp_path, device=GPU_UUID))

    assert_valid(response, "JobRunResponse")
    assert "Runtime torch\n" in engine.log()
