"""Image files in and out of Image Upscaling Jobs: formats, orientation, alpha, metadata and
the Preview, through the real Engine process with the fake upscaler.
"""

import io
import struct
from collections.abc import Callable
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from PIL import ExifTags, Image, ImageCms
from test_job_run import assert_job_failed, assert_no_output, job_run, nearest, run_job

type StartEngine = Callable[..., EngineProcess]

RED = (255, 0, 0)
BLUE = (0, 0, 255)


def image_params(target_scale: int = 2, output_format: str | None = None) -> dict[str, Any]:
    params: dict[str, Any] = {"target_scale": target_scale}
    if output_format is not None:
        params["output_format"] = output_format
    return params


def open_output(path: Path) -> Image.Image:
    with Image.open(path) as image:
        image.load()
        return image


def random_pixels(width: int, height: int, channels: int, seed: int = 0) -> np.ndarray:
    rng = np.random.default_rng(seed)
    return rng.integers(0, 256, (height, width, channels), dtype=np.uint8)


def srgb_profile() -> bytes:
    return ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()


def rotated_jpeg(path: Path) -> None:
    """A 40 x 20 JPEG, red on the left and blue on the right, that EXIF says to show
    rotated 90 degrees clockwise: upright it is 20 x 40, red on top and blue below.
    """
    image = Image.new("RGB", (40, 20), BLUE)
    image.paste(RED, (0, 0, 20, 20))
    exif = Image.Exif()
    exif[ExifTags.Base.Orientation] = 6
    exif[ExifTags.Base.Make] = "MintMancer test camera"
    exif.get_ifd(ExifTags.IFD.Exif).update(
        {ExifTags.Base.ExifImageWidth: 40, ExifTags.Base.ExifImageHeight: 20}
    )
    image.save(path, format="JPEG", quality=95, exif=exif)


@pytest.mark.parametrize(
    ("output_format", "written_as"), [(None, "PNG"), ("same_as_input", "JPEG")]
)
def test_a_rotated_jpeg_is_upscaled_upright_and_keeps_its_exif(
    start_engine_with_fake: StartEngine,
    tmp_path: Path,
    output_format: str | None,
    written_as: str,
):
    rotated_jpeg(tmp_path / "input.jpg")
    request = job_run(
        tmp_path, input_name="input.jpg", params=image_params(output_format=output_format)
    )

    _, response = run_job(start_engine_with_fake(), request)

    assert_valid(response, "JobRunResponse")
    output = open_output(tmp_path / "output.png")
    assert output.format == written_as
    assert output.size == (40, 80)
    pixels = np.asarray(output.convert("RGB"), dtype=float)
    assert np.allclose(pixels[5:35].mean(axis=(0, 1)), RED, atol=8)
    assert np.allclose(pixels[45:75].mean(axis=(0, 1)), BLUE, atol=8)
    exif = output.getexif()
    assert exif.get(ExifTags.Base.Orientation, 1) == 1
    assert exif[ExifTags.Base.Make] == "MintMancer test camera"
    exif_ifd = exif.get_ifd(ExifTags.IFD.Exif)
    assert exif_ifd[ExifTags.Base.ExifImageWidth] == 40
    assert exif_ifd[ExifTags.Base.ExifImageHeight] == 80


