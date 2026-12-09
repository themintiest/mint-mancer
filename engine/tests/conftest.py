"""Shared fixtures: the real Engine process and the protocol schema."""

import json
import subprocess
import sys
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import pytest
from jsonschema import Draft202012Validator

SCHEMA_PATH = Path(__file__).resolve().parents[2] / "protocol" / "protocol.schema.json"
SCHEMA: dict[str, Any] = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))


def assert_valid(message: object, definition: str) -> None:
    """Fail unless `message` matches `$defs/<definition>` in the protocol schema."""
    schema = {"$ref": f"#/$defs/{definition}", "$defs": SCHEMA["$defs"]}
    errors = sorted(Draft202012Validator(schema).iter_errors(message), key=str)
    assert not errors, f"{definition}: " + "; ".join(e.message for e in errors)


class EngineProcess:
    """The real Engine, spoken to over stdio, one line per message."""

    def __init__(self) -> None:
        self.process = subprocess.Popen(
            [sys.executable, "-m", "mintmancer_engine"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )

    def send_line(self, line: bytes) -> None:
        assert self.process.stdin is not None
        self.process.stdin.write(line + b"\n")
        self.process.stdin.flush()

    def send(self, message: object) -> None:
        self.send_line(json.dumps(message).encode("utf-8"))

    def receive(self) -> Any:
        assert self.process.stdout is not None
        line = self.process.stdout.readline()
        assert line, "the Engine closed stdout"
        return json.loads(line)

    def request(self, message: object) -> Any:
        self.send(message)
        return self.receive()

    def close(self) -> tuple[int, bytes]:
        """Close stdin and return the exit code and whatever stdout still held."""
        stdout, _ = self.process.communicate(timeout=30)
        return self.process.returncode, stdout


@pytest.fixture
def engine() -> Iterator[EngineProcess]:
    process = EngineProcess()
    yield process
    if process.process.poll() is None:
        process.process.kill()
        process.process.wait()
