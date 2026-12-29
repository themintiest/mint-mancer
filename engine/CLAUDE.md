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

2. **Model packages**: `scripts/build_model_packages.py` builds three Model packages, in the production format (format 2: each Model listed once, with its weights files for each Runtime it runs on), into `engine/.dev-packages/` (gitignored): `realesrgan-x4plus` (`RealESRGAN_x4plus`, Real-ESRGAN, with weights for PyTorch and ncnn), `realesr-general-x4v3` (`realesr-general-x4v3`, SRVGGNetCompact, Architecture `srvgg`, with weights for ncnn) and `span-nomos8k-otf-medium` (`4xNomos8k_span_otf_medium`, SPAN, with weights for PyTorch). It downloads each one's weights and license, and checks each file against its pinned SHA-256; the ncnn weights come from Real-ESRGAN's ncnn release zip, whose checksum is pinned too, and those of `realesr-general-x4v3`, which Real-ESRGAN doesn't publish, are made from its PyTorch checkpoint by `scripts/srvgg_ncnn_weights.py`, without PyTorch and checked against pinned checksums. `--package <id>` builds one Package only. `--runtimes` keeps only the weights of the Runtimes named (`torch`, `ncnn`), skipping a Package left with none, and `--out` names another packages folder:

   ```sh
   uv run python scripts/build_model_packages.py
   uv run python scripts/build_model_packages.py --runtimes ncnn --out <packages folder>
   ```

   `--downloads <folder>` keeps every download there under its pinned checksum, so a later run needs no network.

   A Model is usable when one of the Runtimes it has weights for is available and has an implementation for its Architecture; each Job runs on the most preferred of those that can use its Device (`RUNTIME_PREFERENCE` in `jobs/availability.py`). The Engine reads format 2 only: rebuild development packages made by the script's earlier version.

   The App runs a Job with the Model chosen in its Workspace, `RealESRGAN_x4plus` until the user chooses another, so every Model built here can be tried in the App.

   The script is a developer tool outside the Engine package and is never imported by it. Its network use has a narrow `ruff` exemption in `pyproject.toml`; the Engine's network ban is unchanged.

