"""The Package manifest, `package.json`: its shape and how it is read.

The shape is published as `protocol/package.schema.json`. This reader checks the same rules
by hand, because the Engine depends on no schema library, and it also checks what a schema
can't: that every path a manifest names is one of its files.
"""

import re
from dataclasses import dataclass
from pathlib import PurePosixPath

MANIFEST_NAME = "package.json"
MANIFEST_FORMAT = 2

_PACKAGE_ID = re.compile(r"[a-z0-9][a-z0-9._-]*")
_NAME = re.compile(r"[a-z][a-z0-9_]*")
_MODEL_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
_VERSION = re.compile(r"[0-9]+(\.[0-9]+)*")
_SHA256 = re.compile(r"[0-9a-f]{64}")
_PATH_FORBIDDEN = set('\\:*?"<>|')

_MANIFEST_KEYS = {
    "format",
    "id",
    "kind",
    "version",
    "compatible_engine",
    "license",
    "files",
    "runtime",
    "models",
}
_MODEL_KEYS = {
    "id",
    "architecture",
    "native_scale",
    "content_type",
    "license",
    "weights",
}


# A version as it compares: per part, its length without leading zeros, then its digits.
# Parts stay text, so a version of any length compares without converting it to int.
type VersionKey = tuple[tuple[int, str], ...]


class InvalidManifest(Exception):
    """A manifest that can't be read, or doesn't have the published shape."""


@dataclass(frozen=True)
class License:
    """A license identifier (SPDX where one exists) and its text files, relative paths."""

    id: str
    files: tuple[str, ...]


@dataclass(frozen=True)
class EngineVersions:
    """The core Engine versions a Package works with: `min` <= version < `below`."""

    min: VersionKey
    below: VersionKey | None


@dataclass(frozen=True)
class RuntimeWeights:
    """A Model's weights for one Runtime: the files it loads, relative paths."""

    runtime: str
    files: tuple[str, ...]


@dataclass(frozen=True)
class ModelEntry:
    id: str
    architecture: str
    native_scale: int
    content_type: str
    license: License
    # One entry for each Runtime the Model runs on, in the manifest's order of preference.
    weights: tuple[RuntimeWeights, ...]


@dataclass(frozen=True)
class RuntimeEntry:
    id: str
    # Folders of installed Python files for the import path; empty for an executable.
    import_paths: tuple[str, ...]
    executable: str | None


@dataclass(frozen=True)
class Manifest:
    id: str
    kind: str
    version: str
    compatible_engine: EngineVersions
    license: License
    # Relative path -> SHA-256 checksum.
    files: dict[str, str]
    runtime: RuntimeEntry | None
    models: tuple[ModelEntry, ...]


def parse_version(text: str) -> VersionKey:
    """The key that orders versions part by part as numbers: `1.10` sorts after `1.9`, and
    trailing zero parts don't count (`0.1` equals `0.1.0`).

    Raises ValueError for anything but dot-separated digits.
    """
    if not _VERSION.fullmatch(text):
        raise ValueError(f"not a version: {text!r}")
    parts = [part.lstrip("0") for part in text.split(".")]
    while parts and not parts[-1]:
        parts.pop()
    return tuple((len(part), part) for part in parts)


def is_text(value: str) -> bool:
    """Whether `value` is Unicode text that can be written as UTF-8. JSON escapes, and
    Windows file names, can hold half of a UTF-16 surrogate pair, which can't."""
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return True


def parse_manifest(data: object) -> Manifest:
    """Read a decoded `package.json`. Raises InvalidManifest."""
    _check_text(data)
    manifest = _object(data, "manifest", required=_MANIFEST_KEYS - {"runtime", "models"})
    if manifest.keys() - _MANIFEST_KEYS:
        raise InvalidManifest(f"unknown keys {sorted(manifest.keys() - _MANIFEST_KEYS)}")
    if manifest["format"] != MANIFEST_FORMAT or isinstance(manifest["format"], bool):
        raise InvalidManifest(f"unknown format {manifest['format']!r}")
    kind = manifest["kind"]
    if kind not in ("runtime", "model"):
        raise InvalidManifest(f"unknown kind {kind!r}")

    files = _files(manifest["files"])
    runtime = None
    models: tuple[ModelEntry, ...] = ()
    if kind == "runtime":
        if "models" in manifest or "runtime" not in manifest:
            raise InvalidManifest("a Runtime package has `runtime` and no `models`")
        runtime = _runtime(manifest["runtime"], files)
    else:
        if "runtime" in manifest or "models" not in manifest:
            raise InvalidManifest("a Model package has `models` and no `runtime`")
        models = _models(manifest["models"], files)

    return Manifest(
        id=_matching(manifest["id"], _PACKAGE_ID, "id"),
        kind=str(kind),
        version=_matching(manifest["version"], _VERSION, "version"),
        compatible_engine=_engine_versions(manifest["compatible_engine"]),
        license=_license(manifest["license"], files),
        files=files,
        runtime=runtime,
        models=models,
    )


def _check_text(data: object) -> None:
    """Raise InvalidManifest if any key or string in `data` isn't Unicode text."""
    pending = [data]
    while pending:
        value = pending.pop()
        if isinstance(value, str) and not is_text(value):
            raise InvalidManifest("a string isn't Unicode text")
        if isinstance(value, dict):
            pending.extend(value.keys())
            pending.extend(value.values())
        elif isinstance(value, list):
            pending.extend(value)


