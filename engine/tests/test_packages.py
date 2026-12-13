"""Package discovery and availability, through the real Engine process.

Each test installs Packages into a temporary packages folder, starts the Engine with
`--packages-dir`, and checks what `engine.hello` reports and how `job.run` answers.
"""

import _winapi
import json
import os
import shutil
import subprocess
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

import pytest
from conftest import EngineProcess, assert_valid
from package_folders import (
    FAKE_MODEL_PACKAGE,
    FAKE_RUNTIME,
    FAKE_SPARE_RUNTIME,
    LICENSE_TEXT,
    fake_model,
    manifest_errors,
    model_manifest,
    runtime_manifest,
    sha256,
    snapshot,
    write_package,
)
from PIL import Image

from mintmancer_engine import __version__

type StartEngine = Callable[..., EngineProcess]

HELLO = {"jsonrpc": "2.0", "id": "hello", "method": "engine.hello"}


def hello(engine: EngineProcess) -> dict[str, Any]:
    response = engine.request(HELLO)
    assert_valid(response, "EngineHelloResponse")
    return response["result"]


def by_id(entries: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    return {entry["id"]: entry for entry in entries}


def job_run(tmp_path: Path, model: str = "fake_x2") -> dict[str, Any]:
    Image.new("RGB", (8, 8), (10, 20, 30)).save(tmp_path / "input.png")
    request = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "job.run",
        "params": {
            "job_id": "job-1",
            "task": "image_upscaling",
            "input_path": str(tmp_path / "input.png"),
            "output_path": str(tmp_path / "output.png"),
            "model": model,
            "device": "cpu",
            "params": {"target_scale": 2},
        },
    }
    assert_valid(request, "JobRunRequest")
    return request


def response_to(engine: EngineProcess, request: dict[str, Any]) -> Any:
    """Send a request and return its response, skipping any progress notifications."""
    engine.send(request)
    while "id" not in (message := engine.receive()):
        assert_valid(message, "JobProgressNotification")
    return message


def assert_model_unavailable(engine: EngineProcess, tmp_path: Path, model: str) -> None:
    response = response_to(engine, job_run(tmp_path, model))
    assert_valid(response, "ErrorResponse")
    assert response["error"]["code"] == -32000
    assert response["error"]["data"] == {"code": "model_unavailable", "params": {}}
    assert not (tmp_path / "output.png").exists()


# --- No Packages -------------------------------------------------------------------------


@pytest.mark.parametrize("folder", ["empty", "missing"])
def test_with_no_packages_the_engine_starts_with_no_usable_model(
    local_app_data: Path, tmp_path: Path, packages_dir: Path, folder: str
):
    packages = packages_dir if folder == "empty" else packages_dir / "not-there"
    engine = EngineProcess(local_app_data, packages_dir=packages)
    try:
        result = hello(engine)

        assert result["packages"] == []
        assert result["models"] == []
        # The core Engine knows its Runtimes whether or not any is installed.
        assert "torch" in by_id(result["runtimes"])
        assert_model_unavailable(engine, tmp_path, "RealESRGAN_x4plus")
        assert_valid(engine.request(HELLO), "EngineHelloResponse")
    finally:
        engine.stop()
    assert not (packages_dir / "not-there").exists()


def test_without_a_packages_folder_nothing_is_installed(engine: EngineProcess):
    result = hello(engine)

    assert result["packages"] == []
    assert result["models"] == []


def test_torch_is_available_exactly_when_it_imports(engine: EngineProcess):
    torch = by_id(hello(engine)["runtimes"])["torch"]

    try:
        import torch as _  # noqa: F401  # whether the test environment has PyTorch
    except ImportError:
        assert torch == {
            "id": "torch",
            "status": "unavailable",
            "reason": {"code": "import_failed", "params": {}},
        }
    else:
        assert torch == {"id": "torch", "status": "available"}


# --- A sound Model package ---------------------------------------------------------------


