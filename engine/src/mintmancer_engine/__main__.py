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
import site  # noqa: E402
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


if __name__ == "__main__":
    raise SystemExit(main())
