"""The stdio server: reads one message per line, dispatches it to a method, writes the response.

stdout carries only the messages written here. Everything else goes to the log.
"""

import json
import logging
import threading
from collections.abc import Callable
from functools import partial
from pathlib import Path
from typing import BinaryIO

from mintmancer_engine.jobs import JobRunner, check_availability
from mintmancer_engine.rpc.messages import (
    INTERNAL_ERROR,
    INVALID_PARAMS,
    INVALID_REQUEST,
    METHOD_NOT_FOUND,
    PARSE_ERROR,
    Json,
    RpcError,
    error_response,
)
from mintmancer_engine.rpc.methods import cancel_job, hello, run_job

logger = logging.getLogger(__name__)

# What a handler returns: the response's result, or None when the response comes later.
type Handler = Callable[[Json, int | str | None], Json | None]


class _Server:
    def __init__(self, stdout: BinaryIO, engine_version: str, packages_dir: Path | None) -> None:
        self._stdout = stdout
        self._write_lock = threading.Lock()
        availability = check_availability(packages_dir, engine_version)
        self._jobs = JobRunner(availability)
        self._methods: dict[str, Handler] = {
            "engine.hello": partial(hello, engine_version, availability),
            "job.run": partial(run_job, self._jobs, self._write),
            "job.cancel": partial(cancel_job, self._jobs),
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
        # ASCII, with every other character escaped: whatever text a message holds, even
        # half of a UTF-16 surrogate pair from a file name, the line is valid UTF-8.
        line = json.dumps(message).encode("ascii") + b"\n"
        with self._write_lock:
            self._stdout.write(line)
            self._stdout.flush()

    def _handle(self, raw: bytes) -> Json | None:
        try:
            message = json.loads(raw)
        except (UnicodeDecodeError, json.JSONDecodeError):
            logger.warning("Unparsable message on stdin")
            return error_response(None, PARSE_ERROR, "Parse error")

        if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":  # pyright: ignore[reportUnknownMemberType]  # json.loads returns Any
            return error_response(None, INVALID_REQUEST, "Invalid request")
        request: Json = message  # pyright: ignore[reportUnknownVariableType]  # checked to be a dict above
        request_id = request.get("id")
        is_notification = "id" not in request
        if not isinstance(request_id, int | str | None) or isinstance(request_id, bool):
            return error_response(None, INVALID_REQUEST, "Invalid request id")

        method = request.get("method")
        params = request.get("params", {})
        if not isinstance(method, str):
            return error_response(request_id, INVALID_REQUEST, "Invalid request")
        handler = self._methods.get(method)
        if handler is None:
            return (
                None
                if is_notification
                else error_response(request_id, METHOD_NOT_FOUND, "Method not found")
            )
        if not isinstance(params, dict):
            return error_response(request_id, INVALID_PARAMS, "params must be an object")

        try:
            result = handler(params, None if is_notification else request_id)  # pyright: ignore[reportUnknownArgumentType]  # checked to be a dict above
        except RpcError as error:
            return (
                None if is_notification else error_response(request_id, error.code, error.message)
            )
        except Exception:
            logger.exception("%s failed", method)
            return (
                None
                if is_notification
                else error_response(request_id, INTERNAL_ERROR, "Internal error")
            )
        if is_notification or result is None:
            return None
        return {"jsonrpc": "2.0", "id": request_id, "result": result}


def serve(
    stdin: BinaryIO, stdout: BinaryIO, engine_version: str, packages_dir: Path | None
) -> None:
    """Check what is installed and usable under `packages_dir`, then answer requests until
    stdin closes."""
    _Server(stdout, engine_version, packages_dir).serve(stdin)