def test_a_sound_model_package_makes_its_models_usable(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    result = hello(start_engine_with_fake())

    assert by_id(result["runtimes"])[FAKE_RUNTIME] == {"id": FAKE_RUNTIME, "status": "available"}
    assert by_id(result["packages"])[FAKE_MODEL_PACKAGE]["status"] == "ok"
    model = by_id(result["models"])["fake_x4"]
    assert model["status"] == "usable"
    assert model["native_scale"] == 4
    assert model["content_type"] == "photo"
    assert model["package"] == FAKE_MODEL_PACKAGE


def test_a_package_s_license_is_reported_with_its_file_paths(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    runtime_folder = write_package(packages_dir, *runtime_manifest())

    result = hello(start_engine_with_fake())

    model_folder = packages_dir / FAKE_MODEL_PACKAGE / "1.0.0"
    expected_license = {"id": "MIT", "files": [str(model_folder / "LICENSE.txt")]}
    packages = by_id(result["packages"])
    assert packages[FAKE_MODEL_PACKAGE] == {
        "id": FAKE_MODEL_PACKAGE,
        "version": "1.0.0",
        "kind": "model",
        "license": expected_license,
        "status": "ok",
    }
    assert by_id(result["models"])["fake_x2"]["license"] == expected_license
    assert packages["fake-runtime"] == {
        "id": "fake-runtime",
        "version": "1.0.0",
        "kind": "runtime",
        "license": {"id": "BSD-3-Clause", "files": [str(runtime_folder / "LICENSE.txt")]},
        "status": "ok",
    }


def test_license_paths_are_absolute_with_a_relative_packages_folder(
    local_app_data: Path, packages_dir: Path
):
    folder = write_package(packages_dir, *model_manifest())
    engine = EngineProcess(
        local_app_data, packages_dir=Path(packages_dir.name), cwd=packages_dir.parent
    )
    try:
        package = by_id(hello(engine)["packages"])[FAKE_MODEL_PACKAGE]
    finally:
        engine.stop()

    assert package["license"]["files"] == [str(folder / "LICENSE.txt")]


# --- What makes a Model unusable ---------------------------------------------------------


def test_a_model_whose_runtime_is_unavailable_is_unusable(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(runtime_broken=1)

    result = hello(engine)

    assert by_id(result["runtimes"])[FAKE_RUNTIME] == {
        "id": FAKE_RUNTIME,
        "status": "unavailable",
        "reason": {"code": "import_failed", "params": {}},
    }
    assert by_id(result["packages"])[FAKE_MODEL_PACKAGE]["status"] == "ok"
    model = by_id(result["models"])["fake_x2"]
    assert model["status"] == "unusable"
    assert model["runtimes"] == [FAKE_RUNTIME]
    assert model["reason"] == {"code": "runtime_unavailable", "params": {}}
    assert_model_unavailable(engine, tmp_path, "fake_x2")
    assert_valid(engine.request(HELLO), "EngineHelloResponse")


def _two_runtime_model(model_id: str = "fake_both") -> list[dict[str, Any]]:
    """A Model with weights for both of the fake's Runtimes, and for one this Engine lacks."""
    weights = {
        "elsewhere": [f"elsewhere/{model_id}.bin"],
        FAKE_RUNTIME: [f"fake/{model_id}.bin"],
        FAKE_SPARE_RUNTIME: [f"fake_spare/{model_id}.param", f"fake_spare/{model_id}.bin"],
    }
    return [fake_model(model_id, 2, weights=weights)]


@pytest.mark.parametrize("broken", [None, FAKE_RUNTIME, FAKE_SPARE_RUNTIME])
def test_a_model_with_weights_for_several_runtimes_is_usable_when_one_of_them_is_available(
    start_engine_with_fake: StartEngine, tmp_path: Path, packages_dir: Path, broken: str | None
):
    write_package(packages_dir, *model_manifest("both", models=_two_runtime_model()))
    env = {} if broken is None else {f"MINTMANCER_{broken.upper()}_RUNTIME_BROKEN": "1"}
    engine = start_engine_with_fake(env=env)

    model = by_id(hello(engine)["models"])["fake_both"]

    assert model["runtimes"] == ["elsewhere", FAKE_RUNTIME, FAKE_SPARE_RUNTIME]
    assert model["status"] == "usable"
    assert_valid(response_to(engine, job_run(tmp_path, "fake_both")), "JobRunResponse")


def test_a_model_whose_runtimes_are_all_unavailable_is_unusable(
    start_engine_with_fake: StartEngine, tmp_path: Path, packages_dir: Path
):
    write_package(packages_dir, *model_manifest("both", models=_two_runtime_model()))
    engine = start_engine_with_fake(runtime_broken=1, spare_runtime_broken=1)

    model = by_id(hello(engine)["models"])["fake_both"]

    assert model["status"] == "unusable"
    assert model["reason"] == {"code": "runtime_unavailable", "params": {}}
    assert_model_unavailable(engine, tmp_path, "fake_both")


def test_a_model_with_no_implementation_in_this_engine_is_unsupported(
    start_engine_with_fake: StartEngine, tmp_path: Path, packages_dir: Path
):
    weights = {"torch": ["SwinIR_x4.pth"], FAKE_RUNTIME: ["SwinIR_x4.bin"]}
    models = [fake_model("SwinIR_x4", 4, architecture="swinir", weights=weights)]
    write_package(packages_dir, *model_manifest("swinir", models=models))
    engine = start_engine_with_fake()

    model = by_id(hello(engine)["models"])["SwinIR_x4"]

    assert model["runtimes"] == ["torch", FAKE_RUNTIME]
    assert model["status"] == "unusable"
    assert model["reason"] == {"code": "unsupported", "params": {}}
    assert_model_unavailable(engine, tmp_path, "SwinIR_x4")


@pytest.mark.parametrize("architecture", ["realesrgan", "span"])
def test_a_supported_model_without_pytorch_waits_for_its_runtime(
    local_app_data: Path, tmp_path: Path, packages_dir: Path, architecture: str
):
    """As in CI, where PyTorch isn't installed: the Engine has the Model's implementation,
    so the Model lacks only its Runtime."""
    no_torch = tmp_path / "no-torch"
    (no_torch / "torch").mkdir(parents=True)
    # Found before an installed PyTorch, so `torch` doesn't import on any machine.
    (no_torch / "torch" / "__init__.py").write_text(
        'raise ImportError("PyTorch is hidden from this Engine")\n', encoding="utf-8"
    )
    models = [fake_model("a_x4", 4, architecture=architecture, runtime="torch")]
    write_package(packages_dir, *model_manifest(f"{architecture}-x4", models=models))
    engine = EngineProcess(
        local_app_data, {**os.environ, "PYTHONPATH": str(no_torch)}, packages_dir
    )
    try:
        model = by_id(hello(engine)["models"])["a_x4"]

        assert model["status"] == "unusable"
        assert model["reason"] == {"code": "runtime_unavailable", "params": {}}
        assert_model_unavailable(engine, tmp_path, "a_x4")
    finally:
        engine.stop()


def test_a_missing_weights_file_is_reported_and_its_models_are_unusable(
    start_engine_with_fake: StartEngine, tmp_path: Path, packages_dir: Path
):
    models = [fake_model("fake_x3", 3), fake_model("fake_x5", 5)]
    folder = write_package(packages_dir, *model_manifest("broken-models", models=models))
    (folder / "weights" / "fake_x5.bin").unlink()
    engine = start_engine_with_fake()

    result = hello(engine)

    missing = {"code": "missing_files", "params": {}}
    assert by_id(result["packages"])["broken-models"]["reason"] == missing
    broken = [m for m in result["models"] if m["package"] == "broken-models"]
    assert [(m["id"], m["reason"]) for m in broken] == [("fake_x3", missing), ("fake_x5", missing)]
    assert_model_unavailable(engine, tmp_path, "fake_x3")
    # Models of sound Packages still run.
    assert_valid(response_to(engine, job_run(tmp_path, "fake_x4")), "JobRunResponse")


def test_a_runtime_package_with_a_missing_import_path_is_reported(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    manifest, files = runtime_manifest()
    manifest["runtime"]["import_paths"] = ["site-packages", "more-site-packages"]
    write_package(packages_dir, manifest, files)

    package = by_id(hello(start_engine_with_fake())["packages"])["fake-runtime"]

    assert package["status"] == "broken"
    assert package["reason"] == {"code": "missing_files", "params": {}}


@pytest.mark.parametrize(
    "compatible_engine", [{"min": "999.0"}, {"min": "0.0.1", "below": "0.0.2"}]
)
def test_a_package_for_another_engine_version_is_incompatible(
    start_engine_with_fake: StartEngine,
    tmp_path: Path,
    packages_dir: Path,
    compatible_engine: dict[str, str],
):
    models = [fake_model("fake_x3", 3)]
    manifest = model_manifest("future-models", models=models, compatible_engine=compatible_engine)
    write_package(packages_dir, *manifest)
    engine = start_engine_with_fake()

    result = hello(engine)

    incompatible = {"code": "incompatible_version", "params": {}}
    assert by_id(result["packages"])["future-models"]["reason"] == incompatible
    assert by_id(result["models"])["fake_x3"]["reason"] == incompatible
    assert_model_unavailable(engine, tmp_path, "fake_x3")


# --- Invalid manifests -------------------------------------------------------------------


def _without(manifest: dict[str, Any], key: str) -> dict[str, Any]:
    return {k: v for k, v in manifest.items() if k != key}


def _with_model(manifest: dict[str, Any], **changes: Any) -> dict[str, Any]:
    return {**manifest, "models": [{**manifest["models"][0], **changes}]}


def _with_weights(manifest: dict[str, Any], *paths: Any) -> dict[str, Any]:
    return _with_model(manifest, weights={FAKE_RUNTIME: list(paths)})


def _format_1(manifest: dict[str, Any]) -> dict[str, Any]:
    """`manifest` as format 1 wrote it: one Runtime and one weights file for each Model."""
    model = {**manifest["models"][0], "runtime": FAKE_RUNTIME, "weights": "weights/fake_x2.bin"}
    return {**manifest, "format": 1, "models": [model]}


def _invalid_manifests() -> dict[str, dict[str, Any]]:
    manifest, _ = model_manifest("bad-models")
    runtime, _ = runtime_manifest("bad-models")
    return {
        "no id": _without(manifest, "id"),
        "no files": _without(manifest, "files"),
        "no license": _without(manifest, "license"),
        "unknown kind": {**manifest, "kind": "plugin"},
        "unknown format": {**manifest, "format": 3},
        "format 1": _format_1(manifest),
        "format 1 Runtime package": {**runtime, "format": 1},
        "format 2 with a format-1 Model": {**_format_1(manifest), "format": 2},
        "unknown key": {**manifest, "code": "print('hi')"},
        "Model package with a runtime": {**manifest, "runtime": runtime["runtime"]},
        "Runtime package with no runtime": _without(runtime, "runtime"),
        "Runtime with no import path or executable": {**runtime, "runtime": {"id": "fake"}},
        "bad checksum": {**manifest, "files": [{"path": "LICENSE.txt", "sha256": "abc"}]},
        "path outside the Package": _with_weights(manifest, "../outside.bin"),
        "absolute path": _with_weights(manifest, "/weights/fake_x2.bin"),
        "drive path": _with_weights(manifest, "C:/weights/fake_x2.bin"),
        "backslash path": _with_weights(manifest, "weights\\fake_x2.bin"),
        "weights as one path": _with_model(manifest, weights="weights/fake_x2.bin"),
        "weights for no Runtime": _with_model(manifest, weights={}),
        "a Runtime with no weights files": _with_weights(manifest),
        "a weights file listed twice": _with_weights(
            manifest, "weights/fake_x2.bin", "weights/fake_x2.bin"
        ),
        "a Runtime id that isn't a name": _with_model(
            manifest, weights={"Fake!": ["weights/fake_x2.bin"]}
        ),
        "a Model with a runtime": _with_model(manifest, runtime=FAKE_RUNTIME),
        "native scale 0": _with_model(manifest, native_scale=0),
        "native scale as text": _with_model(manifest, native_scale="4"),
        "version not numeric": {**manifest, "compatible_engine": {"min": "one"}},
    }


@pytest.mark.parametrize("case", sorted(_invalid_manifests()))
def test_a_manifest_the_schema_rejects_is_reported_invalid(
    start_engine_with_fake: StartEngine, packages_dir: Path, case: str
):
    manifest = _invalid_manifests()[case]
    assert manifest_errors(manifest), "the schema must reject this manifest too"
    write_package(packages_dir, manifest, {}, package_id="bad-models", version="1.0.0", valid=False)
    engine = start_engine_with_fake()

    result = hello(engine)

    assert by_id(result["packages"])["bad-models"] == {
        "id": "bad-models",
        "version": "1.0.0",
        "status": "broken",
        "reason": {"code": "invalid_manifest", "params": {}},
    }
    # Sound Packages beside it still work.
    assert by_id(result["models"])["fake_x2"]["status"] == "usable"


def _write_unreadable(folder: Path, case: str) -> None:
    manifest, files = model_manifest("bad-models")
    match case:
        case "no package.json":
            folder.mkdir(parents=True)
        case "not JSON":
            folder.mkdir(parents=True)
            (folder / "package.json").write_text("{not json", encoding="utf-8")
        case "not UTF-8":
            folder.mkdir(parents=True)
            (folder / "package.json").write_bytes(b"\xff\xfe\x00{")
        case "a path not listed in files":
            write_package(folder.parents[1], _with_weights(manifest, "other.bin"), files)
        case "a folder that doesn't match its id":
            write_package(folder.parents[1], manifest, files, package_id="other-models")
        case _:
            raise AssertionError(case)


@pytest.mark.parametrize(
    "case",
    [
        "no package.json",
        "not JSON",
        "not UTF-8",
        "a path not listed in files",
        "a folder that doesn't match its id",
    ],
)
def test_a_manifest_that_can_t_be_used_is_reported_invalid(
    start_engine_with_fake: StartEngine, packages_dir: Path, case: str
):
    _write_unreadable(packages_dir / "bad-models" / "1.0.0", case)
    package_id = "other-models" if "match" in case else "bad-models"

    result = hello(start_engine_with_fake())

    package = by_id(result["packages"])[package_id]
    assert package["reason"] == {"code": "invalid_manifest", "params": {}}
    assert by_id(result["models"])["fake_x2"]["status"] == "usable"


# --- Read-only ---------------------------------------------------------------------------


def test_the_engine_never_writes_to_the_packages_folder(
    start_engine_with_fake: StartEngine, tmp_path: Path, packages_dir: Path
):
    write_package(packages_dir, *model_manifest(FAKE_MODEL_PACKAGE))
    write_package(packages_dir, *runtime_manifest())
    (packages_dir / "stray.txt").write_text("not a Package", encoding="utf-8")
    before = snapshot(packages_dir)
    engine = start_engine_with_fake()

    hello(engine)
    assert_valid(response_to(engine, job_run(tmp_path)), "JobRunResponse")
    exit_code, _ = engine.close()

    assert exit_code == 0
    assert snapshot(packages_dir) == before


def test_every_manifest_the_tests_install_matches_the_schema():
    for manifest, _ in (model_manifest(), runtime_manifest()):
        assert manifest_errors(manifest) == []
        json.dumps(manifest)


# --- Manifests that must not crash discovery ---------------------------------------------


def test_a_huge_version_number_is_compared_not_a_crash(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    huge = "9" * 5000
    write_package(packages_dir, *model_manifest("huge-models", compatible_engine={"min": huge}))

    result = hello(start_engine_with_fake())

    package = by_id(result["packages"])["huge-models"]
    assert package["reason"] == {"code": "incompatible_version", "params": {}}


@pytest.mark.parametrize("case", ["huge integer", "deep nesting"])
def test_json_python_can_t_decode_is_an_invalid_manifest(
    start_engine_with_fake: StartEngine, packages_dir: Path, case: str
):
    folder = packages_dir / "bad-models" / "1.0.0"
    folder.mkdir(parents=True)
    text = '{"format": ' + "1" * 5000 + "}" if case == "huge integer" else "[" * 100_000
    (folder / "package.json").write_text(text, encoding="utf-8")
    engine = start_engine_with_fake()

    result = hello(engine)

    package = by_id(result["packages"])["bad-models"]
    assert package["reason"] == {"code": "invalid_manifest", "params": {}}
    assert by_id(result["models"])["fake_x2"]["status"] == "usable"


# --- Several versions, and the same Model in several Packages -----------------------------


def _scaled_package(packages_dir: Path, package_id: str, version: str, scale: int) -> Path:
    """A Model package with one Model, `fake_up`, whose Native scale tells it apart."""
    models = [fake_model("fake_up", scale)]
    return write_package(packages_dir, *model_manifest(package_id, version, models=models))


def test_the_newest_version_of_a_package_provides_its_models(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    _scaled_package(packages_dir, "up-models", "1.9.0", 2)
    _scaled_package(packages_dir, "up-models", "1.10.0", 4)

    result = hello(start_engine_with_fake())

    versions = {p["version"] for p in result["packages"] if p["id"] == "up-models"}
    assert versions == {"1.9.0", "1.10.0"}
    models = [m for m in result["models"] if m["id"] == "fake_up"]
    assert [(m["native_scale"], m["status"]) for m in models] == [(4, "usable")]


def test_a_broken_newest_version_falls_back_to_a_sound_older_one(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    _scaled_package(packages_dir, "up-models", "1.9.0", 2)
    newest = _scaled_package(packages_dir, "up-models", "1.10.0", 4)
    (newest / "weights" / "fake_up.bin").unlink()

    result = hello(start_engine_with_fake())

    models = [m for m in result["models"] if m["id"] == "fake_up"]
    assert [(m["native_scale"], m["status"]) for m in models] == [(2, "usable")]


def test_a_model_in_several_packages_is_listed_once_preferring_a_usable_one(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    broken = _scaled_package(packages_dir, "a-models", "1.0.0", 4)
    (broken / "weights" / "fake_up.bin").unlink()
    _scaled_package(packages_dir, "b-models", "1.0.0", 2)

    result = hello(start_engine_with_fake())

    models = [m for m in result["models"] if m["id"] == "fake_up"]
    assert [(m["package"], m["status"]) for m in models] == [("b-models", "usable")]


def test_with_no_sound_version_the_newest_readable_one_explains_its_models(
    start_engine_with_fake: StartEngine, packages_dir: Path
):
    models = [fake_model("fake_up", 4)]
    write_package(
        packages_dir,
        *model_manifest("up-models", "1.0.0", models=models, compatible_engine={"min": "999"}),
    )
    unreadable = packages_dir / "up-models" / "2.0.0"
    unreadable.mkdir()
    (unreadable / "package.json").write_text("{not json", encoding="utf-8")

    result = hello(start_engine_with_fake())

    models_reported = [m for m in result["models"] if m["id"] == "fake_up"]
    assert [m["reason"]["code"] for m in models_reported] == ["incompatible_version"]


# --- Versions with trailing zeros ---------------------------------------------------------


@pytest.mark.parametrize(
    ("compatible_engine", "status"),
    [
        ({"min": __version__ + ".0"}, "ok"),
        ({"min": "0.0.1", "below": __version__ + ".0"}, "broken"),
    ],
)
def test_trailing_zero_parts_don_t_change_a_version(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    compatible_engine: dict[str, str],
    status: str,
):
    models = [fake_model("fake_up", 4)]
    manifest = model_manifest("up-models", models=models, compatible_engine=compatible_engine)
    write_package(packages_dir, *manifest)

    package = by_id(hello(start_engine_with_fake())["packages"])["up-models"]

    assert package["status"] == status


# --- File system surprises ---------------------------------------------------------------

ICACLS = str(Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "icacls.exe")
EVERYONE = "*S-1-1-0"


@pytest.fixture
def deny_access() -> Iterator[Callable[[Path, str], None]]:
    """Deny everyone some access to a path, as a damaged install might; undone afterwards."""
    denied: list[Path] = []

    def deny(path: Path, rights: str) -> None:
        subprocess.run(
            [ICACLS, str(path), "/deny", f"{EVERYONE}:({rights})"], check=True, capture_output=True
        )
        denied.append(path)

    yield deny
    for path in reversed(denied):
        subprocess.run([ICACLS, str(path), "/reset", "/T"], check=False, capture_output=True)


def test_a_file_that_can_t_be_checked_is_reported_missing(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    deny_access: Callable[[Path, str], None],
):
    models = [fake_model("fake_up", 4)]
    folder = write_package(packages_dir, *model_manifest("up-models", models=models))
    # Neither the file's attributes nor its folder's listing can be read.
    deny_access(folder / "weights", "RD,RA")
    deny_access(folder / "weights" / "fake_up.bin", "RA")
    engine = start_engine_with_fake()

    result = hello(engine)

    package = by_id(result["packages"])["up-models"]
    assert package["reason"] == {"code": "missing_files", "params": {}}
    assert by_id(result["models"])["fake_x2"]["status"] == "usable"


@pytest.mark.parametrize("compatible", [True, False])
def test_a_link_out_of_the_package_folder_is_an_invalid_manifest(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path, compatible: bool
):
    models = [fake_model("fake_up", 4)]
    engine_versions = None if compatible else {"min": "999"}
    manifest = model_manifest("up-models", models=models, compatible_engine=engine_versions)
    folder = write_package(packages_dir, *manifest)
    outside = tmp_path / "Documents"
    shutil.move(folder / "weights", outside)
    _winapi.CreateJunction(str(outside), str(folder / "weights"))

    result = hello(start_engine_with_fake())

    # Nothing from its manifest is reported: no license paths, no Models.
    assert by_id(result["packages"])["up-models"] == {
        "id": "up-models",
        "version": "1.0.0",
        "status": "broken",
        "reason": {"code": "invalid_manifest", "params": {}},
    }
    assert "fake_up" not in by_id(result["models"])


# --- stdout carries JSON-RPC only ---------------------------------------------------------


def test_what_a_runtime_writes_to_stdout_is_logged_not_sent_to_the_app(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(runtime_stdout="CUDA banner")

    assert_valid(engine.request(HELLO), "EngineHelloResponse")
    assert_valid(response_to(engine, job_run(tmp_path)), "JobRunResponse")
    exit_code, rest = engine.close()

    assert exit_code == 0
    assert rest == b""
    log = engine.log()
    assert "print: CUDA banner" in log
    assert "fd 1: CUDA banner" in log


def test_a_runtime_check_that_raises_makes_its_runtime_unavailable(
    start_engine_with_fake: StartEngine,
):
    engine = start_engine_with_fake(runtime_raises=1)

    result = hello(engine)

    assert by_id(result["runtimes"])[FAKE_RUNTIME]["reason"] == {
        "code": "import_failed",
        "params": {},
    }
    assert by_id(result["models"])["fake_x2"]["status"] == "unusable"


def test_a_version_folder_that_leads_out_of_the_packages_folder_is_invalid(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    models = [fake_model("fake_up", 4)]
    elsewhere = write_package(tmp_path / "elsewhere", *model_manifest("up-models", models=models))
    (packages_dir / "up-models").mkdir()
    _winapi.CreateJunction(str(elsewhere), str(packages_dir / "up-models" / "1.0.0"))

    result = hello(start_engine_with_fake())

    assert by_id(result["packages"])["up-models"] == {
        "id": "up-models",
        "version": "1.0.0",
        "status": "broken",
        "reason": {"code": "invalid_manifest", "params": {}},
    }
    assert "fake_up" not in by_id(result["models"])


# --- Text that can't be sent as UTF-8 -----------------------------------------------------

LONE_SURROGATE = "\ud800"


def _with_lone_surrogate(case: str) -> dict[str, Any]:
    manifest, files = model_manifest("bad-models")
    if case == "license id":
        manifest["license"]["id"] = f"MIT{LONE_SURROGATE}"
    else:
        name = f"LICENSE{LONE_SURROGATE}.txt"
        manifest["files"].append({"path": name, "sha256": sha256(LICENSE_TEXT)})
        manifest["license"]["files"] = [name]
    return manifest


@pytest.mark.parametrize("case", ["license id", "license file"])
def test_a_manifest_with_text_that_isn_t_unicode_is_invalid(
    start_engine_with_fake: StartEngine, packages_dir: Path, case: str
):
    write_package(packages_dir, _with_lone_surrogate(case), {}, valid=False)
    engine = start_engine_with_fake()

    result = hello(engine)

    assert by_id(result["packages"])["bad-models"] == {
        "id": "bad-models",
        "version": "1.0.0",
        "status": "broken",
        "reason": {"code": "invalid_manifest", "params": {}},
    }
    assert_valid(engine.request(HELLO), "EngineHelloResponse")


@pytest.mark.parametrize(
    "folder", [f"bad{LONE_SURROGATE}-models/1.0.0", f"bad-models/1.0{LONE_SURROGATE}"]
)
def test_a_folder_whose_name_isn_t_unicode_is_skipped(
    start_engine_with_fake: StartEngine, packages_dir: Path, folder: str
):
    (packages_dir / folder).mkdir(parents=True)
    engine = start_engine_with_fake()

    result = hello(engine)

    assert [p["id"] for p in result["packages"]] == [FAKE_MODEL_PACKAGE]
    assert by_id(result["models"])["fake_x2"]["status"] == "usable"
    assert_valid(engine.request(HELLO), "EngineHelloResponse")
