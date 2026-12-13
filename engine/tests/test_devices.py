"""Devices: the hardware the Vulkan probe finds, and which of it the available Runtimes can use.

The probe and nvidia-smi are replaced by the fake's scripts here (tests/fakes), so that the
Engine sees GPUs, drivers and failures this machine doesn't have.
"""

import importlib.util
import os
import shutil
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import (
    AMD,
    CPU_TYPE_UUID,
    GPU_UUID,
    NVIDIA,
    hello_devices,
    physical_device,
    probe_output,
)
from gpu_memory import NVIDIA_SMI
from job_requests import assert_job_failed, job_run, run_job, write_image
from package_folders import FAKE_SPARE_RUNTIME, fake_model, model_manifest, write_package

type StartEngine = Callable[..., EngineProcess]


@pytest.mark.parametrize("probe", ["crash", "hang"])
def test_a_probe_that_crashes_or_hangs_leaves_the_engine_running_without_gpus(
    start_engine_with_fake: StartEngine, tmp_path: Path, probe: str
):
    started = time.monotonic()
    engine = start_engine_with_fake(vulkan_probe=probe)

    devices = hello_devices(engine)

    # The probe's timeout is 10 s; a hung probe must not hold up the Engine much longer.
    assert time.monotonic() - started < 30
    assert devices["gpu"] == {
        "id": "gpu",
        "kind": "gpu",
        "status": "unusable",
        "reason": {"code": "detection_failed", "params": {}},
    }
    assert devices["cpu"]["status"] == "usable"
    write_image(tmp_path / "input.png", 8, 8)
    _, response = run_job(engine, job_run(tmp_path))
    assert_valid(response, "JobRunResponse")


def test_the_engine_reports_each_gpu_the_probe_finds_by_its_hardware_ids(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    probe = probe_output(
        tmp_path,
        physical_device(),
        physical_device(CPU_TYPE_UUID, type="cpu", vendor_id=0x10005, name="llvmpipe"),
    )
    engine = start_engine_with_fake(vulkan_probe=probe)

    devices = hello_devices(engine)

    assert devices[GPU_UUID] == {
        "id": GPU_UUID,
        "kind": "gpu",
        "name": "AMD Radeon RX 6800",
        "memory_bytes": 16 * 2**30,
        "vendor_id": AMD,
        "device_id": 0x73BF,
        "status": "usable",
    }
    # A physical device of type CPU, such as a software renderer, isn't a Device.
    assert set(devices) == {GPU_UUID, "cpu"}


def test_a_probe_that_finds_no_gpu_says_so(start_engine_with_fake: StartEngine, tmp_path: Path):
    engine = start_engine_with_fake(vulkan_probe=probe_output(tmp_path))

    devices = hello_devices(engine)

    assert devices["gpu"]["reason"] == {"code": "no_gpu", "params": {}}


def test_a_gpu_that_no_available_runtime_can_use_is_unusable_with_the_runtimes_reason(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, physical_device()),
        runtime_cpu_only=1,
        spare_runtime_broken=1,
    )

    devices = hello_devices(engine)

    assert devices[GPU_UUID]["status"] == "unusable"
    assert devices[GPU_UUID]["reason"] == {"code": "no_cuda", "params": {}}
    assert devices["cpu"]["status"] == "usable"


def test_without_an_available_runtime_no_device_is_usable(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    if _torch_installed():
        pytest.skip("PyTorch is installed, so a Runtime is available")
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, physical_device()),
        runtime_broken=1,
        spare_runtime_broken=1,
    )

    devices = hello_devices(engine)

    for device_id in (GPU_UUID, "cpu"):
        assert devices[device_id]["status"] == "unusable"
        assert devices[device_id]["reason"] == {"code": "runtime_unavailable", "params": {}}


