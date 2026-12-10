"""Running Jobs through the protocol: `job.run` requests, their outcomes, and image files."""

from pathlib import Path
from typing import Any

import numpy as np
from conftest import EngineProcess, assert_valid
from PIL import Image

HELLO = {"jsonrpc": "2.0", "id": "hello", "method": "engine.hello"}


def write_image(path: Path, width: int, height: int, seed: int = 0) -> np.ndarray:
    pixels = np.random.default_rng(seed).integers(0, 256, (height, width, 3), dtype=np.uint8)
    Image.fromarray(pixels).save(path)
    return pixels


def read_image(path: Path) -> np.ndarray:
    with Image.open(path) as image:
        return np.asarray(image.convert("RGB"))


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