def _object(value: object, what: str, *, required: set[str]) -> dict[str, object]:
    if not isinstance(value, dict):
        raise InvalidManifest(f"{what} must be an object")
    result: dict[str, object] = {}
    for key, item in value.items():  # pyright: ignore[reportUnknownVariableType]  # checked to be a dict above
        if not isinstance(key, str):
            raise InvalidManifest(f"{what} has a key that isn't a string")
        result[key] = item
    missing = required - result.keys()
    if missing:
        raise InvalidManifest(f"{what} lacks {sorted(missing)}")
    return result


def _list(value: object, what: str) -> list[object]:
    if not isinstance(value, list) or not value:
        raise InvalidManifest(f"{what} must be a non-empty list")
    return list(value)  # pyright: ignore[reportUnknownArgumentType]  # checked to be a list above


def _matching(value: object, pattern: re.Pattern[str], what: str) -> str:
    if not isinstance(value, str) or not pattern.fullmatch(value):
        raise InvalidManifest(f"invalid {what}: {value!r}")
    return value


def _relative_path(value: object, what: str) -> str:
    """A path inside the Package's folder, with forward slashes and no `.` or `..` parts."""
    if not isinstance(value, str) or not value or _PATH_FORBIDDEN & set(value):
        raise InvalidManifest(f"invalid path in {what}: {value!r}")
    parts = value.split("/")
    if any(part in ("", ".", "..") for part in parts) or PurePosixPath(value).is_absolute():
        raise InvalidManifest(f"invalid path in {what}: {value!r}")
    return value


def _listed_file(value: object, files: dict[str, str], what: str) -> str:
    path = _relative_path(value, what)
    if path not in files:
        raise InvalidManifest(f"{what} names {path!r}, which isn't in `files`")
    return path


def _files(value: object) -> dict[str, str]:
    files: dict[str, str] = {}
    for item in _list(value, "files"):
        entry = _object(item, "a file", required={"path", "sha256"})
        if entry.keys() != {"path", "sha256"}:
            raise InvalidManifest("a file has only `path` and `sha256`")
        path = _relative_path(entry["path"], "files")
        if path in files:
            raise InvalidManifest(f"{path!r} is listed twice")
        files[path] = _matching(entry["sha256"], _SHA256, "sha256")
    return files


def _license(value: object, files: dict[str, str]) -> License:
    entry = _object(value, "license", required={"id", "files"})
    if entry.keys() != {"id", "files"}:
        raise InvalidManifest("a license has only `id` and `files`")
    license_id = entry["id"]
    if not isinstance(license_id, str) or not license_id:
        raise InvalidManifest("a license id must be a non-empty string")
    paths = tuple(_listed_file(path, files, "license") for path in _list(entry["files"], "license"))
    return License(id=license_id, files=paths)


def _engine_versions(value: object) -> EngineVersions:
    entry = _object(value, "compatible_engine", required={"min"})
    if entry.keys() - {"min", "below"}:
        raise InvalidManifest("compatible_engine has only `min` and `below`")
    below = entry.get("below")
    return EngineVersions(
        min=parse_version(_matching(entry["min"], _VERSION, "min")),
        below=None if below is None else parse_version(_matching(below, _VERSION, "below")),
    )


def _runtime(value: object, files: dict[str, str]) -> RuntimeEntry:
    entry = _object(value, "runtime", required={"id"})
    if entry.keys() - {"id", "import_paths", "executable"}:
        raise InvalidManifest("unknown keys in runtime")
    has_paths, has_executable = "import_paths" in entry, "executable" in entry
    if has_paths == has_executable:
        raise InvalidManifest("a Runtime has either `import_paths` or `executable`")
    import_paths: tuple[str, ...] = ()
    executable = None
    if has_paths:
        import_paths = tuple(
            _relative_path(path, "import_paths")
            for path in _list(entry["import_paths"], "import_paths")
        )
    else:
        executable = _listed_file(entry["executable"], files, "executable")
    return RuntimeEntry(
        id=_matching(entry["id"], _NAME, "runtime id"),
        import_paths=import_paths,
        executable=executable,
    )


def _models(value: object, files: dict[str, str]) -> tuple[ModelEntry, ...]:
    models: list[ModelEntry] = []
    for item in _list(value, "models"):
        entry = _object(item, "a Model", required=_MODEL_KEYS)
        if entry.keys() != _MODEL_KEYS:
            raise InvalidManifest(f"unknown keys in a Model: {sorted(entry.keys() - _MODEL_KEYS)}")
        scale = entry["native_scale"]
        if not isinstance(scale, int) or isinstance(scale, bool) or scale < 1:
            raise InvalidManifest(f"invalid native_scale: {scale!r}")
        models.append(
            ModelEntry(
                id=_matching(entry["id"], _MODEL_ID, "Model id"),
                architecture=_matching(entry["architecture"], _NAME, "architecture"),
                native_scale=scale,
                content_type=_matching(entry["content_type"], _NAME, "content_type"),
                license=_license(entry["license"], files),
                weights=_weights(entry["weights"], files),
            )
        )
    return tuple(models)


def _weights(value: object, files: dict[str, str]) -> tuple[RuntimeWeights, ...]:
    """A Model's weights: Runtime id -> its files, each listed once and in `files`."""
    entry = _object(value, "weights", required=set())
    if not entry:
        raise InvalidManifest("a Model has weights for at least one Runtime")
    weights: list[RuntimeWeights] = []
    for runtime, paths in entry.items():
        listed = [_listed_file(path, files, "weights") for path in _list(paths, "weights")]
        if len(set(listed)) != len(listed):
            raise InvalidManifest(f"the weights for {runtime!r} list a file twice")
        weights.append(RuntimeWeights(_matching(runtime, _NAME, "runtime"), tuple(listed)))
    return tuple(weights)
