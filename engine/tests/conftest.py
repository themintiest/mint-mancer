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
    """The real Engine, spoken to over stdio, one line per message.

    Its %LOCALAPPDATA% is `local_app_data`, so its log is written there.
    """

    def __init__(self, local_app_data: Path, env: dict[str, str] | None = None) -> None:
        env = dict(os.environ if env is None else env)
        env["LOCALAPPDATA"] = str(local_app_data)
        self.log_folder = local_app_data / "MintMancer" / "logs"
        self.process = subprocess.Popen(
            [sys.executable, "-m", "mintmancer_engine"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            # The log file has everything stderr gets. Nothing reads stderr here, so a
            # pipe could fill up and block the Engine.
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

    def log(self) -> str:
        """The current log file's text."""
        return (self.log_folder / "engine.log").read_text(encoding="utf-8")


@pytest.fixture
def local_app_data(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """The Engine's %LOCALAPPDATA%, apart from `tmp_path`, which holds a Job's files."""
    return tmp_path_factory.mktemp("local_app_data")


@pytest.fixture
def engine(local_app_data: Path) -> Iterator[EngineProcess]:
    process = EngineProcess(local_app_data)
    yield process
    process.stop()


@pytest.fixture
def start_engine_with_fake(local_app_data: Path) -> Iterator[Callable[..., EngineProcess]]:
    """Start the real Engine with the fake upscaler (tests/fakes) injected.

    Keyword arguments configure the fake, for example `oom_above=64` sets
    MINTMANCER_FAKE_OOM_ABOVE. `env` sets other environment variables.
    """
    started: list[EngineProcess] = []

    def start(*, env: dict[str, str] | None = None, **fake_settings: object) -> EngineProcess:
        full_env = {k: v for k, v in os.environ.items() if not k.startswith("MINTMANCER_FAKE_")}
        full_env["PYTHONPATH"] = os.pathsep.join(
            filter(None, [str(FAKES), full_env.get("PYTHONPATH")])
        )
        for name, value in fake_settings.items():
            full_env[f"MINTMANCER_FAKE_{name.upper()}"] = str(value)
        full_env.update(env or {})
        process = EngineProcess(local_app_data, full_env)
        started.append(process)
        return process

    yield start
    for process in started:
        process.stop()