3. **ncnn**: `scripts/build_runtime_packages.py` builds the ncnn Runtime package into `engine/.dev-packages/ncnn/<version>/`, in the production format. It installs the ncnn wheel pinned with its hashes in `uv.lock` (the `ncnn` dependency group, which is never synced into the Engine's environment) without its declared dependencies, and leaves out the wheel's `model_zoo` and `utils` folders, its only code that downloads. Its license is ncnn's plus that of each DLL the wheel bundles: Microsoft's Visual C++ runtime DLLs, which delvewheel puts in `ncnn.libs`, add `LicenseRef-Microsoft-VC-Redist`, with the App's own text for it (`app/assets/licenses/Microsoft-VC-Redist.txt`) as a license file. A DLL it can't map to a license, by its name without delvewheel's `-<hash>` suffix, fails the build. The Runtime package's import path is its `site-packages` folder, which the App passes as `--import-path`:

   ```sh
   uv run python scripts/build_runtime_packages.py
   uv run python -m mintmancer_engine --packages-dir .dev-packages --import-path .dev-packages/ncnn/<version>/site-packages
   ```

   CI runs this script and `build_model_packages.py --runtimes ncnn`, with their downloads cached under the pinned checksums; the installer's build is to use the same script. To move to another ncnn version, `uv add --group ncnn --no-sync ncnn==<version>`, check the Runtime check's FP16 rule against that version's `src/gpu.cpp`, and rerun the `gpu` tests.

The Engine has no development mode: discovery, Runtime checks and the registry work the same with these as with installed Packages.

## Publishing Packages

The App downloads Packages that `scripts/publish_packages.py` packs and signs with Ed25519. A Package's signature covers its manifest, which lists the SHA-256 of every file; the Catalog, the signed list of what can be downloaded, gives the SHA-256 of each Package file. Formats are in `protocol/catalog.schema.json`. The App accepts either when one of its signatures is by a key in `app/lib/src/services/trusted_keys.dart`, and turns downloading off while that list is empty. Signatures are checked when a Package is installed, never afterwards, so installed Packages keep working when a key is replaced.

The script runs on the maintainer's machine only: private keys stay out of the repository, CI and every online service.

1. **Once, make two keys**, the one to sign with and a spare that takes over if the first is lost. Keep each, with its password, in its own safe place away from this machine as well. Add both public keys, which the command prints, to `trusted_keys.dart`:

   ```sh
   uv run --script scripts/publish_packages.py new-key --out <folder outside the repository>/packages-1.pem
   uv run --script scripts/publish_packages.py new-key --out <folder outside the repository>/packages-2.pem
   ```

2. **For each new version of a Package**, set the oldest Engine version that can run it in the build script (`min_engine`), build it, describe it in `scripts/catalog_listing.json`, and pack it into `engine/dist/packages/`:

   ```sh
   uv run python scripts/build_model_packages.py --runtimes ncnn --package realesr-general-x4v3
   uv run --script scripts/publish_packages.py pack --key <key file> --package realesr-general-x4v3
   ```

3. **Write the Catalog**. It lists every Package file in `engine/dist/packages/`, so keep there exactly the versions to offer:

   ```sh
   uv run --script scripts/publish_packages.py catalog --key <key file>
   ```

4. **Upload to `themintiest/mint-mancer-packages`** (GitHub Releases): the Package file to a new release of its own, tagged `<id>-<version>`, whose files never change; then the license texts and, last, the Catalog to the release tagged `catalog`, the only one whose files are replaced:

   ```sh
   gh release create realesr-general-x4v3-1.0.0 dist/packages/realesr-general-x4v3-1.0.0.zip --repo themintiest/mint-mancer-packages
   gh release upload catalog dist/packages/*.licenses.txt dist/packages/catalog.json --clobber --repo themintiest/mint-mancer-packages
   ```

The Catalog expires after a year (`--days`), and then the App refuses it: repeat steps 3 and 4's second command before that. The Catalog gives the SHA-256 of each published Package file, so when `engine/dist/packages/` no longer holds them, as on another machine, download the published ones instead of packing them again, which can give a different file with another Python:

```sh
gh release download realesr-general-x4v3-1.0.0 --dir dist/packages --repo themintiest/mint-mancer-packages
gh release download catalog --pattern "*.licenses.txt" --dir dist/packages --repo themintiest/mint-mancer-packages
```
 To replace a key:

1. Release an App that trusts both.
2. Pack a new version of every Package, signed with both (`--key` twice), since a published version is never signed again. Then sign the Catalog with both. `catalog` refuses to list a Package that lacks a signature by one of its keys: an App that trusts only that key would refuse it after downloading it.
3. Remove the old key in a later release.

When a key is lost, the spare signs the Catalog alone, with `--accept-other-keys` for the Packages only the lost key signed. They install as long as the App trusts the lost key, so they need new versions too before it is removed.

To try it in a debug build of the App, sign with a throwaway key, give `catalog` the `--base-url` of an HTTPS server on this machine, and see "Downloading Models" in `app/CLAUDE.md`. The App must be at least the Package's `min_app_version`: until its own version is raised, lower that one in `scripts/catalog_listing.json` for the trial, and don't commit it.

## Layout

Code lives in `src/mintmancer_engine/<module>/`, with modules and import direction as defined in `.claude/rules/architecture.md`. Use absolute imports (`from mintmancer_engine.image_upscaling import ...`); the import-boundary test rejects relative ones. Code goes in files named for what they contain, and each `__init__.py` only lists the module's public names; see `.claude/rules/code-organization.md`.

## Conventions

- The Engine's version (`project.version` in `pyproject.toml` and `__version__`) is dot-separated digits only, such as `0.2.0`: Packages name the core Engine versions they work with and are compared to it part by part. No `rc1`, `.dev0` or `+local` suffixes; a test checks it.
- Every function in `src/` has type hints.
- A Pyright suppression names the rule and carries a comment explaining why, for example `# pyright: ignore[reportUnknownMemberType]  # torch stub gap`. Suppressions cover one line, never a whole file.
- The same applies to ruff: `# noqa: <code>` with a reason.
- Failures that reach the protocol are mapped to the schema's error codes in `jobs`. Lower modules raise specific exceptions, and `jobs` decides the code.
- Write to stdout only through `rpc`. Everything else logs.
- The Engine writes no bytecode (`sys.dont_write_bytecode`, set first in `__main__`), since it writes only Job outputs and its log. It uses the `.pyc` files already there: `compile-bytecode` in `pyproject.toml` makes every `uv sync` compile them.

## Tests

- Black-box tests through the process and stdio. See `.claude/rules/testing.md`.
- `tests/test_import_boundaries.py` enforces the layering, that only the Task mapping (`jobs/tasks.py`) imports a Task package, and only its `prepare`, where `torch` may be imported, that no Runtime is imported at the top level, what tests may import, generic file and folder names, and that no `__init__.py` defines a function or class. Update its map when adding a module.
- Tests install Packages into a temporary packages folder with `tests/package_folders.py`, which checks each manifest against `protocol/package.schema.json`.
- `uv run pytest` runs the real `RealESRGAN_x4plus` and `realesr-general-x4v3` on ncnn on the CPU, each against a reference output from PyTorch (`tests/references/`), when the ncnn Runtime package and the ncnn weights are built (see above); it skips without them, except in CI, which builds them and sets `MINTMANCER_REQUIRE_DEV_PACKAGES` so that a missing one fails.
- `uv run pytest -m gpu` runs the real `RealESRGAN_x4plus` and `4xNomos8k_span_otf_medium` Models on the GPU and CPU Devices: on PyTorch, and Real-ESRGAN on ncnn with Vulkan against PyTorch on CUDA. It also runs `realesr-general-x4v3` on ncnn with Vulkan, against its reference output and its registered memory per pixel. It checks that PyTorch computes in FP16 on a GPU with fast FP16 only, that its FP16 output matches FP32's, and that a tile that overflows FP16 is run again in FP32. It measures both Models' memory use per pixel on PyTorch in each precision, and Real-ESRGAN's on ncnn on Vulkan and on the CPU (the Engine process's peak commit charge), against their bytes per pixel in the registry, checks that the figures the Engine logs for those Jobs are within 10% of what the tests measure, and checks that the Engine exits cleanly after using Vulkan. It needs PyTorch and the development Packages (see above); its tests skip without them. On Windows the NVIDIA driver lets a process spill past the GPU's memory into system memory instead of failing, so the out-of-memory test caps PyTorch's share with `PYTORCH_CUDA_ALLOC_CONF=per_process_memory_fraction:…`.
