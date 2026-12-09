"""JSON-RPC 2.0 over stdio: one UTF-8 JSON message per line.

stdout carries only the messages written here. Everything else goes to the log.
"""

import json
import logging
from collections.abc import Callable
from typing import BinaryIO

from mintmancer_engine.devices import Device, detect_devices
from mintmancer_engine.jobs import TASKS

logger = logging.getLogger(__name__)

# Must equal `x-protocol-version` in protocol/protocol.schema.json.
PROTOCOL_VERSION = 1

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603

type Json = dict[str, object]


class RpcError(Exception):
    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def _hello(params: Json, engine_version: str) -> Json:
    if params:
        raise RpcError(INVALID_PARAMS, "engine.hello takes no parameters")
    return {
        "protocol_version": PROTOCOL_VERSION,
        "engine_version": engine_version,
        "devices": [_device_json(device) for device in detect_devices()],
        # Installed Models are discovered from Packages; none are known yet.
        "models": [],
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


METHODS: dict[str, Callable[[Json, str], Json]] = {
    "engine.hello": _hello,
}


def serve(stdin: BinaryIO, stdout: BinaryIO, engine_version: str) -> None:
    """Answer requests until stdin closes."""
    for raw in stdin:
        if not raw.strip():
            continue
        response = _handle(raw, engine_version)
        if response is not None:
            stdout.write(json.dumps(response, ensure_ascii=False).encode("utf-8") + b"\n")
            stdout.flush()


def _handle(raw: bytes, engine_version: str) -> Json | None:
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
    handler = METHODS.get(method)
    if handler is None:
        return None if is_notification else _error(request_id, METHOD_NOT_FOUND, "Method not found")
    if not isinstance(params, dict):
        return _error(request_id, INVALID_PARAMS, "params must be an object")

    try:
        result = handler(params, engine_version)  # pyright: ignore[reportUnknownArgumentType]  # checked to be a dict above
    except RpcError as error:
        return _error(request_id, error.code, error.message)
    except Exception:
        logger.exception("%s failed", method)
        return _error(request_id, INTERNAL_ERROR, "Internal error")
    if is_notification:
        return None
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def _error(request_id: object, code: int, message: str) -> Json:
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}
