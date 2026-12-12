"""Running real Models in `gpu` tests: their development Model packages, a photo-like sample
image, and checking an upscaled result.

A development Model package is built by `scripts/build_dev_model_package.py` into
`engine/.dev-packages/`. A test that needs one installs it into its own temporary packages
folder, and is skipped when PyTorch or the package is missing.
"""

import json
from pathlib import Path

import numpy as np
import pytest
from gpu_memory import require_torch
from package_folders import write_package
from PIL import Image, ImageDraw, ImageFilter

DEV_PACKAGES = Path(__file__).resolve().parents[1] / ".dev-packages"


def install_dev_package(packages_dir: Path, package_id: str) -> Path:
    """Install the latest development Model package `package_id` into `packages_dir`."""
    require_torch()
    manifests = sorted((DEV_PACKAGES / package_id).glob("*/package.json"))
    if not manifests:
        pytest.skip(f"No development Model package {package_id}: build_dev_model_package.py")
    source = manifests[-1].parent
    manifest = json.loads(manifests[-1].read_text(encoding="utf-8"))
    files = {entry["path"]: (source / entry["path"]).read_bytes() for entry in manifest["files"]}
    write_package(packages_dir, manifest, files)
    return packages_dir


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
