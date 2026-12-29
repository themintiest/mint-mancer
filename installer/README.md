# MintMancer Installer

Builds the single offline Windows installer. It bundles the App, a standalone Python with the Engine and its dependencies, and pre-installs the ncnn Runtime package (Vulkan) and the default Model package, so users don't need to install anything else. PyTorch is not bundled: it is an optional Runtime package. Each Package carries its own license, which About lists. The notices for everything the bundled Python ships are generated with it, into its folder, and About reads them from there; the App bundles notices only for the rest of what ships outside Packages.

## What it installs

| From | To |
|---|---|
| the App's release build, `app/build/windows/x64/runner/Release/` | `%LOCALAPPDATA%\Programs\MintMancer\` |
| `build/payload/app/`: the Visual C++ runtime DLLs the App imports, `msvcp140.dll`, `vcruntime140.dll` and `vcruntime140_1.dll` | `%LOCALAPPDATA%\Programs\MintMancer\`, next to `mintmancer.exe` |
| `build/payload/python/`: CPython 3.13 from python-build-standalone, with the Engine and its locked dependencies, and `third-party-notices.json`, the notices for all of it | `%LOCALAPPDATA%\Programs\MintMancer\engine\python\` |
| `build/payload/packages/`: the ncnn Runtime package and the `realesrgan-x4plus` Model package with its ncnn weights only | `%LOCALAPPDATA%\MintMancer\packages\` |

It installs per-user, with no admin prompt, and shows its screens in English or Vietnamese (`languages/Vietnamese.isl`, Inno Setup's unofficial translation). Setup and Uninstall wait while the App is open: the App holds the mutex `MintMancer.App` that `AppMutex` names. Uninstalling removes `packages\`, `installing\`, `downloads\`, `logs\`, `work\` and `catalog-accepted.json` under `%LOCALAPPDATA%\MintMancer\`, and keeps the settings file.

Setup's icon is the App's, `app/windows/runner/resources/app_icon.ico`. The wizard's pictures are in `images/`: `wizard-small-*.png`, the App icon with a transparent margin, on the top right of its pages, and `wizard-large-*.png`, the logo on the icon's dark green, on the last page. Each comes in four widths, for display scales of 100%, 150%, 200% and 250%, and Setup picks the one that fits. They are drawn from `app/assets/logo/mintmancer-app-icon.svg`: when that changes, draw them again at the same sizes.

Setup's license page asks the user to accept terms for Microsoft's Visual C++ runtime files, since Microsoft requires end users to agree to terms that protect them. The texts are `terms/vc-runtime-english.txt` and `terms/vc-runtime-vietnamese.txt` (UTF-8 with a byte order mark), and the English one is the reference: change both together. The page covers those files only. MintMancer's own license, the GPL, needs no acceptance, and the page says that it leaves the user's rights under the GPL as they are. **Silent installs (`/SILENT` or `/VERYSILENT`) skip the page.** Microsoft's notice stays on About's Third-party licenses page, the only place where a silently installed copy shows the terms.

The files' names on the page and in `LICENSE-ADDITIONAL-PERMISSION.md` must cover what ships: `build_payload.py` fails on a Visual C++ runtime DLL anywhere in the payload, Packages included, that one of these texts doesn't name.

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

Before a local build, delete `app/build/flutter_assets/kernel_blob.bin` if it exists. A debug run leaves it there, and Flutter copies it into the release build, which makes the installer about 10 MB larger. CI builds from a clean checkout.

`build_payload.py` downloads Python with a pinned SHA-256, installs the Engine and the dependencies `engine/uv.lock` pins into it, and builds the Packages with `engine/scripts/build_runtime_packages.py` and `engine/scripts/build_model_packages.py --runtimes ncnn`. It precompiles Python, its site-packages and the ncnn Runtime package's Python files with `compileall --invalidation-mode unchecked-hash`, since the Engine never writes bytecode, and adds the ncnn Runtime package's `.pyc` files to its manifest with their SHA-256. It leaves out of Python what the Engine never uses, TLS and SQLite included (`_ssl`, `_hashlib`, `_sqlite3` and OpenSSL's and SQLite's DLLs; `hashlib` falls back to CPython's built-in hashes). Then it starts the built Engine on the built Packages and upscales a small image on the CPU, and fails if that doesn't work or if the built Python can't hash without OpenSSL.

`python_notices.py`, which it calls last, writes `third-party-notices.json` into the bundled Python's folder: About's notices for everything that Python ships. It generates them from the built payload: Python's notice from the license file of the Python build that ships and CPython's acknowledgements of the software incorporated into it; one for each library linked into a binary of Python's own (bzip2, Expat, libffi, mpdecimal, XZ Utils and zlib today), from the `licenses` folder of python-build-standalone's full build of the same release, downloaded with a pinned SHA-256 for that folder only; and one for each installed distribution, from the license files its METADATA names, which for numpy and Pillow hold the licenses of the native libraries their wheels bundle. It fails the build when a binary or a distribution has no notice: a binary of Python's own that its `PYTHON_BINARIES` table doesn't name (find what the binary links before adding it there), a binary in site-packages that no distribution's RECORD owns, a DLL that delvewheel bundled into a wheel's `<name>.libs` folder that no `Files:` line of the wheel's license files names (the Visual C++ runtime's excepted), or a distribution that names no license file (the Engine excepted: the App's own license covers it). The Visual C++ runtime gets no notice there: the App's notice for it covers every copy.

`vc_runtime.py`, which it calls after the Engine check, copies the Visual C++ runtime DLLs the App imports from the redistributable folder of the newest Visual Studio with the C++ tools, the one the App's release build uses, and logs that Visual Studio's version and the runtime's. These DLLs are copied on every build and never committed. It fails when that runtime is older than the toolset that linked the App's `mintmancer.exe`, which happens when Flutter built the App with another Visual Studio, so the App's release build must come first. It also fails when that Visual Studio isn't 2026, because the App's notice, `app/assets/licenses/Microsoft-VC-Redist.txt`, holds Visual Studio 2026's license terms: for another version, replace the terms in the notice first. It also fails unless the notice names exactly the Visual C++ runtime DLLs that ship outside Packages, the App's and the bundled Python's, by their names without delvewheel's `-<hash>` suffix. The ncnn Runtime package carries the same notice as its license file, so About lists the runtime once. `--downloads <folder>` keeps its downloads for the next run (by default `build/downloads/`).

The installer is written to `dist/MintMancer-Setup.exe`, unsigned. CI builds it the same way in the `installer` job and uploads it, with its SHA-256 checksum in `MintMancer-Setup.exe.sha256`, as the `MintMancer-Setup` artifact, and fails when it is larger than the size budget set there (100,000,000 bytes; the first build was 68,327,901). The budget is raised only by a decision.

## Releasing

Pushing a version tag, `v` and the App's version, runs `.github/workflows/release.yml`. It checks that the tag matches `app/pubspec.yaml`, runs all of CI on the tagged commit, the installer's build and its size budget included, and then creates a **draft** GitHub release with that build's `MintMancer-Setup.exe` and `MintMancer-Setup.exe.sha256`. `draft_release.py` does the tag check and the draft, and fills the version and the installer's SHA-256 into `release-notes.md`, the template of the release notes. Nothing is public until a maintainer publishes the draft.

1. Set the version in a pull request, and merge it: `version` in `app/pubspec.yaml` (three numbers, and a build number after `+`, which the tag leaves out), `appVersion` in `app/lib/src/services/diagnostics_service.dart`, and the old version wherever the App's tests expect it (`git grep -nE "ersion:? 1\.2\.2" app/test`, with the old version; one of them expects it to be absent, so it passes with a stale version too). Update `release-notes.md` there too, if what it says has changed.
2. When CI has passed on `main`, tag that commit and push the tag:

   ```sh
   git switch main
   git pull
   git tag v1.2.3
   git push origin v1.2.3
   ```

3. When the Release workflow has finished, open the draft on the repository's Releases page. Download its installer, check it as the notes describe, and test it. Resolve every **TODO** in the notes: the screenshot of the SmartScreen window (drag the image into the editor) and "Tested on".
4. Publish the draft as the latest release, not as a pre-release: the Download link in the root `README.md`, the only place it is defined, leads to the latest release.

The workflow never touches a release that exists, and drafts nothing when the tag has moved to another commit since the run started. If the tag already has a draft, delete the draft and run the failed job again; the notes you edited are deleted with it. If the workflow fails on something the code must fix, delete the draft if there is one, delete the tag (`git push --delete origin v1.2.3` and `git tag -d v1.2.3`), and tag the fixed commit. Once a release is published, never move or reuse its tag: release a new version.

## Checks

The installer's scripts are checked with the Engine's `ruff` settings, from `engine/`:

```sh
uv run ruff format --check --config pyproject.toml ../installer
uv run ruff check --config pyproject.toml ../installer
```
