"""The Engine's import path, through the real Engine process.

The App starts the Engine's Python in isolated mode (`-I`), so that the working directory,
the user's own site-packages and inherited `PYTHON*` variables stay off the import path,
and names each Runtime package's import-path folder with `--import-path`. The Engine adds
those folders after its own site-packages, but only those that a sound Runtime package
lists, and it reads no `.pth` file in them.
"""

import _winapi
import os
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest
from conftest import EngineProcess, assert_valid
from package_folders import runtime_manifest, snapshot, write_package

HELLO = {"jsonrpc": "2.0", "id": "hello", "method": "engine.hello"}

# A version no real PyTorch has, so the log names it only when the stub was imported.
STUB_TORCH_VERSION = "0.0.1.stub-import-path"
STUB_TORCH = {"torch/__init__.py": f'__version__ = "{STUB_TORCH_VERSION}"\n'.encode()}
TORCH_UNAVAILABLE = {
    "id": "torch",
    "status": "unavailable",
    "reason": {"code": "import_failed", "params": {}},
}


def hello(engine: EngineProcess) -> dict[str, Any]:
    response = engine.request(HELLO)
    assert_valid(response, "EngineHelloResponse")
    return response["result"]


def torch_of(result: dict[str, Any]) -> dict[str, Any]:
    return next(runtime for runtime in result["runtimes"] if runtime["id"] == "torch")


def package_of(result: dict[str, Any], package_id: str) -> dict[str, Any]:
    return next(package for package in result["packages"] if package["id"] == package_id)


def write_files(folder: Path, files: dict[str, bytes]) -> Path:
    for path, data in files.items():
        (folder / path).parent.mkdir(parents=True, exist_ok=True)
        (folder / path).write_bytes(data)
    return folder


def install_runtime(packages_dir: Path, files: dict[str, bytes], **manifest_fields: Any) -> Path:
    """Install a `torch` Runtime package whose `site-packages` folder holds `files`, and
    return that folder: what the App passes as `--import-path`."""
    manifest = runtime_manifest("torch-runtime", runtime_id="torch", files=files, **manifest_fields)
    return write_package(packages_dir, *manifest) / "site-packages"


def pth_import_line(ran: Path) -> dict[str, bytes]:
    """A `.pth` file and the module its `import` line imports, which creates `ran`."""
    return {
        "probe.pth": b"import runtime_probe\n",
        "runtime_probe.py": f"from pathlib import Path\nPath({str(ran)!r}).touch()\n".encode(),
    }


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


def test_a_runtime_in_a_sound_runtime_package_is_available(
    local_app_data: Path, packages_dir: Path
):
    skip_if_this_python_has_torch()
    folder = install_runtime(packages_dir, STUB_TORCH)
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        assert torch_of(hello(engine)) == {"id": "torch", "status": "available"}
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert f"PyTorch {STUB_TORCH_VERSION} is available" in log


def test_the_pth_files_of_an_import_path_folder_are_not_read(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    skip_if_this_python_has_torch()
    named = write_files(tmp_path / "named", STUB_TORCH)
    folder = install_runtime(packages_dir, {"runtime.pth": f"{named}\n".encode()})
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        assert torch_of(hello(engine)) == TORCH_UNAVAILABLE
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert STUB_TORCH_VERSION not in log


def test_an_import_path_folder_comes_after_the_engines_own_dependencies(
    local_app_data: Path, packages_dir: Path
):
    stub_numpy = b"raise ImportError(\"a Runtime package's numpy replaced the Engine's\")\n"
    folder = install_runtime(packages_dir, {"numpy/__init__.py": stub_numpy})
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        hello(engine)
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert "site-packages added" in log


def test_a_missing_import_path_folder_doesnt_stop_the_engine(
    local_app_data: Path, packages_dir: Path
):
    engine = start_isolated(local_app_data, packages_dir, [packages_dir / "not-there"])
    try:
        hello(engine)
    finally:
        engine.stop()


def test_isolated_mode_keeps_the_working_directory_and_python_variables_away(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    working_directory = write_files(tmp_path / "cwd", STUB_TORCH)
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
    PYTHONDONTWRITEBYTECODE. The module is the stub `torch`, which the Engine imports to
    check the Runtime. The `import` line of a `.pth` file there doesn't run."""
    skip_if_this_python_has_torch()
    ran = tmp_path / "pth-ran"
    folder = install_runtime(packages_dir, STUB_TORCH | pth_import_line(ran))
    before = snapshot(folder)
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        assert torch_of(hello(engine)) == {"id": "torch", "status": "available"}
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert f"PyTorch {STUB_TORCH_VERSION} is available" in log
    assert snapshot(folder) == before
    assert sorted(path.name for path in folder.iterdir()) == [
        "probe.pth",
        "runtime_probe.py",
        "torch",
    ]
    assert sorted(path.name for path in (folder / "torch").iterdir()) == ["__init__.py"]
    assert not ran.exists()


def test_an_import_path_that_leads_out_of_its_package_adds_nothing(
    local_app_data: Path, packages_dir: Path, tmp_path: Path
):
    skip_if_this_python_has_torch()
    ran = tmp_path / "pth-ran"
    folder = install_runtime(packages_dir, STUB_TORCH | pth_import_line(ran))
    outside = tmp_path / "Documents"
    folder.rename(outside)
    _winapi.CreateJunction(str(outside), str(folder))
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        result = hello(engine)
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert torch_of(result) == TORCH_UNAVAILABLE
    assert package_of(result, "torch-runtime")["reason"] == {
        "code": "invalid_manifest",
        "params": {},
    }
    assert STUB_TORCH_VERSION not in log
    assert not ran.exists()
    assert "refused: its Package torch-runtime 1.0.0 is invalid_manifest" in log


@pytest.mark.parametrize("where", ["outside the packages folder", "in a broken Package"])
def test_a_folder_of_no_sound_runtime_package_adds_nothing(
    local_app_data: Path, packages_dir: Path, tmp_path: Path, where: str
):
    skip_if_this_python_has_torch()
    ran = tmp_path / "pth-ran"
    files = STUB_TORCH | pth_import_line(ran)
    if where == "outside the packages folder":
        folder = write_files(tmp_path / "site-packages", files)
        why = "it isn't in an installed Package"
    else:
        folder = install_runtime(packages_dir, files, compatible_engine={"min": "999"})
        why = "its Package torch-runtime 1.0.0 is incompatible_version"
    engine = start_isolated(local_app_data, packages_dir, [folder])
    try:
        assert torch_of(hello(engine)) == TORCH_UNAVAILABLE
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert STUB_TORCH_VERSION not in log
    assert not ran.exists()
    assert f"refused: {why}" in log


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


def test_an_older_sound_version_isnt_used_in_place_of_a_refused_one(
    local_app_data: Path, packages_dir: Path
):
    """The App picks the version; the Engine only filters. When the version the App passes
    has a problem, its Runtime is unavailable, even with an older sound version installed."""
    skip_if_this_python_has_torch()
    install_runtime(packages_dir, STUB_TORCH, version="1.0.0")
    newest = install_runtime(
        packages_dir, STUB_TORCH, version="2.0.0", compatible_engine={"min": "999"}
    )
    engine = start_isolated(local_app_data, packages_dir, [newest])
    try:
        assert torch_of(hello(engine)) == TORCH_UNAVAILABLE
        log = stop_and_read_log(engine)
    finally:
        engine.stop()

    assert STUB_TORCH_VERSION not in log
    assert "refused: its Package torch-runtime 2.0.0 is incompatible_version" in log
