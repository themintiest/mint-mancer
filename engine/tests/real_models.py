"""Running real Models: their development Packages, a photo-like sample image, and checking
an upscaled result.

Development Model packages are built by `scripts/build_model_packages.py`, and the ncnn
Runtime package by `scripts/build_runtime_packages.py`, into `engine/.dev-packages/`. A
test that needs one installs it into its own temporary packages folder, and is skipped when
it is missing, or when PyTorch is missing for a test on PyTorch. CI builds the ncnn Runtime
package and the ncnn weights, and sets MINTMANCER_REQUIRE_DEV_PACKAGES so that a test fails
instead of being skipped when one is missing.
"""

import json
import os
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from gpu_memory import require_torch
from package_folders import write_package
from PIL import Image, ImageDraw, ImageFilter

DEV_PACKAGES = Path(__file__).resolve().parents[1] / ".dev-packages"


def install_dev_package(packages_dir: Path, package_id: str, runtime: str = "torch") -> Path:
    """Install the latest development Model package `package_id` into `packages_dir`, with
    the weights of `runtime` only, so that its Model runs on that Runtime. For PyTorch, skip
    when PyTorch isn't installed."""
    if runtime == "torch":
        require_torch()
    copy_dev_package(packages_dir, package_id, runtime)
    return packages_dir


def install_ncnn(packages_dir: Path, model_package: str | None = "realesrgan-x4plus") -> list[Path]:
    """Install the development ncnn Runtime package, and Model package `model_package` with
    its ncnn weights only (None: no Model package), into `packages_dir`. Returns the
    Runtime package's import-path folders, as the App passes them."""
    runtime = copy_dev_package(packages_dir, "ncnn")
    if model_package is not None:
        install_dev_package(packages_dir, model_package, "ncnn")
    manifest = json.loads((runtime / "package.json").read_text(encoding="utf-8"))
    return [runtime / folder for folder in manifest["runtime"]["import_paths"]]


def copy_dev_package(packages_dir: Path, package_id: str, runtime: str | None = None) -> Path:
    """Install the latest development Package `package_id` into `packages_dir`, and return
    its folder there. For a Model package, `runtime` keeps the weights of that Runtime only."""
    manifests = sorted((DEV_PACKAGES / package_id).glob("*/package.json"))
    if not manifests:
        message = f"No development Package {package_id}: see engine/CLAUDE.md"
        if os.environ.get("MINTMANCER_REQUIRE_DEV_PACKAGES"):
            pytest.fail(message)
        pytest.skip(message)
    source = manifests[-1].parent
    manifest = json.loads(manifests[-1].read_text(encoding="utf-8"))
    if runtime is not None:
        manifest = only_runtime(manifest, runtime)
    files = {entry["path"]: (source / entry["path"]).read_bytes() for entry in manifest["files"]}
    return write_package(packages_dir, manifest, files)


def only_runtime(manifest: dict[str, Any], runtime: str) -> dict[str, Any]:
    """A Model package's manifest with the weights of `runtime` only."""
    models = []
    left_out: set[str] = set()
    for model in manifest["models"]:
        weights = model["weights"]
        if runtime not in weights:
            pytest.skip(f"{model['id']} has no weights for {runtime}")
        left_out |= {path for r, paths in weights.items() if r != runtime for path in paths}
        models.append({**model, "weights": {runtime: weights[runtime]}})
    files = [entry for entry in manifest["files"] if entry["path"] not in left_out]
    return {**manifest, "files": files, "models": models}


def write_sample(path: Path, width: int, height: int) -> np.ndarray:
    """A photo-like image of smooth gradients and soft-edged shapes, which a Model for photos
    keeps, unlike noise."""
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
    # Measured for RealESRGAN_x4plus: about 5 for this sample (0-255 scale); noise, which the
    # Model can't keep, comes out at about 65, and a network with its channels swapped far
    # above 12.
    assert np.abs(np.asarray(down, dtype=int) - source).mean() < 12
