"""What the log records of each Job for checks on machines without Python, where the log,
shared through Copy diagnostics, is the only record: the Runtime a Job runs on, each GPU's
driver, and how each image was tiled and how much memory its largest tile took.
"""

import re
from collections.abc import Callable
from pathlib import Path

import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import GPU_UUID, NVIDIA, physical_device, probe_output
from gpu_memory import NVIDIA_SMI, nvidia_smi_uuids
from job_requests import HELLO, job_run, run_job, write_image
from package_folders import FAKE_SPARE_RUNTIME, fake_model, model_manifest, write_package

type StartEngine = Callable[..., EngineProcess]

INTEL = 0x8086
AMD = 0x1002
# The tiling line of one image, as `tiled()` logs it.
TILING = re.compile(
    r"Tiled: tile size (?P<tile>\d+) px, final (?P<final>\d+) px; (?P<count>\d+) tiles?; "
    r"largest tile (?P<width>\d+)x(?P<height>\d+) px; (?P<memory>[^\r\n]*)"
)


def tiling_lines(log: str) -> list[re.Match[str]]:
    return list(TILING.finditer(log))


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


def test_a_job_of_several_tiles_on_the_cpu_logs_its_tiling_and_peak_commit(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # Little memory per pixel, so that the CPU's tiles take their largest size, 256 px.
    engine = start_engine_with_fake(cpu_bytes_per_pixel=1024)
    write_image(tmp_path / "input.png", 1000, 1000)

    _, response = run_job(engine, job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    [line] = tiling_lines(engine.log())
    # 4 x 4 tiles of 256 px; one inside the image has 32 px of context on each side.
    assert (line["tile"], line["final"], line["count"]) == ("256", "256", "16")
    assert (line["width"], line["height"]) == ("320", "320")
    memory = re.fullmatch(
        r"peak commit (?P<mib>\d+\.\d) MiB; (?P<kib>\d+\.\d) KiB per pixel", line["memory"]
    )
    assert memory, line["memory"]
    # The largest tile's own output, 640 x 640 x 3 float32, is committed during the image;
    # the image's output was before the first tile, so it isn't counted.
    assert 640 * 640 * 3 * 4 / 2**20 <= float(memory["mib"]) < 2000 * 2000 * 3 * 4 / 2**20
    assert float(memory["kib"]) == pytest.approx(float(memory["mib"]) * 1024 / (320 * 320), abs=0.1)


def test_a_smaller_job_that_doesnt_raise_the_peak_commit_says_so_without_a_figure(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(cpu_bytes_per_pixel=1024)
    write_image(tmp_path / "input.png", 1000, 1000)
    run_job(engine, job_run(tmp_path, 1))
    write_image(tmp_path / "input.png", 300, 300)

    _, response = run_job(engine, job_run(tmp_path, 2))

    assert_valid(response, "JobRunResponse")
    first, second = tiling_lines(engine.log())
    assert "KiB per pixel" in first["memory"]
    assert second["memory"] == "peak commit not raised by this image"


def test_a_job_after_out_of_memory_logs_the_final_tile_size(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(cpu_bytes_per_pixel=1024, oom_above=200)
    write_image(tmp_path / "input.png", 300, 300)

    _, response = run_job(engine, job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    [line] = tiling_lines(engine.log())
    # The first 256 px tile, 288 px with its context, runs out; 128 px tiles fit.
    assert (line["tile"], line["final"], line["count"]) == ("256", "128", "9")
    assert (line["width"], line["height"]) == ("192", "192")


def test_gpu_memory_without_a_heap_usage_reading_is_logged_as_unavailable(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    """A GPU without VK_EXT_memory_budget has no `heapUsage` to read. The fake's GPU, which
    the Engine's own Vulkan instance doesn't find, has no reading either."""
    gpu = physical_device(memory_budget=False)
    engine = start_engine_with_fake(vulkan_probe=probe_output(tmp_path, gpu))
    write_image(tmp_path / "input.png", 300, 300)

    _, response = run_job(engine, job_run(tmp_path, device=GPU_UUID))

    assert_valid(response, "JobRunResponse")
    [line] = tiling_lines(engine.log())
    assert line["memory"] == "peak GPU memory unavailable"


def test_gpu_memory_of_a_runtime_that_doesnt_use_vulkan_is_not_read(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    """Vulkan's `heapUsage` counts only what goes through Vulkan, so it says nothing of a
    Runtime such as PyTorch on CUDA. The spare fake Runtime stands for one."""
    both = {"fake": ["weights/a.bin"], FAKE_SPARE_RUNTIME: ["weights/b.bin"]}
    write_package(packages_dir, *model_manifest(models=[fake_model("fake_x2", 2, weights=both)]))
    engine = start_engine_with_fake(
        vulkan_probe=probe_output(tmp_path, physical_device()), runtime_cpu_only=1
    )
    write_image(tmp_path / "input.png", 300, 300)

    _, response = run_job(engine, job_run(tmp_path, device=GPU_UUID))

    assert_valid(response, "JobRunResponse")
    assert f"Runtime {FAKE_SPARE_RUNTIME}" in engine.log()
    [line] = tiling_lines(engine.log())
    assert line["memory"] == "peak GPU memory not read for this Runtime"
