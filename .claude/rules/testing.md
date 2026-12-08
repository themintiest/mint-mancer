# Testing

Test behaviour through the two public seams, and assert only on what the other side of the seam can observe.

## Seam 1: the protocol

- **Engine tests** start the real Engine process (`python -m mintmancer_engine`) and talk to it over stdio. They assert on JSON-RPC messages, output files and exit codes. Tests import nothing from `mintmancer_engine` except `__version__` (enforced by `test_import_boundaries.py`).
- **App tests** pump the whole App against a fake Engine that speaks the schema, and assert on what is on screen.
- Every protocol message in a test is validated against the protocol schema.

## Seam 2: the Architecture contract

- The Engine's tests use a fake Architecture (for example a 2× nearest-neighbour upscaler) so the whole suite runs on CPU.
- A test that needs a real GPU or real Model weights is marked `@pytest.mark.gpu`. It is skipped by default; run it with `uv run pytest -m gpu`.

## Fakes

Fakes stand in at exactly two points: the Architecture (Engine) and the Engine process (App). Everything else is real.

## Bugs

A bug fix starts with a test at one of the seams that fails on the bug, then passes with the fix.

## Static checks

The import-boundary tests read source files without running them. They are the one kind of test that looks at code structure, and they stay limited to the rules in `architecture.md` and `security.md`.
