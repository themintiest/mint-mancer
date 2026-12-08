"""Entry point: ``python -m mintmancer_engine``.

The JSON-RPC protocol over stdio arrives with task 2. For now the Engine only
reports its version.
"""

import argparse

from mintmancer_engine import __version__


def main() -> int:
    parser = argparse.ArgumentParser(prog="mintmancer_engine")
    parser.add_argument("--version", action="version", version=__version__)
    parser.parse_args()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
