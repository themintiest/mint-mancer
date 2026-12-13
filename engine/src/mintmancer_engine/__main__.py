"""Entry point: ``python -m mintmancer_engine``.

The Engine speaks JSON-RPC on stdin and stdout until stdin closes, which also
happens when the App exits. Everything else goes to the log.
"""

import sys

# Before anything else is imported: the Engine writes only Job outputs and its log, never
# bytecode, and -I ignores PYTHONDONTWRITEBYTECODE. Bytecode already there, as in a
# precompiled install, is still used.
sys.dont_write_bytecode = True

# After the switch above, which they would otherwise precede.
import argparse  # noqa: E402
import logging  # noqa: E402
from collections.abc import Sequence  # noqa: E402
from pathlib import Path  # noqa: E402

from mintmancer_engine import __version__  # noqa: E402
from mintmancer_engine.logs import engine_log  # noqa: E402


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
            "an import-path folder of an installed Runtime package, to add to the import "
            "path after the Engine's own site-packages; repeat it for each folder, in "
            "order. Only folders that a sound Runtime package under --packages-dir lists "
            "are added, and no .pth file in them is read. Any other folder is logged and "
            "left out, and doesn't stop the Engine"
        ),
    )
    args = parser.parse_args()
    packages_dir: Path | None = args.packages_dir
    import_paths: list[Path] = args.import_path
    with engine_log(__version__) as protocol_out:
        # Imported once the log is set up, so that a failure to import is logged too.
        # Discovery imports nothing but the standard library.
        from mintmancer_engine.packages import discover_packages, sound_import_paths

        _limit_dll_search()
        installed = discover_packages(packages_dir, __version__)
        # Before the Engine imports its own dependencies, so that its own site-packages
        # comes first for every module.
        _add_import_paths(sound_import_paths(import_paths, installed))
        from mintmancer_engine.jobs import check_availability
        from mintmancer_engine.rpc import serve

        serve(
            sys.stdin.buffer,
            protocol_out,
            engine_version=__version__,
            availability=check_availability(installed),
        )
    return 0


def _limit_dll_search() -> None:
    """Load DLLs only from System32, the Python's own folder and folders added on purpose
    (`os.add_dll_directory`, as PyTorch adds its own), never from the working folder or
    PATH. A DLL loaded by bare name, as ncnn loads a Vulkan driver when the Vulkan loader
    fails, would otherwise be searched for there. Before any Runtime or Vulkan is loaded."""
    logger = logging.getLogger(__name__)
    if sys.platform != "win32":
        return
    import ctypes

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    if kernel32.SetDefaultDllDirectories(_LOAD_LIBRARY_SEARCH_DEFAULT_DIRS_AND_SYSTEM32):
        logger.info("DLL search: System32 and the Engine's own folders only")
    else:
        logger.warning("SetDefaultDllDirectories failed: %s", ctypes.get_last_error())


# LOAD_LIBRARY_SEARCH_SYSTEM32 | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS
_LOAD_LIBRARY_SEARCH_DEFAULT_DIRS_AND_SYSTEM32 = 0x00000800 | 0x00001000


def _add_import_paths(folders: Sequence[Path]) -> None:
    """Append each folder to the import path, after the Engine's own site-packages.

    Not with `site.addsitedir`: it would read the folder's .pth files, whose lines can add
    folders from outside the Package and run code.
    """
    logger = logging.getLogger(__name__)
    for folder in folders:
        sys.path.append(str(folder))
        logger.info("Import path: %s added", folder)


if __name__ == "__main__":
    raise SystemExit(main())