def test_a_transparent_png_keeps_its_alpha_upscaled_through_the_model(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    rgba = random_pixels(50, 40, 4)
    Image.fromarray(rgba, "RGBA").save(tmp_path / "input.png")

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    for name in ("output.png", "output.preview.png"):
        output = open_output(tmp_path / name)
        assert output.mode == "RGBA"
        assert np.array_equal(np.asarray(output), nearest(rgba, 2))


def test_upscaling_the_alpha_counts_towards_progress(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake()
    Image.fromarray(random_pixels(300, 280, 3), "RGB").save(tmp_path / "opaque.png")
    Image.fromarray(random_pixels(300, 280, 4), "RGBA").save(tmp_path / "transparent.png")

    opaque, _ = run_job(engine, job_run(tmp_path, 1, input_name="opaque.png"))
    transparent, _ = run_job(engine, job_run(tmp_path, 2, input_name="transparent.png"))

    done = [n["params"]["done"] for n in transparent]
    totals = {n["params"]["total"] for n in transparent}
    assert totals == {2 * opaque[-1]["params"]["total"]}
    assert done == sorted(done)
    assert done[-1] == totals.pop()
    assert len(transparent) > len(opaque)


def test_a_fully_opaque_alpha_is_dropped(start_engine_with_fake: StartEngine, tmp_path: Path):
    rgba = random_pixels(30, 20, 4)
    rgba[:, :, 3] = 255
    Image.fromarray(rgba, "RGBA").save(tmp_path / "input.png")

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    output = open_output(tmp_path / "output.png")
    assert output.mode == "RGB"
    assert np.array_equal(np.asarray(output), nearest(rgba[:, :, :3], 2))


@pytest.mark.parametrize(
    ("input_name", "output_format", "output_name"),
    [("input.png", None, "output.png"), ("input.jpg", "same_as_input", "output.jpg")],
)
def test_the_icc_profile_is_copied_to_the_output_and_the_preview(
    start_engine_with_fake: StartEngine,
    tmp_path: Path,
    input_name: str,
    output_format: str | None,
    output_name: str,
):
    profile = srgb_profile()
    Image.fromarray(random_pixels(30, 20, 3), "RGB").save(
        tmp_path / input_name, icc_profile=profile
    )
    request = job_run(
        tmp_path,
        input_name=input_name,
        output_path=str(tmp_path / output_name),
        params=image_params(output_format=output_format),
    )

    _, response = run_job(start_engine_with_fake(), request)

    assert_valid(response, "JobRunResponse")
    assert open_output(tmp_path / output_name).info["icc_profile"] == profile
    preview = open_output(Path(response["result"]["preview_path"]))
    assert preview.info["icc_profile"] == profile


def test_a_corrupt_jpeg_is_unsupported(start_engine_with_fake: StartEngine, tmp_path: Path):
    buffer = io.BytesIO()
    Image.fromarray(random_pixels(64, 64, 3), "RGB").save(buffer, format="JPEG")
    # A valid header, then the data stops halfway.
    (tmp_path / "input.jpg").write_bytes(buffer.getvalue()[: len(buffer.getvalue()) // 2])

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path, input_name="input.jpg"))

    assert_job_failed(response, "unsupported_input")
    assert_no_output(tmp_path)


@pytest.mark.parametrize(
    ("input_name", "pil_format"),
    [("input.bmp", "BMP"), ("input.gif", "GIF"), ("input.tif", "TIFF")],
)
def test_an_image_in_another_format_is_unsupported(
    start_engine_with_fake: StartEngine, tmp_path: Path, input_name: str, pil_format: str
):
    Image.new("RGB", (20, 20), RED).save(tmp_path / input_name, format=pil_format)

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path, input_name=input_name))

    assert_job_failed(response, "unsupported_input")
    assert_no_output(tmp_path)


def test_same_as_input_writes_webp_losslessly(start_engine_with_fake: StartEngine, tmp_path: Path):
    rgba = random_pixels(30, 20, 4)
    Image.fromarray(rgba, "RGBA").save(tmp_path / "input.webp", lossless=True, exact=True)
    request = job_run(
        tmp_path,
        input_name="input.webp",
        output_path=str(tmp_path / "output.webp"),
        params=image_params(output_format="same_as_input"),
    )

    _, response = run_job(start_engine_with_fake(), request)

    assert_valid(response, "JobRunResponse")
    output = open_output(tmp_path / "output.webp")
    assert output.format == "WEBP"
    assert np.array_equal(np.asarray(output.convert("RGBA")), nearest(rgba, 2))
    assert sorted(p.name for p in tmp_path.iterdir()) == [
        "input.webp",
        "output.preview.png",
        "output.webp",
    ]


