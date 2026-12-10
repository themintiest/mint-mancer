"""Running Image Upscaling Jobs through the real Engine process, with the fake upscaler.

The fake is a nearest-neighbour upscaler at its Model's Native scale (`fake_x2` and
`fake_x4`), so the expected output of a Job is known exactly.
"""

import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import numpy as np
import pytest
from conftest import EngineProcess, assert_valid
from PIL import Image

type StartEngine = Callable[..., EngineProcess]

HELLO = {"jsonrpc": "2.0", "id": "hello", "method": "engine.hello"}


def write_image(path: Path, width: int, height: int, seed: int = 0) -> np.ndarray:
    pixels = np.random.default_rng(seed).integers(0, 256, (height, width, 3), dtype=np.uint8)
    Image.fromarray(pixels).save(path)
    return pixels


def read_image(path: Path) -> np.ndarray:
    with Image.open(path) as image:
        return np.asarray(image.convert("RGB"))


def nearest(pixels: np.ndarray, scale: int) -> np.ndarray:
    return pixels.repeat(scale, axis=0).repeat(scale, axis=1)


def job_run(
    tmp_path: Path,
    request_id: int = 1,
    *,
    model: str = "fake_x2",
    target_scale: int = 2,
    input_name: str = "input.png",
    **overrides: Any,
) -> dict[str, Any]:
    params: dict[str, Any] = {
        "job_id": f"job-{request_id}",
        "task": "image_upscaling",
        "input_path": str(tmp_path / input_name),
        "output_path": str(tmp_path / "output.png"),
        "model": model,
        "device": "cpu",
        "params": {"target_scale": target_scale},
    }
    params.update(overrides)
    request = {"jsonrpc": "2.0", "id": request_id, "method": "job.run", "params": params}
    return request


def run_job(engine: EngineProcess, request: dict[str, Any]) -> tuple[list[Any], Any]:
    """Send a job.run and collect its progress notifications until its response arrives."""
    assert_valid(request, "JobRunRequest")
    engine.send(request)
    notifications = []
    while True:
        message = engine.receive()
        if "id" in message:
            assert message["id"] == request["id"]
            return notifications, message
        assert_valid(message, "JobProgressNotification")
        notifications.append(message)


def assert_no_output(tmp_path: Path) -> None:
    """Neither an output nor a Preview was left behind."""
    assert not (tmp_path / "output.png").exists()
    assert not (tmp_path / "output.preview.png").exists()


def assert_job_failed(response: Any, code: str) -> None:
    assert_valid(response, "ErrorResponse")
    assert response["error"]["code"] == -32000
    assert response["error"]["data"] == {"code": code, "params": {}}


def test_hello_lists_the_fake_models_as_usable(start_engine_with_fake: StartEngine):
    response = start_engine_with_fake().request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    models = {m["id"]: m for m in response["result"]["models"]}
    assert models.keys() == {"fake_x2", "fake_x4"}
    assert models["fake_x2"]["architecture"] == "fake_nearest"
    assert models["fake_x2"]["runtime"] == "fake"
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


def test_tiles_shrink_after_out_of_memory_until_the_job_succeeds(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    pixels = write_image(tmp_path / "input.png", 300, 280)

    # Only tiles of at most 60 px fit, far below the initial CPU tile size.
    notifications, response = run_job(start_engine_with_fake(oom_above=60), job_run(tmp_path))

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
