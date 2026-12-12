"""Entry point: ``python -m mintmancer_engine``.

The Engine speaks JSON-RPC on stdin and stdout until stdin closes, which also
happens when the App exits. Everything else goes to the log.
"""

import argparse
import logging
import os
import site
import sys
from collections.abc import Buffer
from importlib.machinery import (
    BYTECODE_SUFFIXES,
    EXTENSION_SUFFIXES,
    SOURCE_SUFFIXES,
    ExtensionFileLoader,
    FileFinder,
    SourceFileLoader,
    SourcelessFileLoader,
)
from pathlib import Path

from mintmancer_engine import __version__
from mintmancer_engine.logs import engine_log


def main() -> int:
    parser = argparse.ArgumentParser(prog="mintmancer_engine")
    parser.add_argument("--version", action="version", version=__version__)
    parser.add_argument(
        "--packages-dir",
        type=Path,
        help="the folder of installed Packages, read only; none are installed without it",
    )
    parser.add_argument(
        "--import-path",
        type=Path,
        action="append",
        default=[],
        metavar="FOLDER",
        help=(
            "a folder to add to the import path after the Engine's own site-packages, "
            "reading its .pth files; repeat it for each folder, in order. A missing or "
            "unreadable folder adds nothing and doesn't stop the Engine"
        ),
    )
    args = parser.parse_args()
    packages_dir: Path | None = args.packages_dir
    import_paths: list[Path] = args.import_path
    with engine_log(__version__) as protocol_out:
        # Once the log captures stdout and stderr, so that anything a .pth file prints goes
        # to the log and never into the protocol. Before the Engine imports its own
        # dependencies, so that its own site-packages comes first for every module.
        _read_only_imports_from([*([packages_dir] if packages_dir else []), *import_paths])
        _add_import_paths(import_paths)
        # Imported once the log is set up, so that a failure to import is logged too.
        from mintmancer_engine.rpc import serve

        serve(
            sys.stdin.buffer,
            protocol_out,
            engine_version=__version__,
            packages_dir=packages_dir,
        )
    return 0


def _add_import_paths(folders: list[Path]) -> None:
    """Append each folder to the import path, after the Engine's own site-packages."""
    logger = logging.getLogger(__name__)
    for folder in folders:
        # Never raises for a missing or unreadable folder: nothing is found in it, and
        # the Runtime the folder was for is then reported unavailable.
        site.addsitedir(str(folder))
        logger.info("Import path: %s added", folder)


def _read_only_imports_from(folders: list[Path]) -> None:
    """Import modules from inside `folders` without writing their bytecode there.

    Runtime packages sit in the packages folder, which the Engine only reads, and -I ignores
    PYTHONDONTWRITEBYTECODE. Elsewhere, as in the Engine's own site-packages, Python still
    caches bytecode, so that later starts stay fast.
    """
    roots = [os.path.normcase(os.path.abspath(folder)) for folder in folders]

    def inside(path: str) -> bool:
        path = os.path.normcase(os.path.abspath(path))
        for root in roots:
            try:
                if os.path.commonpath([path, root]) == root:
                    return True
            except ValueError:  # on another drive
                continue
        return False

    def finder(path: str) -> FileFinder:
        # Anything else, such as a zip file, is left to Python's own path hooks.
        if not path or not os.path.isdir(path) or not inside(path):
            raise ImportError("not a folder inside a Runtime package")
        return FileFinder(
            path,
            (ExtensionFileLoader, EXTENSION_SUFFIXES),
            (_ReadOnlySourceFileLoader, SOURCE_SUFFIXES),
            (SourcelessFileLoader, BYTECODE_SUFFIXES),
        )

    sys.path_hooks.insert(0, finder)
    sys.path_importer_cache.clear()


class _ReadOnlySourceFileLoader(SourceFileLoader):
    """Loads a module from its source, using bytecode already there, but writes none."""

    def set_data(self, path: str, data: Buffer, *, _mode: int = 0o666) -> None:
        return None


if __name__ == "__main__":
    raise SystemExit(main())
