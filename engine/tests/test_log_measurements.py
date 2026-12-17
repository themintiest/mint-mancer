"""What the log records of each Job for checks on machines without Python, where the log,
shared through Copy diagnostics, is the only record: the Runtime a Job runs on and each
GPU's driver.
"""

from collections.abc import Callable
from pathlib import Path

import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import GPU_UUID, NVIDIA, physical_device, probe_output
from gpu_memory import NVIDIA_SMI, nvidia_smi_uuids
from job_requests import HELLO, job_run, run_job, write_image

type StartEngine = Callable[..., EngineProcess]

INTEL = 0x8086
AMD = 0x1002


def test_the_job_line_names_the_runtime(start_engine_with_fake: StartEngine, tmp_path: Path):
    engine = start_engine_with_fake()
    write_image(tmp_path / "input.png", 8, 8)

    _, response = run_job(engine, job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    assert "Job job-1: input.png -> output.png with fake_x2 on cpu, Runtime fake" in engine.log()


@pytest.mark.parametrize(
    ("vendor_id", "driver_version", "decoded"),
    [
        # NVIDIA: 10.8.8.6 bits.
        pytest.param(NVIDIA, (591 << 22) | (44 << 14) | (3 << 6) | 2, "591.44.3.2", id="nvidia"),
        # Intel on Windows: 18.14 bits.
        pytest.param(INTEL, (101 << 14) | 6130, "101.6130", id="intel"),
        # Any other vendor: Vulkan's major.minor.patch.
        pytest.param(AMD, (2 << 22) | (0 << 12) | 302, "2.0.302", id="another"),
    ],
)
def test_a_gpu_s_driver_version_is_logged_decoded_per_vendor(
    start_engine_with_fake: StartEngine,
    tmp_path: Path,
    vendor_id: int,
    driver_version: int,
    decoded: str,
):
    gpu = physical_device(vendor_id=vendor_id, name="Some GPU", driver_version=driver_version)
    engine = start_engine_with_fake(vulkan_probe=probe_output(tmp_path, gpu))

    assert_valid(engine.request(HELLO), "EngineHelloResponse")

    assert f"GPU {GPU_UUID}: Some GPU (discrete), driver {decoded}\n" in engine.log()


def test_an_nvidia_gpu_s_line_adds_the_driver_version_nvidia_smi_reports(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    if not NVIDIA_SMI.is_file():
        pytest.skip("The Engine runs nvidia-smi only when it is installed")
    uuid = next(iter(sorted(nvidia_smi_uuids())), GPU_UUID)
    gpu = physical_device(
        uuid, vendor_id=NVIDIA, name="NVIDIA GeForce", driver_version=(591 << 22) | (44 << 14)
    )
    smi = tmp_path / "smi.txt"
    smi.write_text(f"GPU-{uuid}, 591.44\n", encoding="utf-8")
    engine = start_engine_with_fake(vulkan_probe=probe_output(tmp_path, gpu), nvidia_smi=smi)

    assert_valid(engine.request(HELLO), "EngineHelloResponse")

    assert (
        f"GPU {uuid}: NVIDIA GeForce (discrete), driver 591.44.0.0, nvidia-smi 591.44\n"
        in engine.log()
    )
