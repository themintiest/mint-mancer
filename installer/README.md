# MintMancer Installer

Builds the single offline Windows installer. It bundles the App, a standalone Python with the Engine and its dependencies, and pre-installs the ncnn Runtime package (Vulkan) and the default Model package, so users don't need to install anything else. PyTorch is not bundled: it is an optional Runtime package. Each Package carries its own license, which About lists; the App bundles notices only for what ships outside Packages.

## What it installs

| From | To |
|---|---|
| the App's release build, `app/build/windows/x64/runner/Release/` | `%LOCALAPPDATA%\Programs\MintMancer\` |
| `build/payload/app/`: the Visual C++ runtime DLLs the App imports, `msvcp140.dll`, `vcruntime140.dll` and `vcruntime140_1.dll` | `%LOCALAPPDATA%\Programs\MintMancer\`, next to `mintmancer.exe` |
| `build/payload/python/`: CPython 3.13 from python-build-standalone, with the Engine and its locked dependencies | `%LOCALAPPDATA%\Programs\MintMancer\engine\python\` |
| `build/payload/packages/`: the ncnn Runtime package and the `realesrgan-x4plus` Model package with its ncnn weights only | `%LOCALAPPDATA%\MintMancer\packages\` |

It installs per-user, with no admin prompt, and shows its screens in English or Vietnamese (`languages/Vietnamese.isl`, Inno Setup's unofficial translation). Setup and Uninstall wait while the App is open: the App holds the mutex `MintMancer.App` that `AppMutex` names. Uninstalling removes `packages\`, `installing\`, `downloads\`, `logs\` and `work\` under `%LOCALAPPDATA%\MintMancer\`, and keeps the settings file.

## Building

On Windows, with Flutter, uv, Visual Studio 2026 with the C++ tools (any edition, Build Tools included) and Inno Setup 6.5.2 or newer (CI uses 6.7.4):

```sh
cd app
flutter build windows --release
cd ../engine
uv sync --locked
uv run python ../installer/build_payload.py
cd ..
iscc installer/MintMancer.iss
```

`build_payload.py` downloads Python with a pinned SHA-256, installs the Engine and the dependencies `engine/uv.lock` pins into it, and builds the Packages with `engine/scripts/build_runtime_packages.py` and `engine/scripts/build_model_packages.py --runtimes ncnn`. It precompiles Python, its site-packages and the ncnn Runtime package's Python files with `compileall --invalidation-mode unchecked-hash`, since the Engine never writes bytecode, and adds the ncnn Runtime package's `.pyc` files to its manifest with their SHA-256. Then it starts the built Engine on the built Packages and upscales a small image on the CPU, and fails if that doesn't work.

`vc_runtime.py`, which it calls last, copies the Visual C++ runtime DLLs the App imports from the redistributable folder of the newest Visual Studio with the C++ tools, the one the App's release build uses, and logs that Visual Studio's version and the runtime's. These DLLs are copied on every build and never committed. It fails when that runtime is older than the toolset that linked the App's `mintmancer.exe`, which happens when Flutter built the App with another Visual Studio, so the App's release build must come first. It also fails when that Visual Studio isn't 2026, because the App's notice, `app/assets/licenses/Microsoft-VC-Redist.txt`, holds Visual Studio 2026's license terms: for another version, replace the terms in the notice first. It also fails unless the notice names exactly the Visual C++ runtime DLLs that ship outside Packages, the App's and the bundled Python's, by their names without delvewheel's `-<hash>` suffix. The ncnn Runtime package carries the same notice as its license file, so About lists the runtime once. `--downloads <folder>` keeps its downloads for the next run (by default `build/downloads/`).

The installer is written to `dist/MintMancer-Setup.exe`, unsigned. CI builds it the same way in the `installer` job and uploads it, with its SHA-256 checksum in `MintMancer-Setup.exe.sha256`, as the `MintMancer-Setup` artifact, and fails when it is larger than the size budget set there (100,000,000 bytes; the first build was 68,327,901). The budget is raised only by a decision.

## Checks

The payload script is checked with the Engine's `ruff` settings, from `engine/`:

```sh
uv run ruff format --check --config pyproject.toml ../installer
uv run ruff check --config pyproject.toml ../installer
```