def test_a_jpeg_is_written_as_png_by_default(start_engine_with_fake: StartEngine, tmp_path: Path):
    Image.new("RGB", (20, 20), RED).save(tmp_path / "input.jpg")

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path, input_name="input.jpg"))

    assert_valid(response, "JobRunResponse")
    assert open_output(tmp_path / "output.png").format == "PNG"


def test_the_preview_of_a_large_output_is_at_most_4096_px(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    Image.new("RGB", (1100, 300), RED).save(tmp_path / "input.png")
    request = job_run(tmp_path, model="fake_x4", params=image_params(target_scale=4))

    _, response = run_job(start_engine_with_fake(), request)

    assert_valid(response, "JobRunResponse")
    assert open_output(tmp_path / "output.png").size == (4400, 1200)
    preview = open_output(Path(response["result"]["preview_path"]))
    assert preview.format == "PNG"
    assert preview.size == (4096, 1117)
    assert (np.asarray(preview.convert("RGB")) == RED).all()


def test_a_16_bit_grey_png_keeps_its_shades(start_engine_with_fake: StartEngine, tmp_path: Path):
    shades = np.linspace(0, 65535, 24 * 16).reshape(16, 24).round().astype(np.uint16)
    Image.fromarray(shades).save(tmp_path / "input.png")

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    expected = np.rint(shades / 257).astype(np.uint8)[:, :, None].repeat(3, axis=2)
    assert np.array_equal(np.asarray(open_output(tmp_path / "output.png")), nearest(expected, 2))


def test_a_16_bit_grey_png_keeps_its_transparent_shade(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # Two shades that are the same in 8 bits, of which only the first is transparent.
    shades = np.array([[30000, 30001]], dtype=np.uint16).repeat(8, axis=0).repeat(8, axis=1)
    Image.fromarray(shades).save(tmp_path / "input.png", transparency=30000)

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    output = np.asarray(open_output(tmp_path / "output.png"))
    assert output.shape == (16, 32, 4)
    assert (output[:, :16, 3] == 0).all()
    assert (output[:, 16:] == (117, 117, 117, 255)).all()


def icc_profile(space: bytes, tags: dict[bytes, bytes], *, device_class: bytes) -> bytes:
    """An ICC version 2 profile of `space`, with the given tags beside the white point."""
    white = b"XYZ " + bytes(4) + struct.pack(">3i", 63190, 65536, 54061)
    tags = {b"wtpt": white, **tags}
    table, data = b"", b""
    start = 128 + 4 + 12 * len(tags)
    for name, tag in tags.items():
        table += name + struct.pack(">II", start + len(data), len(tag))
        data += tag + bytes(-len(tag) % 4)
    header = struct.pack(">I4sI", start + len(data), bytes(4), 0x02100000)
    header += device_class + space + (b"Lab " if space == b"CMYK" else b"XYZ ")
    header += bytes(12) + b"acsp" + bytes(28) + white[8:] + bytes(48)
    return header + struct.pack(">I", len(tags)) + table + data


def gray_profile(gamma: float) -> bytes:
    curve = b"curv" + bytes(4) + struct.pack(">IH", 1, round(gamma * 256)) + bytes(2)
    return icc_profile(b"GRAY", {b"kTRC": curve}, device_class=b"mntr")


def cmyk_profile() -> bytes:
    """A press whose cyan prints as a muted blue, Lab (55, -37, -50), and whose other inks are
    all black."""
    paper, cyan, black = (255, 128, 128), (140, 91, 78), (0, 128, 128)
    # One grid point for each combination of no ink and full ink, black (K) changing fastest.
    grid = [paper if inks == 0 else cyan if inks == 0b1000 else black for inks in range(16)]
    identity = struct.pack(">9i", 65536, 0, 0, 0, 65536, 0, 0, 0, 65536)
    lut = b"mft1" + bytes(4) + bytes([4, 3, 2, 0]) + identity
    lut += bytes(range(256)) * 4 + bytes(v for point in grid for v in point)
    lut += bytes(range(256)) * 3
    return icc_profile(b"CMYK", {b"A2B0": lut, b"A2B1": lut}, device_class=b"prtr")


def test_a_cmyk_jpeg_is_converted_through_its_own_profile(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    Image.new("CMYK", (20, 20), (255, 0, 0, 0)).save(
        tmp_path / "input.jpg", quality=95, icc_profile=cmyk_profile()
    )

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path, input_name="input.jpg"))

    assert_valid(response, "JobRunResponse")
    output = open_output(tmp_path / "output.png")
    # Lab (55, -37, -50) in sRGB, whose red it is just outside of; not (0, 255, 255).
    assert np.allclose(np.asarray(output)[20, 20], (0, 149, 220), atol=8)
    assert "icc_profile" not in output.info


@pytest.mark.parametrize("mode", ["L", "LA"])
def test_a_grey_image_is_converted_through_its_own_profile(
    start_engine_with_fake: StartEngine, tmp_path: Path, mode: str
):
    colour = 128 if mode == "L" else (128, 100)
    Image.new(mode, (20, 20), colour).save(tmp_path / "input.png", icc_profile=gray_profile(1.0))

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    output = open_output(tmp_path / "output.png")
    pixel = np.asarray(output)[20, 20]
    # Half of the light is much lighter than 128 in sRGB.
    assert np.allclose(pixel[:3], 188, atol=2)
    assert list(pixel[3:]) == ([] if mode == "L" else [100])
    assert "icc_profile" not in output.info


def test_an_unusable_grey_profile_is_ignored(start_engine_with_fake: StartEngine, tmp_path: Path):
    broken = bytes(16) + b"GRAY" + bytes(200)
    Image.new("L", (20, 20), 128).save(tmp_path / "input.png", icc_profile=broken)

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    assert (np.asarray(open_output(tmp_path / "output.png")) == 128).all()


def with_exif(jpeg: bytes, exif: bytes) -> bytes:
    """`jpeg` with `exif` split over as many APP1 segments as it needs, as cameras do."""
    size = 65000
    parts = [exif[i : i + size] for i in range(0, len(exif), size)]
    segments = (b"\xff\xe1" + struct.pack(">H", len(p) + 8) + b"Exif\0\0" + p for p in parts)
    return jpeg[:2] + b"".join(segments) + jpeg[2:]


@pytest.mark.parametrize("long_tag", [ExifTags.Base.MakerNote, ExifTags.Base.UserComment])
def test_a_jpeg_with_more_exif_than_a_jpeg_segment_holds_is_written_as_jpeg(
    start_engine_with_fake: StartEngine, tmp_path: Path, long_tag: int
):
    buffer = io.BytesIO()
    Image.new("RGB", (20, 20), RED).save(buffer, format="JPEG")
    exif = Image.Exif()
    exif[ExifTags.Base.Make] = "MintMancer test camera"
    exif.get_ifd(ExifTags.IFD.Exif)[long_tag] = bytes(70_000)
    data = exif.tobytes().removeprefix(b"Exif\0\0")
    (tmp_path / "input.jpg").write_bytes(with_exif(buffer.getvalue(), data))
    request = job_run(
        tmp_path, input_name="input.jpg", params=image_params(output_format="same_as_input")
    )

    _, response = run_job(start_engine_with_fake(), request)

    assert_valid(response, "JobRunResponse")
    output = open_output(tmp_path / "output.png")
    assert output.format == "JPEG"
    # Without the maker's notes the rest fits; anything else that long takes all of it along.
    kept = "MintMancer test camera" if long_tag == ExifTags.Base.MakerNote else None
    assert output.getexif().get(ExifTags.Base.Make) == kept


def test_a_webp_too_large_for_its_format_fails_before_it_is_upscaled(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    Image.new("RGB", (4096, 8), RED).save(tmp_path / "input.webp")
    request = job_run(
        tmp_path,
        input_name="input.webp",
        params=image_params(target_scale=4, output_format="same_as_input"),
    )

    progress, response = run_job(start_engine_with_fake(), request)

    assert_job_failed(response, "internal")
    assert progress == []
    assert_no_output(tmp_path)
