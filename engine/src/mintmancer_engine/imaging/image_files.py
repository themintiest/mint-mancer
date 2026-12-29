"""Reading, writing and resampling images.

Images in memory are float32 arrays, height x width x channels, with values from 0 to 1.
Colour and alpha are held apart: colour has three channels, alpha one.
"""

import contextlib
import logging
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

import numpy as np
from numpy.typing import NDArray
from PIL import ExifTags, ImageOps
from PIL import Image as PilImage

logger = logging.getLogger(__name__)

type Pixels = NDArray[np.float32]
type ImageFormat = Literal["png", "jpeg", "webp"]

# Pillow's format name -> the format it is read and written as. MPO is the multi-picture
# JPEG some cameras write; its first picture is an ordinary JPEG.
_READABLE: dict[str, ImageFormat] = {"PNG": "png", "JPEG": "jpeg", "MPO": "jpeg", "WEBP": "webp"}
_PIL_FORMAT: dict[ImageFormat, str] = {"png": "PNG", "jpeg": "JPEG", "webp": "WEBP"}
JPEG_QUALITY = 95
# An ICC profile header names the colour space it applies to at bytes 16 to 20.
_ICC_RGB = b"RGB "


class UnreadableImage(Exception):
    """The file is missing or is not an image this Engine can read."""


@dataclass(frozen=True)
class Metadata:
    """What is carried from the input to the output besides pixels."""

    icc_profile: bytes | None = None
    # EXIF data with the orientation already applied to the pixels and reset.
    exif: bytes | None = None


@dataclass(frozen=True)
class SourceImage:
    """An input image, upright, as colour plus alpha (None when it is fully opaque)."""

    color: Pixels
    alpha: Pixels | None
    format: ImageFormat
    metadata: Metadata


def read_image(path: Path) -> SourceImage:
    """Read a PNG, JPEG or WebP file. Raises UnreadableImage for anything else."""
    try:
        with PilImage.open(path) as image:
            image_format = _READABLE.get(image.format or "")
            if image_format is None:
                raise UnreadableImage(path.name)
            image.load()
            upright = ImageOps.exif_transpose(image) or image
            # After the transpose, which reads the orientation that this resets.
            metadata = _metadata(image)
            has_alpha = upright.has_transparency_data
            converted = upright.convert("RGBA" if has_alpha else "RGB")
    except (OSError, ValueError, SyntaxError, PilImage.DecompressionBombError) as error:
        raise UnreadableImage(path.name) from error

    pixels = np.asarray(converted, dtype=np.float32)
    pixels /= 255
    color, alpha = pixels[:, :, :3], None
    if has_alpha and pixels[:, :, 3].min() < 1:
        alpha = np.ascontiguousarray(pixels[:, :, 3:])
    return SourceImage(np.ascontiguousarray(color), alpha, image_format, metadata)


def write_image(
    path: Path,
    color: Pixels,
    alpha: Pixels | None,
    image_format: ImageFormat,
    metadata: Metadata,
) -> None:
    """Write the image in `image_format`, whatever the file extension.

    JPEG is written at quality 95 and has no alpha; WebP is lossless. The ICC profile and
    EXIF data are copied, with the EXIF dimensions set to the new size. A failed write
    leaves no file.
    """
    image = _to_pil(color, None if image_format == "jpeg" else alpha)
    options: dict[str, object] = {}
    if metadata.icc_profile is not None:
        options["icc_profile"] = metadata.icc_profile
    if metadata.exif is not None:
        options["exif"] = _resized_exif(metadata.exif, image.width, image.height)
    if image_format == "jpeg":
        options["quality"] = JPEG_QUALITY
    elif image_format == "webp":
        # `exact` keeps the colour under fully transparent pixels, as lossless implies.
        options["lossless"] = True
        options["exact"] = True
    _save(image, path, _PIL_FORMAT[image_format], options)


def write_preview(
    path: Path, color: Pixels, alpha: Pixels | None, metadata: Metadata, max_side: int
) -> None:
    """Write a PNG copy of the image, reduced to at most `max_side` on its long side."""
    image = _to_pil(color, alpha)
    long_side = max(image.size)
    if long_side > max_side:
        size = (
            max(1, round(image.width * max_side / long_side)),
            max(1, round(image.height * max_side / long_side)),
        )
        image = image.resize(size, PilImage.Resampling.LANCZOS)
    options: dict[str, object] = {}
    if metadata.icc_profile is not None:
        options["icc_profile"] = metadata.icc_profile
    _save(image, path, "PNG", options)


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


def _metadata(image: PilImage.Image) -> Metadata:
    icc_profile = image.info.get("icc_profile")
    if not isinstance(icc_profile, bytes) or icc_profile[16:20] != _ICC_RGB:
        # The output is RGB, so a profile for any other colour space would be wrong.
        icc_profile = None
    exif = image.getexif()
    if not exif:
        return Metadata(icc_profile=icc_profile)
    if ExifTags.Base.Orientation in exif:
        exif[ExifTags.Base.Orientation] = 1
    # This writes only the main image's EXIF, so the embedded thumbnail is dropped.
    return Metadata(icc_profile=icc_profile, exif=exif.tobytes())


def _resized_exif(exif_bytes: bytes, width: int, height: int) -> bytes:
    exif = PilImage.Exif()
    exif.load(exif_bytes)
    exif_ifd = exif.get_ifd(ExifTags.IFD.Exif)
    if ExifTags.Base.ExifImageWidth in exif_ifd:
        exif_ifd[ExifTags.Base.ExifImageWidth] = width
    if ExifTags.Base.ExifImageHeight in exif_ifd:
        exif_ifd[ExifTags.Base.ExifImageHeight] = height
    return exif.tobytes()


def _to_pil(color: Pixels, alpha: Pixels | None) -> PilImage.Image:
    pixels = color if alpha is None else np.concatenate([color, alpha], axis=2)
    return PilImage.fromarray(_to_uint8(pixels))


def _save(image: PilImage.Image, path: Path, pil_format: str, options: dict[str, object]) -> None:
    try:
        image.save(path, format=pil_format, **options)
    except BaseException:
        with contextlib.suppress(OSError):
            path.unlink(missing_ok=True)
        raise


def _to_uint8(pixels: Pixels) -> NDArray[np.uint8]:
    return np.rint(np.clip(pixels, 0, 1) * 255).astype(np.uint8)
