# MintMancer Engine

The Python process that runs Jobs for the App. It communicates only over stdio and runs one Job at a time.

## Development

Requires [uv](https://docs.astral.sh/uv/).

```sh
uv sync
uv run pytest
uv run python -m mintmancer_engine --version
```

## License files

`LICENSE` and `LICENSE-ADDITIONAL-PERMISSION.md` in this folder are copies of the files at the repository root, so that the built Engine package ships them. CI fails if they drift. Edit the root files, then copy them here.
