"""Reading, writing and resampling images.

Images in memory are float32 arrays, height x width x channels, with values from 0 to 1.
"""

import contextlib
import logging
from pathlib import Path

import numpy as np
from numpy.typing import NDArray
from PIL import Image as PilImage

logger = logging.getLogger(__name__)

type Pixels = NDArray[np.float32]


class UnreadableImage(Exception):
    """The file is missing or is not an image this Engine can read."""


def read_image(path: Path) -> Pixels:
    try:
        with PilImage.open(path) as image:
            rgb = image.convert("RGB")
    except (OSError, ValueError, PilImage.DecompressionBombError) as error:
        raise UnreadableImage(path.name) from error
    pixels = np.array(rgb, dtype=np.float32)
    pixels /= 255
    return pixels


def write_image(path: Path, pixels: Pixels) -> None:
    """Write `pixels` in the format named by the file extension. A failed write leaves no file."""
    image = PilImage.fromarray(_to_uint8(pixels))
    try:
        image.save(path)
    except BaseException:
        with contextlib.suppress(OSError):
            path.unlink(missing_ok=True)
        raise


def resample(pixels: Pixels, width: int, height: int) -> Pixels:
    """Resize to `width` x `height` with a Lanczos filter."""
    channels = [
        np.asarray(
            PilImage.fromarray(np.ascontiguousarray(pixels[:, :, c])).resize(
                (width, height), PilImage.Resampling.LANCZOS
            ),
            dtype=np.float32,
        )
        for c in range(pixels.shape[2])
    ]
    return np.stack(channels, axis=2)


def _to_uint8(pixels: Pixels) -> NDArray[np.uint8]:
    return np.rint(np.clip(pixels, 0, 1) * 255).astype(np.uint8)
