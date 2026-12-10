# Engine (Python)

Python 3.13 package `mintmancer_engine`, managed with `uv`. Run it as `python -m mintmancer_engine`.

## Checks

Run all of these before pushing:

```sh
uv sync --locked --inexact     # fails if uv.lock is out of date; keeps extra packages such as PyTorch
uv run ruff format --check .   # check; `uv run ruff format .` to fix
uv run ruff check .            # lint, including the network, pickle, print and shell bans
uv run pyright                 # type check of src/, standard mode
uv run pytest                  # skips @pytest.mark.gpu; `uv run pytest -m gpu` on a GPU machine
```

CI runs the same checks, except that it syncs exactly (`uv sync --locked`, without `--inexact`) into a fresh environment, so a dependency installed only on your machine still fails there.

Add dependencies with `uv add <pkg>` (or `uv add --dev <pkg>`) so that `uv.lock` stays in sync.

## Runtimes and Models in development

The core Engine runs with no Runtime and no Model installed. It finds Models in installed Packages under `--packages-dir` (see `protocol/package.schema.json`), and a Runtime is available only when it actually works. To run real Models on a development machine:

1. **PyTorch**: the optional `torch-cuda` dependency group installs PyTorch built for CUDA 12.8 from PyTorch's own package index (Blackwell GPUs need cu128 or newer). The core needs nothing from it, and CI never installs it.

   ```sh
   uv sync --group torch-cuda
   uv run --group torch-cuda python -m mintmancer_engine --packages-dir .dev-packages
   ```

   Any `uv sync` without `--inexact`, a plain `uv sync` included, removes it again; `uv sync --group torch-cuda` brings it back. The checks above keep it: neither `uv sync --inexact` nor `uv run` removes packages.

2. **Model packages**: `scripts/build_dev_model_package.py` builds the `RealESRGAN_x4plus` Model package, in the production format, into `engine/.dev-packages/` (gitignored). It downloads the weights and the license, and checks each against its pinned SHA-256:

   ```sh
   uv run python scripts/build_dev_model_package.py
   ```

   The script is a developer tool outside the Engine package and is never imported by it. Its network use has a narrow `ruff` exemption in `pyproject.toml`; the Engine's network ban is unchanged.

The Engine has no development mode: discovery, Runtime checks and the registry work the same with these as with installed Packages.

## Layout

Code lives in `src/mintmancer_engine/<module>/`, with modules and import direction as defined in `.claude/rules/architecture.md`. Use absolute imports (`from mintmancer_engine.pipeline import ...`); the import-boundary test rejects relative ones. Code goes in files named for what they contain, and each `__init__.py` only lists the module's public names; see `.claude/rules/code-organization.md`.

## Conventions

- The Engine's version (`project.version` in `pyproject.toml` and `__version__`) is dot-separated digits only, such as `0.2.0`: Packages name the core Engine versions they work with and are compared to it part by part. No `rc1`, `.dev0` or `+local` suffixes; a test checks it.
- Every function in `src/` has type hints.
- A Pyright suppression names the rule and carries a comment explaining why, for example `# pyright: ignore[reportUnknownMemberType]  # torch stub gap`. Suppressions cover one line, never a whole file.
- The same applies to ruff: `# noqa: <code>` with a reason.
- Failures that reach the protocol are mapped to the schema's error codes in `jobs`. Lower modules raise specific exceptions, and `jobs` decides the code.
- Write to stdout only through `rpc`. Everything else logs.

## Tests

- Black-box tests through the process and stdio. See `.claude/rules/testing.md`.
- `tests/test_import_boundaries.py` enforces the layering, where `torch` may be imported, that no Runtime is imported at the top level, what tests may import, generic file names, and that no `__init__.py` defines a function or class. Update its map when adding a module.
- Tests install Packages into a temporary packages folder with `tests/package_folders.py`, which checks each manifest against `protocol/package.schema.json`.
- `uv run pytest -m gpu` runs the real `RealESRGAN_x4plus` Model on the CUDA and CPU Devices. It needs PyTorch and the development Model package (see above); its tests skip without them. On Windows the NVIDIA driver lets a process spill past the GPU's memory into system memory instead of failing, so the out-of-memory test caps PyTorch's share with `PYTORCH_CUDA_ALLOC_CONF=per_process_memory_fraction:…`.
