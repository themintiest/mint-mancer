"""Entry point: ``python -m mintmancer_engine``.

The Engine speaks JSON-RPC on stdin and stdout until stdin closes, which also
happens when the App exits. Everything else goes to the log.
"""

import argparse
import sys

from mintmancer_engine import __version__
from mintmancer_engine.logs import engine_log


def main() -> int:
    parser = argparse.ArgumentParser(prog="mintmancer_engine")
    parser.add_argument("--version", action="version", version=__version__)
    parser.parse_args()
    with engine_log(__version__):
        # Imported once the log is set up, so that a failure to import is logged too.
        from mintmancer_engine.rpc import serve

        serve(sys.stdin.buffer, sys.stdout.buffer, engine_version=__version__)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
