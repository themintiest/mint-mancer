# Engine (Python)

Python 3.13 package `mintmancer_engine`, managed with `uv`. Run it as `python -m mintmancer_engine`.

## Checks

Run all of these before pushing (CI runs the same):

```sh
uv sync --locked
uv run ruff format --check .   # check; `uv run ruff format .` to fix
uv run ruff check .            # lint, including the network, pickle, print and shell bans
uv run pyright                 # type check of src/, standard mode
uv run pytest                  # skips @pytest.mark.gpu; `uv run pytest -m gpu` on a GPU machine
```

Add dependencies with `uv add <pkg>` (or `uv add --dev <pkg>`) so that `uv.lock` stays in sync.

## Layout

Code lives in `src/mintmancer_engine/<module>/`, with modules and import direction as defined in `.claude/rules/architecture.md`. Use absolute imports (`from mintmancer_engine.pipeline import ...`); the import-boundary test rejects relative ones. Code goes in files named for what they contain, and each `__init__.py` only lists the module's public names; see `.claude/rules/code-organization.md`.

## Conventions

- Every function in `src/` has type hints.
- A Pyright suppression names the rule and carries a comment explaining why, for example `# pyright: ignore[reportUnknownMemberType]  # torch stub gap`. Suppressions cover one line, never a whole file.
- The same applies to ruff: `# noqa: <code>` with a reason.
- Failures that reach the protocol are mapped to the schema's error codes in `jobs`. Lower modules raise specific exceptions, and `jobs` decides the code.
- Write to stdout only through `rpc`. Everything else logs.

## Tests

- Black-box tests through the process and stdio. See `.claude/rules/testing.md`.
- `tests/test_import_boundaries.py` enforces the layering, where `torch` may be imported, what tests may import, generic file names, and that no `__init__.py` defines a function or class. Update its map when adding a module.
