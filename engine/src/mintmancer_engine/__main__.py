"""Entry point: ``python -m mintmancer_engine``.

The Engine speaks JSON-RPC on stdin and stdout until stdin closes, which also
happens when the App exits.
"""

import argparse
import logging
import sys

from mintmancer_engine import __version__
from mintmancer_engine.rpc import serve


def main() -> int:
    parser = argparse.ArgumentParser(prog="mintmancer_engine")
    parser.add_argument("--version", action="version", version=__version__)
    parser.parse_args()
    # stdout carries only JSON-RPC, so logging goes to stderr.
    logging.basicConfig(level=logging.INFO, stream=sys.stderr)
    serve(sys.stdin.buffer, sys.stdout.buffer, engine_version=__version__)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
