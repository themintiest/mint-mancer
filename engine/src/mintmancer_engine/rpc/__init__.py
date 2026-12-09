"""JSON-RPC 2.0 over stdio: one UTF-8 JSON message per line.

stdout carries only the messages written here. Everything else goes to the log.
"""

import json
import logging
import threading
from collections.abc import Callable
from typing import BinaryIO

from mintmancer_engine.devices import Device, detect_devices
from mintmancer_engine.jobs import (
    MODELS,
    TASKS,
    Busy,
    InvalidJob,
    JobFailed,
    JobOutcome,
    JobRunner,
    JobSucceeded,
)

logger = logging.getLogger(__name__)

# Must equal `x-protocol-version` in protocol/protocol.schema.json.
PROTOCOL_VERSION = 1

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
# A Job failed; `data` holds the reason as a protocol error code.
JOB_FAILED = -32000

type Json = dict[str, object]


class RpcError(Exception):
    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def _hello_result(engine_version: str) -> Json:
    return {
        "protocol_version": PROTOCOL_VERSION,
        "engine_version": engine_version,
        "devices": [_device_json(device) for device in detect_devices()],
        "models": [
            {"id": model.id, "architecture": model.architecture, "runtime": model.runtime}
            for model in MODELS.values()
        ],
        "tasks": [
            {"id": task_id, "media_type": task.media_type} for task_id, task in TASKS.items()
        ],
    }


def _device_json(device: Device) -> Json:
    message: Json = {"id": device.id, "kind": device.kind}
    if device.name is not None:
        message["name"] = device.name
    if device.memory_bytes is not None:
        message["memory_bytes"] = device.memory_bytes
    if device.driver_version is not None:
        message["driver_version"] = device.driver_version
    if device.reason is None:
        message["status"] = "usable"
    else:
        message["status"] = "unusable"
        message["reason"] = {"code": device.reason.code, "params": dict(device.reason.params)}
    return message


def _job_outcome_response(request_id: int | str, outcome: JobOutcome) -> Json:
    match outcome:
        case JobSucceeded(output_path, preview_path):
            result: Json = {"output_path": str(output_path), "preview_path": str(preview_path)}
            return {"jsonrpc": "2.0", "id": request_id, "result": result}
        case JobFailed(code):
            error: Json = {"code": JOB_FAILED, "message": "Job failed"}
            error["data"] = {"code": code, "params": {}}
            return {"jsonrpc": "2.0", "id": request_id, "error": error}


# What a handler returns: the response's result, or None when the response comes later.
type Handler = Callable[[Json, int | str | None], Json | None]


class _Server:
    def __init__(self, stdout: BinaryIO, engine_version: str) -> None:
        self._stdout = stdout
        self._engine_version = engine_version
        self._write_lock = threading.Lock()
        self._jobs = JobRunner()
        self._methods: dict[str, Handler] = {
            "engine.hello": self._hello,
            "job.run": self._job_run,
            "job.cancel": self._job_cancel,
        }

    def serve(self, stdin: BinaryIO) -> None:
        try:
            for raw in stdin:
                if not raw.strip():
                    continue
                response = self._handle(raw)
                if response is not None:
                    self._write(response)
        finally:
            # stdin closed: stop the running Job, if any, so it leaves no output behind.
            self._jobs.shutdown()

    def _write(self, message: Json) -> None:
        line = json.dumps(message, ensure_ascii=False).encode("utf-8") + b"\n"
        with self._write_lock:
            self._stdout.write(line)
            self._stdout.flush()

    def _hello(self, params: Json, request_id: int | str | None) -> Json:
        if params:
            raise RpcError(INVALID_PARAMS, "engine.hello takes no parameters")
        return _hello_result(self._engine_version)

    def _job_run(self, params: Json, request_id: int | str | None) -> None:
        if request_id is None:
            raise RpcError(INVALID_REQUEST, "job.run needs a request id")

        def report(job_id: str, done: int, total: int) -> None:
            progress: Json = {"job_id": job_id, "done": done, "total": total}
            self._write({"jsonrpc": "2.0", "method": "job.progress", "params": progress})

        def finished(outcome: JobOutcome) -> None:
            self._write(_job_outcome_response(request_id, outcome))

        try:
            self._jobs.start(params, report, finished)
        except InvalidJob as error:
            raise RpcError(INVALID_PARAMS, str(error)) from error
        except Busy as error:
            raise RpcError(INVALID_REQUEST, "a Job is already running") from error

    def _job_cancel(self, params: Json, request_id: int | str | None) -> Json:
        job_id = params.get("job_id")
        if not isinstance(job_id, str) or params.keys() != {"job_id"}:
            raise RpcError(INVALID_PARAMS, "job.cancel takes a job_id")
        self._jobs.cancel(job_id)
        return {}

    def _handle(self, raw: bytes) -> Json | None:
        try:
            message = json.loads(raw)
        except (UnicodeDecodeError, json.JSONDecodeError):
            logger.warning("Unparsable message on stdin")
            return _error(None, PARSE_ERROR, "Parse error")

        if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":  # pyright: ignore[reportUnknownMemberType]  # json.loads returns Any
            return _error(None, INVALID_REQUEST, "Invalid request")
        request: Json = message  # pyright: ignore[reportUnknownVariableType]  # checked to be a dict above
        request_id = request.get("id")
        is_notification = "id" not in request
        if not isinstance(request_id, int | str | None) or isinstance(request_id, bool):
            return _error(None, INVALID_REQUEST, "Invalid request id")

        method = request.get("method")
        params = request.get("params", {})
        if not isinstance(method, str):
            return _error(request_id, INVALID_REQUEST, "Invalid request")
        handler = self._methods.get(method)
        if handler is None:
            return (
                None
                if is_notification
                else _error(request_id, METHOD_NOT_FOUND, "Method not found")
            )
        if not isinstance(params, dict):
            return _error(request_id, INVALID_PARAMS, "params must be an object")

        try:
            result = handler(params, None if is_notification else request_id)  # pyright: ignore[reportUnknownArgumentType]  # checked to be a dict above
        except RpcError as error:
            return None if is_notification else _error(request_id, error.code, error.message)
        except Exception:
            logger.exception("%s failed", method)
            return None if is_notification else _error(request_id, INTERNAL_ERROR, "Internal error")
        if is_notification or result is None:
            return None
        return {"jsonrpc": "2.0", "id": request_id, "result": result}


def serve(stdin: BinaryIO, stdout: BinaryIO, engine_version: str) -> None:
    """Answer requests until stdin closes."""
    _Server(stdout, engine_version).serve(stdin)


def _error(request_id: object, code: int, message: str) -> Json:
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}
