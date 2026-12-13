"""Shared fixtures: the real Engine process and the protocol schema."""

import json
import os
import subprocess
import sys
from collections.abc import Callable, Iterator, Sequence
from pathlib import Path
from typing import Any

import pytest
from jsonschema import Draft202012Validator
from package_folders import FAKE_MODEL_PACKAGE, model_manifest, write_package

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

    Its %LOCALAPPDATA% is `local_app_data`, so its log is written there. It is started with
    `--packages-dir packages_dir` when that is given, then `--import-path <folder>` for each
    of `import_paths`, in the folder `cwd`. `interpreter_flags`, such as `-I`, go to Python
    before `-m mintmancer_engine`.
    """

    def __init__(
        self,
        local_app_data: Path,
        env: dict[str, str] | None = None,
        packages_dir: Path | None = None,
        cwd: Path | None = None,
        *,
        interpreter_flags: Sequence[str] = (),
        import_paths: Sequence[Path] = (),
    ) -> None:
        env = dict(os.environ if env is None else env)
        env["LOCALAPPDATA"] = str(local_app_data)
        self.log_folder = local_app_data / "MintMancer" / "logs"
        args = [sys.executable, *interpreter_flags, "-m", "mintmancer_engine"]
        if packages_dir is not None:
            args += ["--packages-dir", str(packages_dir)]
        for folder in import_paths:
            args += ["--import-path", str(folder)]
        self.process = subprocess.Popen(
            args,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            # The log file has everything stderr gets. Nothing reads stderr here, so a
            # pipe could fill up and block the Engine.
            stderr=subprocess.DEVNULL,
            env=env,
            cwd=cwd,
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
def packages_dir(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """An empty packages folder, apart from `tmp_path`."""
    return tmp_path_factory.mktemp("packages")


@pytest.fixture
def engine(local_app_data: Path) -> Iterator[EngineProcess]:
    process = EngineProcess(local_app_data)
    yield process
    process.stop()


@pytest.fixture
def start_engine_with_fake(
    local_app_data: Path, packages_dir: Path
) -> Iterator[Callable[..., EngineProcess]]:
    """Start the real Engine with the fake upscaler (tests/fakes) injected.

    By default its packages folder is `packages_dir` with the fake Model package
    (`fake_x2`, `fake_x4`) installed; pass `packages=` another folder to start it with that
    one instead. Keyword arguments configure the fake, for example `oom_above=64` sets
    MINTMANCER_FAKE_OOM_ABOVE. `env` sets other environment variables, `cwd` the folder it
    starts in, and `import_paths` its `--import-path` folders.
    """
    started: list[EngineProcess] = []

    def start(
        *,
        env: dict[str, str] | None = None,
        packages: Path | None = None,
        cwd: Path | None = None,
        import_paths: Sequence[Path] = (),
        **fake_settings: object,
    ) -> EngineProcess:
        if packages is None:
            packages = packages_dir
            if not (packages / FAKE_MODEL_PACKAGE).exists():
                write_package(packages, *model_manifest(FAKE_MODEL_PACKAGE))
        full_env = {k: v for k, v in os.environ.items() if not k.startswith("MINTMANCER_FAKE_")}
        full_env["PYTHONPATH"] = os.pathsep.join(
            filter(None, [str(FAKES), full_env.get("PYTHONPATH")])
        )
        for name, value in fake_settings.items():
            full_env[f"MINTMANCER_FAKE_{name.upper()}"] = str(value)
        full_env.update(env or {})
        process = EngineProcess(local_app_data, full_env, packages, cwd, import_paths=import_paths)
        started.append(process)
        return process

    yield start
    for process in started:
        process.stop()


@pytest.fixture
def start_engine(local_app_data: Path) -> Iterator[Callable[..., EngineProcess]]:
    """Start the real Engine, without the fake upscaler, on a packages folder. `env` sets
    environment variables on top of this process's own, and `import_paths` are its
    `--import-path` folders."""
    started: list[EngineProcess] = []

    def start(
        packages: Path, env: dict[str, str] | None = None, import_paths: Sequence[Path] = ()
    ) -> EngineProcess:
        full_env = None if env is None else {**os.environ, **env}
        process = EngineProcess(local_app_data, full_env, packages, import_paths=import_paths)
        started.append(process)
        return process

    yield start
    for process in started:
        process.stop()
