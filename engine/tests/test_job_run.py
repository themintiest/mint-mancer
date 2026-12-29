"""Running Image Upscaling Jobs through the real Engine process, with the fake upscaler.

The fake is a nearest-neighbour upscaler at its Model's Native scale (`fake_x2` and
`fake_x4`), so the expected output of a Job is known exactly.
"""

import ctypes
import re
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from job_requests import (
    HELLO,
    assert_job_failed,
    assert_no_output,
    job_run,
    read_image,
    run_job,
    write_image,
)
from PIL import Image

type StartEngine = Callable[..., EngineProcess]


def nearest(pixels: np.ndarray, scale: int) -> np.ndarray:
    return pixels.repeat(scale, axis=0).repeat(scale, axis=1)


def test_hello_lists_the_fake_models_as_usable(start_engine_with_fake: StartEngine):
    response = start_engine_with_fake().request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    models = {m["id"]: m for m in response["result"]["models"]}
    assert models.keys() == {"fake_x2", "fake_x4"}
    assert models["fake_x2"]["architecture"] == "fake_nearest"
    assert models["fake_x2"]["runtimes"] == ["fake"]
    assert models["fake_x2"]["status"] == "usable"


def test_a_job_writes_the_upscaled_image_without_seams(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # Larger than one CPU tile in both directions, so the image is split into tiles.
    pixels = write_image(tmp_path / "input.png", 300, 280)
    request = job_run(tmp_path)

    _, response = run_job(start_engine_with_fake(), request)

    assert_valid(response, "JobRunResponse")
    output = tmp_path / "output.png"
    assert response["result"]["output_path"] == str(output)
    assert response["result"]["preview_path"] == str(tmp_path / "output.preview.png")
    assert np.array_equal(read_image(output), nearest(pixels, 2))
    # The Preview of an output that fits in 4096 px is the output at full size.
    assert np.array_equal(read_image(tmp_path / "output.preview.png"), nearest(pixels, 2))
    assert sorted(p.name for p in tmp_path.iterdir()) == [
        "input.png",
        "output.png",
        "output.preview.png",
    ]


def test_a_job_reports_progress_up_to_its_total(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 300, 280)

    notifications, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    assert len(notifications) > 1
    progress = [(n["params"]["done"], n["params"]["total"]) for n in notifications]
    assert all(n["params"]["job_id"] == "job-1" for n in notifications)
    assert [done for done, _ in progress] == sorted(done for done, _ in progress)
    assert all(0 <= done <= total for done, total in progress)
    assert progress[-1][0] == progress[-1][1]


@pytest.mark.parametrize(
    ("model", "target_scale"),
    [("fake_x2", 3), ("fake_x4", 2), ("fake_x4", 3)],
)
def test_the_output_is_resampled_from_the_native_scale_to_the_target_scale(
    start_engine_with_fake: StartEngine, tmp_path: Path, model: str, target_scale: int
):
    Image.new("RGB", (37, 23), (200, 40, 90)).save(tmp_path / "input.png")

    _, response = run_job(
        start_engine_with_fake(), job_run(tmp_path, model=model, target_scale=target_scale)
    )

    assert_valid(response, "JobRunResponse")
    output = read_image(tmp_path / "output.png")
    assert output.shape == (23 * target_scale, 37 * target_scale, 3)
    # A flat colour stays flat through upscaling and resampling.
    assert (output == (200, 40, 90)).all()


def test_cpu_tiles_are_sized_from_the_free_memory(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    pixels = write_image(tmp_path / "input.png", 300, 280)
    # Tiles of the usual CPU size need far more memory than the free RAM at 64 GiB per
    # pixel, so the first tile is already of the smallest size, 32 px: 10 x 9 tiles. That
    # many tiles never run out of memory first, which would also leave its log line.
    engine = start_engine_with_fake(cpu_bytes_per_pixel=64 * 2**30)

    notifications, response = run_job(engine, job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    assert np.array_equal(read_image(tmp_path / "output.png"), nearest(pixels, 2))
    assert len(notifications) == 10 * 9
    assert "Out of memory" not in engine.log()


@pytest.mark.parametrize(
    "free_mib",
    [
        pytest.param(1024, id="smaller-tiles"),
        # Too little for the smallest tile with all of its context.
        pytest.param(300, id="less-context"),
    ],
)
def test_a_tile_with_its_context_leaves_a_quarter_of_a_small_free_memory(
    start_engine_with_fake: StartEngine, tmp_path: Path, free_mib: int
):
    """A tile's context counts for more the smaller the tile is: with little free memory, it
    alone could take what a tile's plan leaves free."""
    write_image(tmp_path / "input.png", 400, 400)
    free = available_ram()
    bytes_per_pixel = bytes_per_pixel_as_if_free(free, free_mib)
    engine = start_engine_with_fake(cpu_bytes_per_pixel=bytes_per_pixel)

    _, response = run_job(engine, job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    largest = re.search(r"largest tile (\d+)x(\d+) px", engine.log())
    assert largest, "The log has no tiling line"
    share = int(largest[1]) * int(largest[2]) * bytes_per_pixel / free
    # The Engine takes its own reading of the free RAM, which moves a little.
    assert 0.6 < share < 0.85


@pytest.mark.parametrize(
    "largest_that_fits",
    [
        pytest.param(100, id="the-smallest-tile"),
        # The smallest tile, 32 px, fits only with less than its 32 px of context.
        pytest.param(70, id="the-smallest-tile-with-less-context"),
    ],
)
def test_small_tiles_shrink_as_far_as_they_can_after_out_of_memory(
    start_engine_with_fake: StartEngine, tmp_path: Path, largest_that_fits: int
):
    pixels = write_image(tmp_path / "input.png", 300, 280)
    # Tiles start at about 60 px, less than twice the smallest.
    engine = start_engine_with_fake(
        cpu_bytes_per_pixel=bytes_per_pixel_as_if_free(available_ram(), 900),
        oom_above=largest_that_fits,
    )

    _, response = run_job(engine, job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    assert "Out of memory at tile size" in engine.log()
    assert np.array_equal(read_image(tmp_path / "output.png"), nearest(pixels, 2))


def bytes_per_pixel_as_if_free(free: int, mib: int) -> int:
    """The bytes per pixel that size tiles from `free` bytes as a Model that needs 44 KiB per
    pixel would size them from `mib` MiB."""
    return free // (mib * 1024 // 44)


def available_ram() -> int:
    """The physical memory Windows reports as available, in bytes."""
    # MEMORYSTATUSEX: two 32-bit fields, then seven 64-bit ones, the second of them
    # ullAvailPhys.
    status = (ctypes.c_uint64 * 8)()
    ctypes.cast(status, ctypes.POINTER(ctypes.c_uint32))[0] = ctypes.sizeof(status)
    assert ctypes.windll.kernel32.GlobalMemoryStatusEx(status)
    return status[2]


def test_tiles_shrink_after_out_of_memory_until_the_job_succeeds(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    pixels = write_image(tmp_path / "input.png", 300, 280)

    # Only tiles of at most 100 px, with their context, fit, far below the initial CPU tile size.
    notifications, response = run_job(start_engine_with_fake(oom_above=100), job_run(tmp_path))

    assert_valid(response, "JobRunResponse")
    assert np.array_equal(read_image(tmp_path / "output.png"), nearest(pixels, 2))
    done = [n["params"]["done"] for n in notifications]
    assert done == sorted(done)


def test_out_of_memory_at_the_smallest_tile_fails_the_job_and_leaves_no_output(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 300, 280)

    _, response = run_job(start_engine_with_fake(oom_above=8), job_run(tmp_path))

    assert_job_failed(response, "out_of_memory")
    assert_no_output(tmp_path)


def test_running_out_of_ram_has_a_code_of_its_own(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 10, 10)

    # An output of 1,000,000 x 1,000,000 px, which no PC has the RAM for.
    _, response = run_job(start_engine_with_fake(), job_run(tmp_path, target_scale=100_000))

    assert_job_failed(response, "out_of_ram")
    assert_no_output(tmp_path)


def test_a_job_runs_after_one_whose_thread_could_not_start(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 20, 20)
    engine = start_engine_with_fake(no_thread=1)

    failed = engine.request(job_run(tmp_path, 1))
    _, response = run_job(engine, job_run(tmp_path, 2))

    assert_valid(failed, "ErrorResponse")
    assert failed["error"]["code"] == -32603
    assert_valid(response, "JobRunResponse")
    exit_code, _ = engine.close()
    assert exit_code == 0


def test_cancel_stops_the_job_promptly_and_leaves_no_output(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 600, 600)
    engine = start_engine_with_fake(tile_delay=0.2)
    engine.send(job_run(tmp_path))
    first = engine.receive()
    assert_valid(first, "JobProgressNotification")

    cancel = {"jsonrpc": "2.0", "id": 2, "method": "job.cancel", "params": {"job_id": "job-1"}}
    assert_valid(cancel, "JobCancelRequest")
    cancelled_at = time.monotonic()
    engine.send(cancel)
    responses = {}
    while len(responses) < 2:
        message = engine.receive()
        if "id" in message:
            responses[message["id"]] = message
    elapsed = time.monotonic() - cancelled_at

    assert_valid(responses[2], "JobCancelResponse")
    assert_job_failed(responses[1], "cancelled")
    assert elapsed < 2
    assert_no_output(tmp_path)
    assert_valid(engine.request(HELLO), "EngineHelloResponse")


def test_cancelling_a_job_that_is_not_running_is_acknowledged(
    start_engine_with_fake: StartEngine,
):
    cancel = {"jsonrpc": "2.0", "id": 5, "method": "job.cancel", "params": {"job_id": "gone"}}

    response = start_engine_with_fake().request(cancel)

    assert_valid(response, "JobCancelResponse")


def test_the_engine_exits_mid_job_when_stdin_closes_and_leaves_no_output(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 600, 600)
    engine = start_engine_with_fake(tile_delay=0.2)
    engine.send(job_run(tmp_path))
    assert_valid(engine.receive(), "JobProgressNotification")

    exit_code, _ = engine.close()

    assert exit_code == 0
    assert_no_output(tmp_path)


@pytest.mark.parametrize("content", [b"", b"not an image at all"])
def test_an_unreadable_input_is_unsupported(
    start_engine_with_fake: StartEngine, tmp_path: Path, content: bytes
):
    (tmp_path / "input.png").write_bytes(content)

    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_job_failed(response, "unsupported_input")
    assert_no_output(tmp_path)


def test_a_missing_input_is_unsupported(start_engine_with_fake: StartEngine, tmp_path: Path):
    _, response = run_job(start_engine_with_fake(), job_run(tmp_path))

    assert_job_failed(response, "unsupported_input")


@pytest.mark.parametrize("value", ["nan", "inf"])
def test_a_tile_with_a_value_that_isnt_finite_fails_the_job_and_writes_no_image(
    start_engine_with_fake: StartEngine, tmp_path: Path, value: str
):
    """Written as an image, such a tile would come out black or white in places."""
    engine = start_engine_with_fake(not_finite=value)
    write_image(tmp_path / "input.png", 8, 8)

    _, response = run_job(engine, job_run(tmp_path))

    assert_job_failed(response, "internal")
    assert "NonFiniteOutput" in engine.log()
    assert_no_output(tmp_path)


def test_an_unexpected_failure_is_internal_and_the_engine_keeps_running(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake(fail=1)

    _, response = run_job(engine, job_run(tmp_path))

    assert_job_failed(response, "internal")
    assert_no_output(tmp_path)
    assert_valid(engine.request(HELLO), "EngineHelloResponse")


def test_jobs_run_one_after_another_in_one_engine(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    pixels = write_image(tmp_path / "input.png", 50, 40)
    engine = start_engine_with_fake()

    for request_id in (1, 2):
        _, response = run_job(engine, job_run(tmp_path, request_id))
        assert_valid(response, "JobRunResponse")

    assert np.array_equal(read_image(tmp_path / "output.png"), nearest(pixels, 2))


@pytest.mark.parametrize(
    "overrides",
    [
        {"task": "frame_interpolation"},
        {"device": "no_such_device"},
        {"input_path": "relative/input.png"},
        {"output_path": "relative/output.png"},
        {"params": {"target_scale": 0}},
        {"params": {}},
        {"params": {"target_scale": 2, "output_format": "tiff"}},
        {"params": {"target_scale": 2, "output_format": ["png"]}},
        {"params": {"target_scale": 2, "colour": "red"}},
    ],
)
def test_a_malformed_job_is_invalid_params(
    start_engine_with_fake: StartEngine, tmp_path: Path, overrides: dict[str, Any]
):
    write_image(tmp_path / "input.png", 20, 20)
    request = job_run(tmp_path, **overrides)

    response = start_engine_with_fake().request(request)

    assert_valid(response, "ErrorResponse")
    assert response["error"]["code"] == -32602
    assert_no_output(tmp_path)


def test_a_job_with_an_unknown_model_fails_with_model_unavailable(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 20, 20)
    engine = start_engine_with_fake()

    _, response = run_job(engine, job_run(tmp_path, model="no_such_model"))

    assert_job_failed(response, "model_unavailable")
    assert_no_output(tmp_path)
    assert_valid(engine.request(HELLO), "EngineHelloResponse")
