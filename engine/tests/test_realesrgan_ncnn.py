"""Real-ESRGAN on ncnn: the real RealESRGAN_x4plus Model through the real ncnn Runtime package.

The tests that aren't marked `gpu` run in CI, on the CPU: CI builds the ncnn Runtime
package and the Model package's ncnn weights first (see engine/CLAUDE.md). The `gpu` tests
run ncnn with Vulkan, and compare it with PyTorch on CUDA.
"""

import math
import re
import threading
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import NVIDIA, hello_devices, physical_device, probe_output
from gpu_memory import memory_used
from job_requests import HELLO, job_run, read_image, run_job
from package_folders import FAKE_MODEL_PACKAGE, model_manifest, write_package
from PIL import Image
from process_memory import engine_commit
from real_models import install_dev_package, install_ncnn, write_sample

type StartEngine = Callable[..., EngineProcess]

MODEL = "RealESRGAN_x4plus"
DEV_PACKAGE = "realesrgan-x4plus"
# The Engine's figure for RealESRGAN_x4plus on Vulkan, and the context `tiled()` adds on
# each side of a tile.
REGISTERED_GPU_BYTES_PER_PIXEL = 44 * 1024
# The Engine's figure for RealESRGAN_x4plus on ncnn on the CPU.
REGISTERED_CPU_BYTES_PER_PIXEL = 52 * 1024
TILE_OVERLAP = 10
REFERENCES = Path(__file__).resolve().parent / "references"
MICROSOFT_VC_REDIST = (
    Path(__file__).resolve().parents[2] / "app" / "assets" / "licenses" / "Microsoft-VC-Redist.txt"
)
# PyTorch's output on the CPU for the CPU tests' inputs: see references/README.md.
ONE_TILE_REFERENCE = REFERENCES / "realesrgan_x4plus_200x40.png"
SEVERAL_TILES_REFERENCE = REFERENCES / "realesrgan_x4plus_600x40.png"
# How closely ncnn's 8-bit output matches PyTorch's in FP32. On the CPU, ncnn is FP32 too:
# 55.2 dB on the reference, largest difference 2. On Vulkan it computes in FP16: 47.9 dB
# on one 300 px tile of the sample, largest difference 12.
CPU_MIN_PSNR = 50.0
VULKAN_MIN_PSNR = 45.0
# The tile size the several-tile reference was cut into. The CPU's tiles follow the free
# RAM, so another machine cuts elsewhere (CI's runner: 241 px), and tiles cut at different
# places differ next to their seams by up to 55 levels. The comparison leaves out the
# output within SEAM_BAND input pixels of either tiling's seams; seams themselves are
# measured on their own.
REFERENCE_TILE = 256
SEAM_BAND = 16
# At least this share of the output's width is compared.
MIN_KEPT_WIDTH = 0.5
# Beyond the average: at most this share of output values differ by more than SMALL, and
# none by more than LARGE, so that a fault in one place, such as a misplaced tile, can't
# hide in the PSNR.
SMALL, LARGE = 8, 32
MAX_SHARE_ABOVE_SMALL = 0.001
# How closely the KiB per pixel that `tiled()` logs for an image matches what the memory
# tests measure from outside the Engine for the same Job.
LOGGED_MEMORY_TOLERANCE = 0.10
NCNN_OPTIONS = re.compile(
    r"ncnn network loaded on (?P<device>\S+) \(FP16 packing (?P<packing>True|False), "
    r"storage (?P<storage>True|False), arithmetic (?P<arithmetic>True|False); "
    r"BF16 storage (?P<bf16>True|False)\)"
)
TILING = re.compile(
    r"Tiled: tile size \d+ px, final (?P<final>\d+) px; \d+ tiles?; "
    r"largest tile (?P<width>\d+)x(?P<height>\d+) px; "
    r"peak (?:commit|GPU memory) [\d.]+ MiB; (?P<kib>[\d.]+) KiB per pixel"
)


def psnr(a: np.ndarray, b: np.ndarray) -> float:
    """The peak signal-to-noise ratio of two 8-bit images, in dB."""
    mse = np.mean((a.astype(np.float64) - b.astype(np.float64)) ** 2)
    return float("inf") if mse == 0 else 10 * np.log10(255**2 / mse)


