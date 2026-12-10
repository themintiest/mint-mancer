"""Image files in and out of Image Upscaling Jobs: formats, orientation, alpha, metadata and
the Preview, through the real Engine process with the fake upscaler.
"""

import io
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
