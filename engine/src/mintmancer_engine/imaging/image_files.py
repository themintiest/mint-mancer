"""Reading, writing and resampling images.

Images in memory are float32 arrays, height x width x channels, with values from 0 to 1.
Colour and alpha are held apart: colour has three channels, alpha one.
"""

import contextlib
import io
import logging
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

import numpy as np
from numpy.typing import NDArray
from PIL import ExifTags, ImageCms, ImageOps
from PIL import Image as PilImage

logger = logging.getLogger(__name__)

type Pixels = NDArray[np.float32]
type ImageFormat = Literal["png", "jpeg", "webp"]

# Pillow's format name -> the format it is read and written as. MPO is the multi-picture
# JPEG some cameras write; its first picture is an ordinary JPEG.
_READABLE: dict[str, ImageFormat] = {"PNG": "png", "JPEG": "jpeg", "MPO": "jpeg", "WEBP": "webp"}
_PIL_FORMAT: dict[ImageFormat, str] = {"png": "PNG", "jpeg": "JPEG", "webp": "WEBP"}
JPEG_QUALITY = 95
# The longest side each format can hold, in pixels, where an output could pass it.
_MAX_SIDE: dict[ImageFormat, int] = {"jpeg": 65500, "webp": 16383}
# The most EXIF data a JPEG holds: one segment's worth, in bytes. A longer block is read from
# several segments, but can't be written.
_JPEG_MAX_EXIF = 65533
# An ICC profile header names the colour space it applies to at bytes 16 to 20.
_ICC_RGB = b"RGB "
# The colour spaces that are converted to sRGB, by the Pillow modes that hold their pixels.
_ICC_CONVERTED = {"CMYK": b"CMYK", "L": b"GRAY", "LA": b"GRAY"}


class UnreadableImage(Exception):
    """The file is missing or is not an image this Engine can read."""


class ImageTooLarge(Exception):
    """The image has more pixels on a side than its format can hold."""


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
            upright = _to_8_bit(upright)
            has_alpha = upright.has_transparency_data
            converted = _to_srgb(upright, image.info.get("icc_profile"))
            if converted is None:
                converted = upright.convert("RGBA" if has_alpha else "RGB")
    except (OSError, ValueError, SyntaxError, PilImage.DecompressionBombError) as error:
        raise UnreadableImage(path.name) from error

    pixels = np.asarray(converted, dtype=np.float32)
    pixels /= 255
    color, alpha = pixels[:, :, :3], None
    if has_alpha and pixels[:, :, 3].min() < 1:
        alpha = np.ascontiguousarray(pixels[:, :, 3:])
    return SourceImage(np.ascontiguousarray(color), alpha, image_format, metadata)


def check_size(width: int, height: int, image_format: ImageFormat) -> None:
    """Raise ImageTooLarge when `image_format` can't hold an image of this size."""
    limit = _MAX_SIDE.get(image_format)
    if limit is not None and max(width, height) > limit:
        raise ImageTooLarge(f"{width} x {height} px as {image_format}, at most {limit} px a side")


def write_image(
    path: Path,
    color: Pixels,
    alpha: Pixels | None,
    image_format: ImageFormat,
    metadata: Metadata,
) -> None:
    """Write the image in `image_format`, whatever the file extension.

    JPEG is written at quality 95 and has no alpha; WebP is lossless. The ICC profile and
    EXIF data are copied, with the EXIF dimensions set to the new size; a JPEG leaves out EXIF
    data that is too long for it. A failed write leaves no file.
    """
    image = _to_pil(color, None if image_format == "jpeg" else alpha)
    options: dict[str, object] = {}
    if metadata.icc_profile is not None:
        options["icc_profile"] = metadata.icc_profile
    if metadata.exif is not None:
        limit = _JPEG_MAX_EXIF if image_format == "jpeg" else None
        exif = _resized_exif(metadata.exif, image.width, image.height, limit)
        if exif is not None:
            options["exif"] = exif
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


