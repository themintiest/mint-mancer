"""Finding the installed Packages: `<packages folder>/<package id>/<version>/package.json`.

Discovery only reads. It checks each manifest's shape, that the Package was built for this
core Engine version and that its files are present. It never computes checksums: reading
several GB at every start would slow the Engine down, and the App verifies them on install.
A broken Package is reported with its problem; it never stops discovery.
"""

import json
import logging
from collections.abc import Callable
from dataclasses import dataclass
from enum import Enum, auto
from pathlib import Path

from mintmancer_engine.packages.manifest import (
    MANIFEST_NAME,
    EngineVersions,
    InvalidManifest,
    Manifest,
    VersionKey,
    is_text,
    parse_manifest,
    parse_version,
)

logger = logging.getLogger(__name__)


class PackageProblem(Enum):
    """Why an installed Package can't be used."""

    INVALID_MANIFEST = auto()
    INCOMPATIBLE_VERSION = auto()
    MISSING_FILES = auto()


@dataclass(frozen=True)
class InstalledPackage:
    """One installed Package. `manifest` is None when it couldn't be read."""

    id: str
    version: str
    folder: Path
    manifest: Manifest | None
    problem: PackageProblem | None


def discover_packages(packages_dir: Path | None, engine_version: str) -> list[InstalledPackage]:
    """Every installed Package under `packages_dir`: by id, and each id's versions newest
    first (folders whose names aren't versions last).

    A missing or empty folder, or None, means no Packages.
    """
    if packages_dir is None:
        logger.info("No packages folder given")
        return []
    # Absolute, so that the paths reported for license files are too.
    packages_dir = packages_dir.absolute()
    try:
        id_folders = sorted(_named_folders(packages_dir))
    except OSError:
        logger.info("No packages folder at %s", packages_dir.name)
        return []
    engine = parse_version(engine_version)
    packages: list[InstalledPackage] = []
    for id_folder in id_folders:
        try:
            version_folders = _newest_first(_named_folders(id_folder))
        except OSError:
            logger.warning("Can't read the Package folder %s", id_folder.name)
            continue
        packages.extend(_package(folder, packages_dir, engine) for folder in version_folders)
    for package in packages:
        logger.info(
            "Package %s %s: %s",
            package.id,
            package.version,
            "ok" if package.problem is None else package.problem.name.lower(),
        )
    return packages


def _named_folders(parent: Path) -> list[Path]:
    """The folders in `parent`, without those whose names aren't Unicode text: no Package
    id or version can be such a name, and it couldn't be reported. Raises OSError."""
    folders: list[Path] = []
    for path in parent.iterdir():
        if not is_text(path.name):
            logger.warning("Skipping a folder whose name isn't Unicode text: %a", path.name)
        elif path.is_dir():
            folders.append(path)
    return folders


def _newest_first(folders: list[Path]) -> list[Path]:
    """Version folders, newest first; folders whose names aren't versions last."""
    versions: list[tuple[VersionKey, Path]] = []
    others: list[Path] = []
    for folder in folders:
        try:
            versions.append((parse_version(folder.name), folder))
        except ValueError:
            others.append(folder)
    versions.sort(key=lambda entry: entry[0], reverse=True)
    return [folder for _, folder in versions] + sorted(others)


def _package(folder: Path, packages_dir: Path, engine: VersionKey) -> InstalledPackage:
    package_id, version = folder.parent.name, folder.name
    try:
        _check_folder_inside(folder, packages_dir)
        manifest = _read_manifest(folder)
        _check_inside(manifest, folder)
    except InvalidManifest as error:
        logger.warning("Package %s %s: invalid manifest: %s", package_id, version, error)
        return InstalledPackage(package_id, version, folder, None, PackageProblem.INVALID_MANIFEST)
    return InstalledPackage(
        package_id, version, folder, manifest, _problem(manifest, folder, engine)
    )


def _read_manifest(folder: Path) -> Manifest:
    try:
        data = json.loads((folder / MANIFEST_NAME).read_text(encoding="utf-8"))
    # ValueError covers undecodable bytes, malformed JSON and integers too long to convert;
    # RecursionError, JSON nested too deeply.
    except (OSError, ValueError, RecursionError) as error:
        raise InvalidManifest(f"{MANIFEST_NAME} can't be read: {type(error).__name__}") from error
    manifest = parse_manifest(data)
    if (manifest.id, manifest.version) != (folder.parent.name, folder.name):
        raise InvalidManifest("the id and version don't match the Package's folders")
    return manifest


def _problem(manifest: Manifest, folder: Path, engine: VersionKey) -> PackageProblem | None:
    if not _compatible(manifest.compatible_engine, engine):
        return PackageProblem.INCOMPATIBLE_VERSION
    files = list(manifest.files)
    folders = [] if manifest.runtime is None else list(manifest.runtime.import_paths)
    missing = [p for p in files if not _present(folder / p, Path.is_file)]
    missing += [p for p in folders if not _present(folder / p, Path.is_dir)]
    if missing:
        logger.warning("Package %s: missing %s", manifest.id, ", ".join(sorted(missing)))
        return PackageProblem.MISSING_FILES
    return None


def _check_folder_inside(folder: Path, packages_dir: Path) -> None:
    """Raise InvalidManifest if the Package's folder, or its manifest, is a link or junction
    that leads out of the packages folder."""
    try:
        root = packages_dir.resolve()
        inside = all(
            path.resolve().is_relative_to(root) for path in (folder, folder / MANIFEST_NAME)
        )
    except OSError:
        return  # Can't be read: reading the manifest reports it.
    if not inside:
        raise InvalidManifest("the Package's folder leads out of the packages folder")


def _check_inside(manifest: Manifest, folder: Path) -> None:
    """Raise InvalidManifest if a path of the manifest leads out of the Package's folder
    through a link or junction: nothing of such a manifest is trusted or reported."""
    folders = [] if manifest.runtime is None else list(manifest.runtime.import_paths)
    escaping = [path for path in [*manifest.files, *folders] if _leaves(folder, path)]
    if escaping:
        raise InvalidManifest(f"paths lead out of the Package: {', '.join(escaping)}")


def _leaves(folder: Path, path: str) -> bool:
    """Whether `path` ends up outside `folder` once links and junctions are followed."""
    try:
        return not (folder / path).resolve().is_relative_to(folder.resolve())
    except OSError:
        return False  # Not there, or can't be read: reported as missing.


def _present(path: Path, check: Callable[[Path], bool]) -> bool:
    """`check(path)`, with a path that can't be read counting as absent."""
    try:
        return check(path)
    except OSError:
        logger.warning("Can't check %s", path.name, exc_info=True)
        return False


def _compatible(versions: EngineVersions, engine: VersionKey) -> bool:
    return versions.min <= engine and (versions.below is None or engine < versions.below)
