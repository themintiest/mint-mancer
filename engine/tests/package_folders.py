"""Writing installed Packages into a packages folder, as the App installs them.

Every manifest written with `write_package` is checked against protocol/package.schema.json
first, unless the test means to write an invalid one.
"""

import hashlib
import json
from pathlib import Path
from typing import Any

from jsonschema import Draft202012Validator

from mintmancer_engine import __version__

PACKAGE_SCHEMA_PATH = Path(__file__).resolve().parents[2] / "protocol" / "package.schema.json"
PACKAGE_SCHEMA: dict[str, Any] = json.loads(PACKAGE_SCHEMA_PATH.read_text(encoding="utf-8"))

# The fake upscaler's Architecture and its two Runtimes (tests/fakes/sitecustomize.py).
FAKE_ARCHITECTURE = "fake_nearest"
FAKE_RUNTIME = "fake"
FAKE_SPARE_RUNTIME = "fake_spare"
# The Model package with `fake_x2` and `fake_x4` that `start_engine_with_fake` installs.
FAKE_MODEL_PACKAGE = "fake-models"

LICENSE_TEXT = b"Permission is hereby granted, free of charge, ...\n"


def manifest_errors(manifest: object) -> list[str]:
    """What protocol/package.schema.json finds wrong with `manifest`."""
    validator = Draft202012Validator(PACKAGE_SCHEMA)
    return [error.message for error in validator.iter_errors(manifest)]


def sha256(content: bytes) -> str:
    return hashlib.sha256(content).hexdigest()


def model_manifest(
    package_id: str = FAKE_MODEL_PACKAGE,
    version: str = "1.0.0",
    *,
    models: list[dict[str, Any]] | None = None,
    files: dict[str, bytes] | None = None,
    compatible_engine: dict[str, str] | None = None,
) -> tuple[dict[str, Any], dict[str, bytes]]:
    """A Model package's manifest and files: by default the fake upscaler's `fake_x2` and
    `fake_x4`, under the MIT license."""
    if models is None:
        models = [fake_model("fake_x2", 2), fake_model("fake_x4", 4)]
    if files is None:
        files = {"LICENSE.txt": LICENSE_TEXT} | {
            path: f"weights of {path}".encode() for m in models for path in weights_files(m)
        }
    manifest = {
        "format": 2,
        "id": package_id,
        "kind": "model",
        "version": version,
        "compatible_engine": compatible_engine or {"min": __version__},
        "license": {"id": "MIT", "files": ["LICENSE.txt"]},
        "files": [{"path": path, "sha256": sha256(data)} for path, data in files.items()],
        "models": models,
    }
    return manifest, files


def fake_model(
    model_id: str,
    scale: int,
    *,
    architecture: str = FAKE_ARCHITECTURE,
    runtime: str = FAKE_RUNTIME,
    weights: dict[str, list[str]] | None = None,
) -> dict[str, Any]:
    """A Model entry. Its weights are one file for `runtime`, unless `weights` gives the
    files of each Runtime."""
    return {
        "id": model_id,
        "architecture": architecture,
        "native_scale": scale,
        "content_type": "photo",
        "license": {"id": "MIT", "files": ["LICENSE.txt"]},
        "weights": weights or {runtime: [f"weights/{model_id}.bin"]},
    }


def weights_files(model: dict[str, Any]) -> list[str]:
    """Every weights file of a Model entry, for all its Runtimes."""
    return [path for paths in model["weights"].values() for path in paths]


def runtime_manifest(
    package_id: str = "fake-runtime",
    version: str = "1.0.0",
    *,
    runtime_id: str = FAKE_RUNTIME,
    files: dict[str, bytes] | None = None,
    compatible_engine: dict[str, str] | None = None,
) -> tuple[dict[str, Any], dict[str, bytes]]:
    """A Runtime package whose import path is its `site-packages` folder: by default for
    the fake Runtime, with one installed Python file. `files` are the files of its
    `site-packages` folder, by path inside it; the license is added to them."""
    if files is None:
        files = {"fake_runtime.py": b"VERSION = 1\n"}
    files = {"LICENSE.txt": LICENSE_TEXT} | {f"site-packages/{p}": d for p, d in files.items()}
    manifest = {
        "format": 2,
        "id": package_id,
        "kind": "runtime",
        "version": version,
        "compatible_engine": compatible_engine or {"min": __version__},
        "license": {"id": "BSD-3-Clause", "files": ["LICENSE.txt"]},
        "files": [{"path": path, "sha256": sha256(data)} for path, data in files.items()],
        "runtime": {"id": runtime_id, "import_paths": ["site-packages"]},
    }
    return manifest, files


def write_package(
    packages_dir: Path,
    manifest: object,
    files: dict[str, bytes],
    *,
    package_id: str | None = None,
    version: str | None = None,
    valid: bool = True,
) -> Path:
    """Install a Package at `<packages_dir>/<id>/<version>/` and return its folder.

    The folder names default to the manifest's id and version. With `valid=False` the
    manifest is written whatever its shape; otherwise it must match the schema.
    """
    if valid:
        assert manifest_errors(manifest) == []
    fields = manifest if isinstance(manifest, dict) else {}
    folder = packages_dir / (package_id or fields["id"]) / (version or fields["version"])
    folder.mkdir(parents=True)
    for path, data in files.items():
        (folder / path).parent.mkdir(parents=True, exist_ok=True)
        (folder / path).write_bytes(data)
    (folder / "package.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return folder


def snapshot(folder: Path) -> dict[str, tuple[int, bytes]]:
    """Every file under `folder`, with its modification time and content."""
    return {
        str(path.relative_to(folder)): (path.stat().st_mtime_ns, path.read_bytes())
        for path in sorted(folder.rglob("*"))
        if path.is_file()
    }
