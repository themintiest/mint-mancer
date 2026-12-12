"""The Engine's import path, through the real Engine process.

The App starts the Engine's Python in isolated mode (`-I`), so that the working directory,
the user's own site-packages and inherited `PYTHON*` variables stay off the import path,
and names each Runtime package's import-path folder with `--import-path`. The Engine adds
those folders after its own site-packages, reading their `.pth` files.
"""

import os
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest
from conftest import EngineProcess, assert_valid
from package_folders import snapshot

HELLO = {"jsonrpc": "2.0", "id": "hello", "method": "engine.hello"}

# A version no real PyTorch has, so the log names it only when the stub was imported.
STUB_TORCH_VERSION = "0.0.1.stub-import-path"


def hello(engine: EngineProcess) -> dict[str, Any]:
    response = engine.request(HELLO)
    assert_valid(response, "EngineHelloResponse")
    return response["result"]


def torch_of(result: dict[str, Any]) -> dict[str, Any]:
    return next(runtime for runtime in result["runtimes"] if runtime["id"] == "torch")


def write_stub_torch(folder: Path) -> Path:
    (folder / "torch").mkdir(parents=True)
    (folder / "torch" / "__init__.py").write_text(
        f'__version__ = "{STUB_TORCH_VERSION}"\n', encoding="utf-8"
    )
    return folder


def skip_if_this_python_has_torch() -> None:
    """The Engine runs with this test's Python, whose own `torch` comes before any folder
    added with `--import-path`. CI has no PyTorch, so these tests run there."""
    try:
        import torch as _  # noqa: F401  # whether the test environment has PyTorch
    except Exception:  # A broken install fails in many ways, as in the Engine's check.
        return
    pytest.skip("this Python has its own PyTorch, which comes before the stub")


def start_isolated(
    local_app_data: Path,
    packages_dir: Path,
    import_paths: list[Path],
    *,
    env: dict[str, str] | None = None,
    cwd: Path | None = None,
) -> EngineProcess:
    return EngineProcess(
        local_app_data,
        None if env is None else {**os.environ, **env},
        packages_dir,
        cwd,
        interpreter_flags=["-I"],
        import_paths=import_paths,
    )


def stop_and_read_log(engine: EngineProcess) -> str:
    exit_code, _ = engine.close()
    assert exit_code == 0
    return engine.log()


def test_a_runtime_in_an_import_path_folder_is_available(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    skip_if_this_python_has_torch()
    engine = start_isolated(local_app_data, packages_dir, [write_stub_torch(tmp_path / "rt")])
    try:
        assert torch_of(hello(engine)) == {"id": "torch", "status": "available"}
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert f"PyTorch {STUB_TORCH_VERSION} is available" in log


def test_the_pth_files_of_an_import_path_folder_are_read(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    skip_if_this_python_has_torch()
    named = write_stub_torch(tmp_path / "named")
    folder = tmp_path / "rt"
    folder.mkdir()
    (folder / "runtime.pth").write_text(f"{named}\n", encoding="utf-8")
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        assert torch_of(hello(engine)) == {"id": "torch", "status": "available"}
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert f"PyTorch {STUB_TORCH_VERSION} is available" in log


def test_an_import_path_folder_comes_after_the_engines_own_dependencies(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    folder = tmp_path / "rt"
    (folder / "numpy").mkdir(parents=True)
    (folder / "numpy" / "__init__.py").write_text(
        "raise ImportError(\"a Runtime package's numpy replaced the Engine's\")\n",
        encoding="utf-8",
    )
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        hello(engine)
    finally:
        engine.stop()


def test_a_missing_import_path_folder_doesnt_stop_the_engine(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    engine = start_isolated(local_app_data, packages_dir, [tmp_path / "not-there"])
    try:
        hello(engine)
    finally:
        engine.stop()


def test_isolated_mode_keeps_the_working_directory_and_python_variables_away(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    working_directory = write_stub_torch(tmp_path / "cwd")
    engine = start_isolated(
        local_app_data,
        packages_dir,
        [],
        # Without -I, a PYTHONHOME that doesn't exist stops Python before it starts.
        env={"PYTHONHOME": str(tmp_path / "no-python-home")},
        cwd=working_directory,
    )
    try:
        hello(engine)
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert STUB_TORCH_VERSION not in log


def test_the_engine_writes_nothing_into_an_import_path_folder(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    """Runtime packages live in the packages folder, which the Engine only reads: importing
    a module from one must not leave a ``__pycache__`` behind, even with -I, which ignores
    PYTHONDONTWRITEBYTECODE."""
    folder = tmp_path / "rt"
    folder.mkdir()
    (folder / "runtime_probe.py").write_text("PROBE = 1\n", encoding="utf-8")
    # The .pth file imports the module while the Engine adds the folder.
    (folder / "probe.pth").write_text("import runtime_probe\n", encoding="utf-8")
    before = snapshot(folder)
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        hello(engine)
        stop_and_read_log(engine)
    finally:
        engine.stop()

    assert snapshot(folder) == before
    assert sorted(path.name for path in folder.iterdir()) == ["probe.pth", "runtime_probe.py"]


def test_the_engine_writes_no_bytecode_for_what_it_imports(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    """With an empty bytecode cache, nothing the Engine imports is compiled to a file. What
    Python imports before the Engine's first line (its start-up, ``-m``, the package's
    ``__init__`` and ``__main__``) is outside the Engine's reach, and is the same for a
    ``--version`` run, which ends before the Engine imports anything else."""

    def bytecode_written(cache: Path) -> set[str]:
        return {str(path.relative_to(cache)) for path in cache.rglob("*.pyc")}

    baseline_cache = tmp_path / "baseline"
    subprocess.run(
        [sys.executable, "-I", "-X", f"pycache_prefix={baseline_cache}"]
        + ["-m", "mintmancer_engine", "--version"],
        check=True,
        capture_output=True,
        timeout=60,
    )
    cache = tmp_path / "pycache"
    engine = EngineProcess(
        local_app_data,
        None,
        packages_dir,
        interpreter_flags=["-I", "-X", f"pycache_prefix={cache}"],
    )
    try:
        hello(engine)
        stop_and_read_log(engine)
    finally:
        engine.stop()

    assert bytecode_written(cache) == bytecode_written(baseline_cache)