def assert_matches(
    output: np.ndarray, expected: np.ndarray, min_psnr: float, *, same_tiles: bool = True
) -> None:
    """`output` matches `expected` to within `min_psnr`, with few values off by more than
    SMALL. When both were cut into the same tiles, none is off by more than LARGE; tiles cut
    at different places differ more next to their seams."""
    assert output.shape == expected.shape
    difference = np.abs(output.astype(int) - expected.astype(int))
    assert psnr(output, expected) >= min_psnr
    assert (difference > SMALL).mean() <= MAX_SHARE_ABOVE_SMALL
    if same_tiles:
        assert difference.max() <= LARGE


def run(engine: EngineProcess, tmp_path: Path, request_id: int, device: str, **kw: Any) -> Any:
    notifications, response = run_job(
        engine, job_run(tmp_path, request_id, model=MODEL, target_scale=4, device=device, **kw)
    )
    assert_valid(response, "JobRunResponse")
    return notifications


def test_the_engine_reports_ncnn_available_and_the_model_usable(
    start_engine: StartEngine, packages_dir: Path
):
    import_paths = install_ncnn(packages_dir)

    response = start_engine(packages_dir, import_paths=import_paths).request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    result = response["result"]
    assert {"id": "ncnn", "status": "available"} in result["runtimes"]
    model = next(m for m in result["models"] if m["id"] == MODEL)
    assert model["status"] == "usable"
    assert "ncnn" in model["runtimes"]
    assert next(d for d in result["devices"] if d["id"] == "cpu")["status"] == "usable"


def test_the_ncnn_package_reports_microsoft_s_terms_for_the_dlls_it_bundles(
    start_engine: StartEngine, packages_dir: Path
):
    import_paths = install_ncnn(packages_dir)

    response = start_engine(packages_dir, import_paths=import_paths).request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    package = next(p for p in response["result"]["packages"] if p["id"] == "ncnn")
    assert package["status"] == "ok"
    license_id = package["license"]["id"]
    assert set(license_id.split(" AND ")) == {
        "BSD-3-Clause",
        "BSD-2-Clause",
        "Zlib",
        "LicenseRef-Microsoft-VC-Redist",
    }
    texts = [Path(file).read_text(encoding="utf-8") for file in package["license"]["files"]]
    # The same text as the App's entry for the Microsoft Visual C++ runtime.
    assert MICROSOFT_VC_REDIST.read_text(encoding="utf-8") in texts


