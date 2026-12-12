"""Which `--import-path` folders the Engine adds to its import path.

The App picks a version of each Runtime package and passes its import-path folders. The
Engine adds a folder only when it is one of the `runtime.import_paths` of a Runtime package
that discovery found sound, so a Package that leads out of the packages folder, or one with
any other problem, puts nothing on the import path. Folders are compared once links and
junctions are followed.
"""

import logging
import os
from collections.abc import Sequence
from pathlib import Path

from mintmancer_engine.packages.discovery import InstalledPackage

logger = logging.getLogger(__name__)


def sound_import_paths(
    folders: Sequence[Path], installed: Sequence[InstalledPackage]
) -> list[Path]:
    """The folders of `folders` that sound Runtime packages of `installed` list as import
    paths, in order, each once and with links and junctions followed. Each other folder is
    logged as refused, with why."""
    sound = _sound_folders(installed)
    chosen: dict[str, Path] = {}
    for folder in folders:
        resolved = _resolved(folder)
        if resolved is not None and _key(resolved) in sound:
            chosen.setdefault(_key(resolved), resolved)
            continue
        logger.warning("Import path: %s refused: %s", folder, _why_refused(folder, installed))
    return list(chosen.values())


def _sound_folders(installed: Sequence[InstalledPackage]) -> set[str]:
    """The import-path folders of the sound Runtime packages, with links followed.

    Each folder, and its Package's folder, is resolved again here and kept only if it still
    leads nowhere outside its Package and the packages folder, so that the folder appended
    is the one compared. What is inside the folder isn't checked again: whoever can swap
    anything there after discovery can also change the Package's files."""
    folders: set[str] = set()
    for package in installed:
        manifest = package.manifest
        if package.problem is not None or manifest is None or manifest.runtime is None:
            continue
        package_folder = _resolved(package.folder)
        packages_dir = _resolved(package.folder.parent.parent)
        if package_folder is None or packages_dir is None:
            continue
        if not _is_under(package_folder, packages_dir):
            continue
        for path in manifest.runtime.import_paths:
            resolved = _resolved(package.folder / path)
            if resolved is not None and _is_under(resolved, package_folder):
                folders.add(_key(resolved))
    return folders


def _is_under(path: Path, folder: Path) -> bool:
    """Whether `path` is `folder` or inside it, both with links already followed."""
    return Path(_key(path)).is_relative_to(_key(folder))


def _why_refused(folder: Path, installed: Sequence[InstalledPackage]) -> str:
    owner = next((p for p in installed if _is_inside(folder, p.folder)), None)
    if owner is None:
        return "it isn't in an installed Package"
    if owner.problem is not None:
        return f"its Package {owner.id} {owner.version} is {owner.problem.name.lower()}"
    return f"it isn't an import path of the Package {owner.id} {owner.version}"


def _is_inside(folder: Path, package_folder: Path) -> bool:
    """Whether `folder`, as given, is in `package_folder`, without following links."""
    try:
        return Path(_key(folder.absolute())).is_relative_to(_key(package_folder.absolute()))
    except OSError:
        return False


def _resolved(folder: Path) -> Path | None:
    """`folder` with links and junctions followed; None if it can't be read."""
    try:
        return folder.resolve()
    except OSError:
        return None


def _key(path: Path) -> str:
    """`path` as compared: Windows compares paths without regard to case."""
    return os.path.normcase(str(path))
