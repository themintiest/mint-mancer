"""Real-ESRGAN on PyTorch with the real RealESRGAN_x4plus Model, on the CUDA and CPU Devices.

Marked `gpu`: run with `uv run pytest -m gpu` on a machine with an NVIDIA GPU, PyTorch
(`uv sync --group torch-cuda`) and the development Model package
(`uv run python scripts/build_dev_model_package.py`). Each test installs that Model package
into its own temporary packages folder, and is skipped when PyTorch or the package is
missing.
"""

import json
import os
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from gpu_memory import cuda_device, memory_used, require_torch
from job_requests import HELLO, job_run, read_image, run_job
from package_folders import LICENSE_TEXT, model_manifest, write_package
from PIL import Image, ImageDraw, ImageFilter

pytestmark = pytest.mark.gpu

type StartEngine = Callable[..., EngineProcess]

MODEL = "RealESRGAN_x4plus"
DEV_PACKAGE = Path(__file__).resolve().parents[1] / ".dev-packages" / "realesrgan-x4plus"
# PyTorch's own setting: the share of the GPU's memory the Engine's PyTorch may allocate.
# Above it PyTorch raises the same out-of-memory error as a full GPU.
SMALL_MEMORY_SHARE = {"PYTORCH_CUDA_ALLOC_CONF": "per_process_memory_fraction:0.1"}


@pytest.fixture
def realesrgan_packages(packages_dir: Path) -> Path:
    """A packages folder with the development Model package of RealESRGAN_x4plus installed."""
    require_torch()
    manifests = sorted(DEV_PACKAGE.glob("*/package.json"))
    if not manifests:
        pytest.skip("No development Model package: scripts/build_dev_model_package.py")
    source = manifests[-1].parent
    manifest = json.loads(manifests[-1].read_text(encoding="utf-8"))
    files = {entry["path"]: (source / entry["path"]).read_bytes() for entry in manifest["files"]}
    write_package(packages_dir, manifest, files)
    return packages_dir


@pytest.fixture
def start_engine(local_app_data: Path) -> Iterator[StartEngine]:
    """Start the real Engine, without the fake upscaler, on a packages folder."""
    started: list[EngineProcess] = []

    def start(packages: Path, env: dict[str, str] | None = None) -> EngineProcess:
        full_env = None if env is None else {**os.environ, **env}
        process = EngineProcess(local_app_data, full_env, packages)
        started.append(process)
        return process

    yield start
    for process in started:
        process.stop()


def write_sample(path: Path, width: int, height: int) -> np.ndarray:
    """A photo-like image of smooth gradients and soft-edged shapes, which Real-ESRGAN keeps,
    unlike noise."""
    y, x = np.mgrid[0:height, 0:width].astype(np.float32)
    gradient = np.stack(
        [x / width * 220 + 20, y / height * 200 + 30, (1 - x / width) * 160 + 60], axis=2
    )
    image = Image.fromarray(gradient.astype(np.uint8))
    draw = ImageDraw.Draw(image)
    draw.ellipse((width * 0.15, height * 0.2, width * 0.45, height * 0.8), fill=(240, 210, 40))
    draw.rectangle((width * 0.55, height * 0.3, width * 0.85, height * 0.7), fill=(30, 50, 150))
    draw.line((0, height - 1, width - 1, 0), fill=(250, 250, 250), width=3)
    image = image.filter(ImageFilter.GaussianBlur(1))
    image.save(path)
    return np.asarray(image)


def assert_upscaled(output: np.ndarray, source: np.ndarray, scale: int) -> None:
    """`output` is `source` at `scale` times its size, and looks like it when scaled back down."""
    height, width = source.shape[:2]
    assert output.shape == (height * scale, width * scale, 3)
    down = Image.fromarray(output).resize((width, height), Image.Resampling.BOX)
    # Measured: about 5 for this sample (0-255 scale); noise, which the Model can't keep,
    # comes out at about 65, and a network with its channels swapped far above 12.
    assert np.abs(np.asarray(down, dtype=int) - source).mean() < 12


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
    assert model["runtime"] == "torch"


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
    # One tile of about 520 px, whose working memory is several GB.
    write_sample(tmp_path / "input.png", 520, 520)
    before = memory_used(cuda)

    run(engine, tmp_path, 1, cuda)

    # Once the Job is done the Engine holds its Model and PyTorch's CUDA context, and
    # leaves the rest to other programs and the next Job's snapshot of free memory.
    assert memory_used(cuda) - before < 1.5 * 2**30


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
            "runtime": "torch",
            "native_scale": 2,
            "content_type": "photo",
            "license": {"id": "MIT", "files": ["LICENSE.txt"]},
            "weights": "tiny_x2.pth",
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


def tiny_rrdbnet_x2_weights() -> bytes:
    """A BasicSR checkpoint, `{"params": ...}`, of an x2 RRDBNet with 2 blocks of 8
    features growing by 4, with random weights."""
    import io

    import torch

    feat, grow, in_ch = 8, 4, 3 * 4  # x2 unshuffles its 3 input channels into 12
    shapes = {"conv_first": (feat, in_ch)}
    for block in range(2):
        for rdb in (1, 2, 3):
            for conv in range(1, 6):
                out = feat if conv == 5 else grow
                shapes[f"body.{block}.rdb{rdb}.conv{conv}"] = (out, feat + (conv - 1) * grow)
    for name in ("conv_body", "conv_up1", "conv_up2", "conv_hr"):
        shapes[name] = (feat, feat)
    shapes["conv_last"] = (3, feat)
    generator = torch.Generator().manual_seed(0)
    params = {}
    for name, (out, inp) in shapes.items():
        params[f"{name}.weight"] = torch.randn(out, inp, 3, 3, generator=generator) * 0.05
        params[f"{name}.bias"] = torch.zeros(out)
    buffer = io.BytesIO()
    torch.save({"params": params}, buffer)
    return buffer.getvalue()