def test_the_model_on_the_cpu_matches_pytorch_on_one_tile(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    """The real Model on the CPU, as one tile, against PyTorch's output on the CPU: their
    arithmetic alone, with no seam."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir))
    write_sample(tmp_path / "input.png", 200, 40)

    progress = run(engine, tmp_path, 1, "cpu")

    assert len(progress) == 1, (
        f"The Job ran as {len(progress)} tiles, so this no longer tests one tile: "
        f"{[p['params']['done'] for p in progress]}"
    )
    reference = np.asarray(Image.open(ONE_TILE_REFERENCE).convert("RGB"))
    assert_matches(read_image(tmp_path / "output.png"), reference, CPU_MIN_PSNR)
    # FP32 on the CPU, and the log says so.
    options = NCNN_OPTIONS.search(engine.log())
    assert options, "The log doesn't give ncnn's options"
    assert options.groups() == ("cpu", "False", "False", "False", "False")


def test_the_model_on_the_cpu_runs_an_image_of_several_tiles(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    """The real Model on the CPU over an image of several tiles, against PyTorch's output on
    the CPU, away from both tilings' seams."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir))
    width, height, scale = 600, 40, 4
    write_sample(tmp_path / "input.png", width, height)

    progress = run(engine, tmp_path, 1, "cpu")

    assert len(progress) > 1, "The Job ran as one tile, so this no longer tests several"
    # One row of tiles: each progress report ends a tile's columns.
    seams = [p["params"]["done"] // height for p in progress[:-1]]
    seams += list(range(REFERENCE_TILE, width, REFERENCE_TILE))
    kept = np.ones(width * scale, dtype=bool)
    for seam in seams:
        kept[max(seam - SEAM_BAND, 0) * scale : (seam + SEAM_BAND) * scale] = False
    assert kept.mean() >= MIN_KEPT_WIDTH, (
        f"Only {kept.mean():.0%} of the output is away from the seams {sorted(seams)}"
    )
    reference = np.asarray(Image.open(SEVERAL_TILES_REFERENCE).convert("RGB"))
    output = read_image(tmp_path / "output.png")
    assert output.shape == reference.shape
    assert_matches(output[:, kept], reference[:, kept], CPU_MIN_PSNR)


def test_the_engine_keeps_running_when_it_lets_go_of_a_model_on_ncnn(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    """A Job with another Model makes the Engine let go of the ncnn network it kept loaded,
    and of its memory pools, which must go after the network."""
    import_paths = install_ncnn(packages_dir)
    write_package(packages_dir, *model_manifest(FAKE_MODEL_PACKAGE))
    engine = start_engine_with_fake(packages=packages_dir, import_paths=import_paths)
    write_sample(tmp_path / "input.png", 64, 48)

    run(engine, tmp_path, 1, "cpu")
    _, response = run_job(engine, job_run(tmp_path, 2, model="fake_x2", device="cpu"))
    run(engine, tmp_path, 3, "cpu")
    exit_code, _ = engine.close()

    assert_valid(response, "JobRunResponse")
    assert exit_code == 0


@pytest.mark.parametrize(
    ("fp16_storage", "fp16_arithmetic", "usable"),
    [(False, False, False), (True, False, True), (False, True, True), (True, True, True)],
)
def test_a_gpu_without_fp16_storage_or_arithmetic_is_unusable_for_ncnn(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    fp16_storage: bool,
    fp16_arithmetic: bool,
    usable: bool,
):
    """ncnn's FP32 path on Vulkan gave wrong output, so a GPU on which ncnn would have
    neither FP16 storage nor FP16 arithmetic is refused."""
    gpu = physical_device(fp16_storage=fp16_storage, fp16_arithmetic=fp16_arithmetic)
    import_paths = install_ncnn(packages_dir)
    engine = start_engine_with_fake(
        packages=packages_dir,
        import_paths=import_paths,
        vulkan_probe=probe_output(tmp_path, gpu),
        runtime_cpu_only=1,
        spare_runtime_broken=1,
    )

    device = hello_devices(engine)[gpu["uuid"]]

    if usable:
        assert device["status"] == "usable"
    else:
        assert device["status"] == "unusable"
        assert device["reason"] == {"code": "no_fp16", "params": {}}


MALI = 0x13B5
ADRENO = 0x5143
VULKAN_1_0_81 = (1 << 22) | 81


@pytest.mark.parametrize(
    ("vendor_id", "device_id", "api_version", "fp16_storage", "fp16_arithmetic", "usable"),
    [
        # ncnn turns FP16 storage off on ARM Mali drivers older than Vulkan 1.0.82,
        pytest.param(MALI, 0x1234, VULKAN_1_0_81, True, False, False, id="old-mali"),
        # turns FP16 arithmetic on for Mali GPUs whose drivers accept it unreported,
        pytest.param(MALI, 0x7500001, VULKAN_1_0_81, False, False, True, id="implicit-fp16"),
        # and off for Qualcomm Adreno GPUs without FP16 storage.
        pytest.param(ADRENO, 0x6060001, None, False, True, False, id="adreno-no-storage"),
    ],
)
def test_ncnn_applies_its_own_fp16_rule_for_known_driver_bugs(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    vendor_id: int,
    device_id: int,
    api_version: int | None,
    fp16_storage: bool,
    fp16_arithmetic: bool,
    usable: bool,
):
    gpu = physical_device(
        vendor_id=vendor_id,
        device_id=device_id,
        fp16_storage=fp16_storage,
        fp16_arithmetic=fp16_arithmetic,
    )
    if api_version is not None:
        gpu["api_version"] = api_version
    import_paths = install_ncnn(packages_dir)
    engine = start_engine_with_fake(
        packages=packages_dir,
        import_paths=import_paths,
        vulkan_probe=probe_output(tmp_path, gpu),
        runtime_cpu_only=1,
        spare_runtime_broken=1,
    )

    device = hello_devices(engine)[gpu["uuid"]]

    assert (device["status"] == "usable") is usable
    if not usable:
        assert device["reason"] == {"code": "no_fp16", "params": {}}


def vulkan_gpu(engine: EngineProcess) -> str:
    """The id of the Engine's first usable NVIDIA GPU, which ncnn and PyTorch can both use."""
    devices = hello_devices(engine)
    usable = [
        id
        for id, d in devices.items()
        if d["kind"] == "gpu" and d.get("vendor_id") == NVIDIA and d["status"] == "usable"
    ]
    if not usable:
        pytest.skip("No usable NVIDIA GPU")
    return usable[0]


@pytest.mark.gpu
@pytest.mark.parametrize(
    ("width", "height", "tiles"),
    [
        # One tile on both Runtimes: their arithmetic alone.
        pytest.param(256, 256, "one", id="one-tile"),
        # Several tiles on each, cut at different places, as their bytes per pixel differ.
        pytest.param(900, 700, "several", id="several-tiles"),
    ],
)
def test_ncnn_on_vulkan_matches_pytorch_on_cuda(
    start_engine: StartEngine,
    tmp_path_factory: pytest.TempPathFactory,
    tmp_path: Path,
    width: int,
    height: int,
    tiles: str,
):
    """ncnn in FP16 on Vulkan against PyTorch in FP32 on CUDA."""
    ncnn_packages = tmp_path_factory.mktemp("ncnn-packages")
    torch_packages = install_dev_package(tmp_path_factory.mktemp("torch-packages"), DEV_PACKAGE)
    ncnn = start_engine(ncnn_packages, import_paths=install_ncnn(ncnn_packages))
    torch = start_engine(torch_packages)
    gpu = vulkan_gpu(ncnn)
    write_sample(tmp_path / "input.png", width, height)

    torch_progress = run(torch, tmp_path, 1, gpu)
    from_torch = read_image(tmp_path / "output.png")
    ncnn_progress = run(ncnn, tmp_path, 1, gpu)
    from_ncnn = read_image(tmp_path / "output.png")

    assert "ncnn network loaded on " + gpu in ncnn.log()
    if tiles == "one" and max(len(torch_progress), len(ncnn_progress)) > 1:
        pytest.skip(f"Too little free GPU memory for one tile of {width} px")
    if tiles == "several":
        assert len(torch_progress) > 1 and len(ncnn_progress) > 1
    assert_matches(from_ncnn, from_torch, VULKAN_MIN_PSNR, same_tiles=tiles == "one")


def largest_tile_pixels(image_side: int, side: int) -> int:
    """The input pixels of the largest tile when a square image is cut into tiles of `side`
    px from its top-left corner, each with up to TILE_OVERLAP px of context on every side
    that the image extends to. A corner tile has context on two sides only, and a tile
    inside the image on all four."""
    widths = [
        min(x + side + TILE_OVERLAP, image_side) - max(x - TILE_OVERLAP, 0)
        for x in range(0, image_side, side)
    ]
    return max(widths) ** 2


@pytest.mark.gpu
def test_ncnn_on_vulkan_uses_at_most_its_registered_memory_per_pixel(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    """The GPU memory a Job takes over the Model's own, per input pixel of its largest tile,
    with ncnn's pools kept over the whole image, is within the figure that sizes its tiles."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir))
    gpu = vulkan_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 64)
    run(engine, tmp_path, 1, gpu)  # The network is loaded and its pools emptied.
    write_sample(tmp_path / "input.png", 1500, 1500)

    baseline = memory_used(gpu)
    with peak_memory_used(gpu) as peak:
        progress = run(engine, tmp_path, 2, gpu)

    side = math.isqrt(progress[0]["params"]["done"])
    assert side**2 == progress[0]["params"]["done"] and side < 1500
    per_pixel = (peak.value - baseline) / largest_tile_pixels(1500, side)
    assert per_pixel <= REGISTERED_GPU_BYTES_PER_PIXEL, per_pixel
    log = engine.log()
    options = NCNN_OPTIONS.search(log)
    assert options and options["device"] == gpu, "The log doesn't give ncnn's options"
    assert options["storage"] == "True" or options["arithmetic"] == "True"
    assert_logged_memory_matches(log, side, largest_tile_pixels(1500, side), per_pixel)


@pytest.mark.gpu
def test_ncnn_on_the_cpu_uses_at_most_its_registered_memory_per_pixel(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    """The Engine process's peak commit charge during a Job, over its commit once the Model
    is loaded, per input pixel of its largest tile, is within the figure that sizes its
    tiles. Commit charge, not the working set: it is what runs out on a machine with
    little RAM. A measurement rather than a check of behaviour, so it runs with the `gpu`
    tests on a developer's machine."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir))
    write_sample(tmp_path / "input.png", 64, 48)
    run(engine, tmp_path, 1, "cpu")  # The network is loaded and its pools emptied.
    # A little over one tile each way, so that the first tile is the largest and square,
    # and the output, which grows with the image, stays small next to the tile's memory.
    write_sample(tmp_path / "input.png", 300, 300)

    before = engine_commit(engine)
    progress = run(engine, tmp_path, 2, "cpu")
    after = engine_commit(engine)

    # The peak covers the process's whole life: this Job must have set it, above what
    # starting the Engine and loading the Model reached.
    assert after.peak > before.peak, (before, after)
    side = math.isqrt(progress[0]["params"]["done"])
    assert side**2 == progress[0]["params"]["done"] and side < 300
    # The CPU's pools are emptied after every tile, so the peak is the largest tile's.
    per_pixel = (after.peak - before.now) / largest_tile_pixels(300, side)
    assert per_pixel <= REGISTERED_CPU_BYTES_PER_PIXEL, per_pixel
    assert_logged_memory_matches(engine.log(), side, largest_tile_pixels(300, side), per_pixel)


def assert_logged_memory_matches(
    log: str, side: int, largest_tile_pixels: int, measured_bytes_per_pixel: float
) -> None:
    """The last image's tiling line gives the tile size and largest tile the test worked
    out, and KiB per pixel within LOGGED_MEMORY_TOLERANCE of what the test measured."""
    lines = list(TILING.finditer(log))
    assert lines, "The log has no tiling line with a figure per pixel"
    line = lines[-1]
    assert int(line["final"]) == side
    assert int(line["width"]) * int(line["height"]) == largest_tile_pixels
    measured_kib = measured_bytes_per_pixel / 1024
    figures = f"KiB per pixel: logged {line['kib']}, measured {measured_kib:.1f}"
    print(figures)  # noqa: T201  # for the record, with `pytest -s`
    assert float(line["kib"]) == pytest.approx(measured_kib, rel=LOGGED_MEMORY_TOLERANCE), figures


@pytest.mark.gpu
def test_the_engine_keeps_running_when_a_model_moves_from_vulkan_to_the_cpu(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path
):
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir))
    gpu = vulkan_gpu(engine)
    write_sample(tmp_path / "input.png", 64, 48)

    run(engine, tmp_path, 1, gpu)
    run(engine, tmp_path, 2, "cpu")
    run(engine, tmp_path, 3, gpu)
    exit_code, _ = engine.close()

    assert exit_code == 0


@pytest.mark.gpu
@pytest.mark.parametrize("stdin_closes", ["after the job", "during the job"])
def test_the_engine_exits_cleanly_after_using_vulkan(
    start_engine: StartEngine, packages_dir: Path, tmp_path: Path, stdin_closes: str
):
    """ncnn's networks and pools are let go of before its GPU instance, without which the
    NVIDIA driver crashed the process on its way out."""
    engine = start_engine(packages_dir, import_paths=install_ncnn(packages_dir))
    gpu = vulkan_gpu(engine)
    if stdin_closes == "after the job":
        write_sample(tmp_path / "input.png", 200, 200)
        run(engine, tmp_path, 1, gpu)
    else:
        write_sample(tmp_path / "input.png", 2000, 2000)
        engine.send(job_run(tmp_path, 1, model=MODEL, target_scale=4, device=gpu))
        assert_valid(engine.receive(), "JobProgressNotification")

    exit_code, _ = engine.close()

    assert exit_code == 0
    assert "ncnn's GPU instance destroyed" in engine.log()


@dataclass
class Peak:
    value: int = 0


@contextmanager
def peak_memory_used(gpu: str) -> Iterator[Peak]:
    """The most GPU memory in use on `gpu`, by every process, read by nvidia-smi as often as
    it answers, while the block runs."""
    peak = Peak()
    done = threading.Event()

    def sample() -> None:
        while not done.is_set():
            peak.value = max(peak.value, memory_used(gpu))

    sampler = threading.Thread(target=sample)
    sampler.start()
    try:
        yield peak
    finally:
        done.set()
        sampler.join()
