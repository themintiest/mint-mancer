"""Entry point: ``python -m mintmancer_engine``.

The Engine speaks JSON-RPC on stdin and stdout until stdin closes, which also
happens when the App exits. Everything else goes to the log.
"""

import argparse
import sys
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
    args = parser.parse_args()
    packages_dir: Path | None = args.packages_dir
    with engine_log(__version__) as protocol_out:
        # Imported once the log is set up, so that a failure to import is logged too.
        from mintmancer_engine.rpc import serve

        serve(
            sys.stdin.buffer,
            protocol_out,
            engine_version=__version__,
            packages_dir=packages_dir,
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