def _to_8_bit(image: PilImage.Image) -> PilImage.Image:
    """A 16-bit grey image as an 8-bit one, scaled down; Pillow's own conversion clips it. Any
    other image is returned as it is: Pillow reads 16-bit colour as 8-bit."""
    if not image.mode.startswith("I;16"):
        return image
    values = np.asarray(image, dtype=np.uint16)
    grey = PilImage.fromarray(np.rint(values / 257).astype(np.uint8))
    transparent = image.info.get("transparency")
    if not isinstance(transparent, int):
        return grey
    # The one 16-bit value that is transparent: several share its 8-bit one.
    opaque = np.where(values == transparent, 0, 255).astype(np.uint8)
    return PilImage.merge("LA", (grey, PilImage.fromarray(opaque)))


def _to_srgb(image: PilImage.Image, icc_profile: object) -> PilImage.Image | None:
    """A CMYK or grey image converted to sRGB through its own ICC profile, as RGB or RGBA; None
    for any other image, or when the profile can't be used."""
    if not isinstance(icc_profile, bytes) or image.mode not in _ICC_CONVERTED:
        return None
    if icc_profile[16:20] != _ICC_CONVERTED[image.mode]:
        return None
    alpha = image.convert("LA").getchannel("A") if image.has_transparency_data else None
    try:
        converted = ImageCms.profileToProfile(
            image.getchannel("L") if image.mode == "LA" else image,
            ImageCms.ImageCmsProfile(io.BytesIO(icc_profile)),
            ImageCms.createProfile("sRGB"),
            renderingIntent=ImageCms.Intent.RELATIVE_COLORIMETRIC,
            outputMode="RGB",
            flags=ImageCms.Flags.BLACKPOINTCOMPENSATION,
        )
    except (OSError, ImageCms.PyCMSError) as error:
        logger.warning("The image's ICC profile can't be used: %s", error)
        return None
    if converted is not None and alpha is not None:
        converted.putalpha(alpha)
    return converted


def _metadata(image: PilImage.Image) -> Metadata:
    icc_profile = image.info.get("icc_profile")
    if not isinstance(icc_profile, bytes) or icc_profile[16:20] != _ICC_RGB:
        # The output is RGB, so a profile for any other colour space would be wrong. The
        # pixels were converted to sRGB through it, which needs no profile.
        icc_profile = None
    exif = image.getexif()
    if not exif:
        return Metadata(icc_profile=icc_profile)
    if ExifTags.Base.Orientation in exif:
        exif[ExifTags.Base.Orientation] = 1
    # This writes only the main image's EXIF, so the embedded thumbnail is dropped.
    return Metadata(icc_profile=icc_profile, exif=exif.tobytes())


def _resized_exif(
    exif_bytes: bytes, width: int, height: int, max_length: int | None
) -> bytes | None:
    """The EXIF data with its dimensions set to the new size. Over `max_length` bytes, it loses
    the camera maker's own notes, usually the bulk of it; None when it is still too long."""
    exif = PilImage.Exif()
    exif.load(exif_bytes)
    exif_ifd = exif.get_ifd(ExifTags.IFD.Exif)
    if ExifTags.Base.ExifImageWidth in exif_ifd:
        exif_ifd[ExifTags.Base.ExifImageWidth] = width
    if ExifTags.Base.ExifImageHeight in exif_ifd:
        exif_ifd[ExifTags.Base.ExifImageHeight] = height
    resized = exif.tobytes()
    if max_length is None or len(resized) <= max_length:
        return resized
    if exif_ifd.pop(ExifTags.Base.MakerNote, None) is not None:
        resized = exif.tobytes()
        if len(resized) <= max_length:
            logger.info("The EXIF data is too long: left out the maker's notes")
            return resized
    logger.info("The EXIF data is too long: left it out")
    return None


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
