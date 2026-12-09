"""Shared fixtures: the real Engine process and the protocol schema."""

import json
import os
import subprocess
import sys
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

import pytest
from jsonschema import Draft202012Validator

SCHEMA_PATH = Path(__file__).resolve().parents[2] / "protocol" / "protocol.schema.json"
SCHEMA: dict[str, Any] = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
FAKES = Path(__file__).resolve().parent / "fakes"


def assert_valid(message: object, definition: str) -> None:
    """Fail unless `message` matches `$defs/<definition>` in the protocol schema."""
    schema = {"$ref": f"#/$defs/{definition}", "$defs": SCHEMA["$defs"]}
    errors = sorted(Draft202012Validator(schema).iter_errors(message), key=str)
    assert not errors, f"{definition}: " + "; ".join(e.message for e in errors)


class EngineProcess:
    """The real Engine, spoken to over stdio, one line per message."""

    def __init__(self, env: dict[str, str] | None = None) -> None:
        self.process = subprocess.Popen(
            [sys.executable, "-m", "mintmancer_engine"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            # stderr is the log. Nothing reads it, so a pipe could fill up and block the Engine.
            stderr=subprocess.DEVNULL,
            env=env,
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

    def stop(self) -> None:
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()


@pytest.fixture
def engine() -> Iterator[EngineProcess]:
    process = EngineProcess()
    yield process
    process.stop()


@pytest.fixture
def start_engine_with_fake() -> Iterator[Callable[..., EngineProcess]]:
    """Start the real Engine with the fake upscaler (tests/fakes) injected.

    Keyword arguments configure the fake, for example `oom_above=64` sets
    MINTMANCER_FAKE_OOM_ABOVE.
    """
    started: list[EngineProcess] = []

    def start(**fake_settings: object) -> EngineProcess:
        env = {k: v for k, v in os.environ.items() if not k.startswith("MINTMANCER_FAKE_")}
        env["PYTHONPATH"] = os.pathsep.join(filter(None, [str(FAKES), env.get("PYTHONPATH")]))
        for name, value in fake_settings.items():
            env[f"MINTMANCER_FAKE_{name.upper()}"] = str(value)
        process = EngineProcess(env)
        started.append(process)
        return process

    yield start
    for process in started:
        process.stop()