def test_a_job_whose_model_and_device_share_no_runtime_fails_with_model_unavailable(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    # The GPU is usable, but only through the spare Runtime, and the Model has weights for
    # the fake Runtime only, which can use only the CPU.
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, physical_device()), runtime_cpu_only=1
    )
    write_image(tmp_path / "input.png", 8, 8)
    assert hello_devices(engine)[GPU_UUID]["status"] == "usable"

    _, response = run_job(engine, job_run(tmp_path, device=GPU_UUID))

    assert_job_failed(response, "model_unavailable")
    _, response = run_job(engine, job_run(tmp_path, 2, device="cpu"))
    assert_valid(response, "JobRunResponse")


def test_a_job_runs_on_a_runtime_that_can_use_its_device(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    # The Model prefers the fake Runtime, which can't use the GPU; on the GPU it runs on the
    # spare Runtime instead.
    both = {"fake": ["weights/a.bin"], FAKE_SPARE_RUNTIME: ["weights/b.bin"]}
    models = [fake_model("fake_x2", 2, weights=both)]
    write_package(packages_dir, *model_manifest(models=models))
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, physical_device()), runtime_cpu_only=1
    )
    write_image(tmp_path / "input.png", 8, 8)

    _, response = run_job(engine, job_run(tmp_path, device=GPU_UUID))

    assert_valid(response, "JobRunResponse")


@pytest.mark.parametrize(
    ("driver", "status"), [("560.94", "unusable"), ("570.65", "usable"), ("591.44", "usable")]
)
def test_an_nvidia_driver_older_than_pytorch_needs_makes_the_gpu_unusable_for_pytorch_only(
    start_engine_with_fake: StartEngine, tmp_path: Path, driver: str, status: str
):
    if not _torch_installed():
        pytest.skip("PyTorch isn't installed: uv sync --group torch-cuda")
    if not NVIDIA_SMI.is_file():
        pytest.skip("The Engine runs nvidia-smi only when it is installed")
    gpu = physical_device(vendor_id=NVIDIA, device_id=0x2F04, name="NVIDIA GeForce RTX 5070")
    smi = tmp_path / "smi.txt"
    smi.write_text(f"GPU-{GPU_UUID}, {driver}\n", encoding="utf-8")
    fake_tools = {"vulkan_probe": probe_output(tmp_path, gpu), "nvidia_smi": smi}

    only_torch = hello_devices(
        start_engine_with_fake(**fake_tools, runtime_broken=1, spare_runtime_broken=1)
    )
    with_fake = hello_devices(start_engine_with_fake(**fake_tools))

    assert only_torch[GPU_UUID]["status"] == status
    assert only_torch[GPU_UUID]["driver_version"] == driver
    if status == "unusable":
        assert only_torch[GPU_UUID]["reason"] == {
            "code": "driver_too_old",
            "params": {"found": driver, "required": "570.65"},
        }
    assert with_fake[GPU_UUID]["status"] == "usable"


def _torch_installed() -> bool:
    return importlib.util.find_spec("torch") is not None


@pytest.mark.parametrize("where", ["working folder", "PATH"])
def test_the_engine_loads_no_dll_by_bare_name_from_its_working_folder_or_path(
    start_engine_with_fake: StartEngine, tmp_path: Path, where: str
):
    """ncnn loads a Vulkan driver by bare name when the Vulkan loader fails to load, which
    Windows' default search would look for in the working folder and PATH."""
    planted = tmp_path / "planted"
    planted.mkdir()
    dll = planted / "mintmancer_planted.dll"
    shutil.copyfile(Path(os.environ["SystemRoot"]) / "System32" / "version.dll", dll)
    path = os.pathsep.join([str(planted), os.environ.get("PATH", "")])
    options: dict[str, Any] = (
        {"cwd": planted} if where == "working folder" else {"env": {"PATH": path}}
    )

    logs = []
    for name in (dll.name, dll):  # By its full path, the DLL does load.
        engine = start_engine_with_fake(runtime_loads_dll=name, **options)
        hello_devices(engine)
        assert engine.close()[0] == 0
        logs.append(engine.log())

    assert f"Fake Runtime: {dll.name} not found" in logs[0]
    assert f"{dll.name} loaded" in logs[1]
