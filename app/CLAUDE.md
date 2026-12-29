# App (Flutter)

Windows desktop App. Use Flutter **3.47.0**, the version CI is pinned to; `pubspec.lock` is valid only for that version.

## Checks

Run all of these before pushing (CI runs the same):

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed .   # check; `dart format .` to fix
flutter analyze                                      # lint; any issue fails CI
flutter test
```

## Running

The App starts the Engine as `python -I -m mintmancer_engine --packages-dir <packages folder>`, followed by one `--import-path <folder>` for each import-path folder of the Runtime packages it chose, in the folder that holds that Python. In a debug build the Python is the one named by `MINTMANCER_ENGINE_PYTHON` and the packages folder the one named by `MINTMANCER_PACKAGES_DIR`, each when it is set. Otherwise the App uses `engine/python/python.exe` next to its executable and `%LOCALAPPDATA%\MintMancer\packages\`. A release build always uses those two and ignores both variables.

The default packages folder has no fallback: when `%LOCALAPPDATA%` is missing, empty or not an absolute path, the App doesn't start the Engine, and the start error names `LOCALAPPDATA`. The App's other folders (the settings file, the working folder and the Engine's log that diagnostics read) fall back to `MintMancer` in the temporary folder when `%LOCALAPPDATA%` is missing, empty or not an absolute path, as the Engine's log does.

`-I` keeps the working directory, the user's own site-packages and every inherited `PYTHON*` variable away from the Engine, and the App sets no `PYTHONPATH`. The App also removes `VK_ICD_FILENAMES`, `VK_DRIVER_FILES` and `NCNN_VULKAN_DRIVER` from the Engine's environment, since they make ncnn load a Vulkan driver DLL itself, bypassing the Vulkan loader; all other variables of the App's environment still reach it. The dev venv's Python still finds `mintmancer_engine` under `-I` through the venv's own `.pth` files.

The App reads the installed Runtime packages' manifests in the packages folder and passes their `runtime.import_paths` folders as `--import-path` arguments, in order of Package id. The Engine adds them after its own site-packages, without reading their `.pth` files, and only those that a Runtime package it finds sound lists: it leaves out and logs any other folder, such as one of a Package that leads out of the packages folder through a link or junction. Of several versions of one Runtime package, only the newest one whose manifest the App can read is used. If the Engine finds that version unsound (for example incompatible with it, or with missing files), it refuses its folders and the Runtime is unavailable: no older version is tried. A Package with an import path that breaks the `RelativePath` rule of `protocol/package.schema.json`, or that holds a control character, is skipped, as is an unreadable or malformed manifest, or a runtime with both `import_paths` and `executable`.

For development, run `uv sync --group torch-cuda` in `engine/` so that the Engine has PyTorch, and build the development Model packages into `engine/.dev-packages/` with `scripts/build_model_packages.py` (see "Runtimes and Models in development" in `engine/CLAUDE.md`). Then set both variables once for your user and restart your IDE or terminal so that it sees them:

```bat
setx MINTMANCER_ENGINE_PYTHON "<repo>\engine\.venv\Scripts\python.exe"
setx MINTMANCER_PACKAGES_DIR "<repo>\engine\.dev-packages"
```

A plain `uv sync` gives an Engine without PyTorch, and the App then reports that no upscaling Model is usable.

### Downloading Models

The Models page downloads Packages listed in the signed Catalog (`services/catalog_source.dart` has its address, `services/trusted_keys.dart` the public keys the App trusts). It does so only in an App that trusts at least one key. A debug build uses another Catalog when `MINTMANCER_CATALOG_URL` (an HTTPS address) and `MINTMANCER_CATALOG_KEY` (the public key that signs it, in base64) are both set, with `MINTMANCER_CATALOG_CERTIFICATE`, a PEM file, for a server whose certificate no authority signed. A release build ignores all three. How Packages are signed and published is in "Publishing Packages" in `engine/CLAUDE.md`.

A Package is downloaded and unpacked in `mintmancer-downloads`, beside the packages folder (or the folder it leads to, when it is a link), where each running copy of the App has its own locked part, as in the working folder (`services/session_folder.dart`). It then moves into the packages folder in one rename while the Engine is stopped (`EngineSupervisor.withEngineStopped`); a version that is installed already has its files replaced in place instead. Older versions of it are deleted then, unless another copy of the App runs, whose Engine may still use them: they stay until the next update. A newer version, which the Models page offers to replace with the listed one, is always deleted.

The shared run configuration `.run/MintMancer.run.xml` sets no environment variables: IntelliJ's Flutter run configurations pass `$PROJECT_DIR$` through unexpanded.

**Copy diagnostics** says which Python and packages folder the App started the Engine with, where each came from, and which Runtime packages it put on the import path or skipped, and why. When the Engine fails to start, it adds the start error or exit code and the start of the Engine's stderr. Once it has started, it lists the Devices, Runtimes, Models and installed Packages the Engine reported, with their reason codes. Its "App events" section is the session's record, kept in memory by `EngineSupervisor`, of the switch to the CPU after repeated GPU crashes and of each Engine the App ended because a cancelled Job didn't stop. Each event gives its time in UTC, the Job id and the Device's id and name, never a file path. The record keeps the last 50 events and says how many earlier ones it dropped.

## Layout

Code lives in `lib/src/<module>/`, with modules and import direction as defined in `.claude/rules/architecture.md`. The shared modules form layers, `ui` → `state` → `services` → `engine_client` and `package_downloads`, plus `l10n` and `theme` for `ui`. Each Workspace is a slice, `lib/src/<workspace>/{ui,state,services}`, with the same layers inside it. Import other App files as `package:mintmancer/...`. File names and where state types go (`<name>_state.dart`) are in `.claude/rules/code-organization.md`.

### Workspaces

Screens are grouped into one Workspace per Media type, reached from the navigation rail. See "Workspaces" in `.claude/rules/architecture.md` for the rules.

- `lib/src/<workspace>/ui/`: a Workspace's screens. Its entry widget, `<Workspace>Workspace` in `<workspace>_workspace.dart`, is the only file the shell imports.
- `lib/src/<workspace>/state/`: a Workspace's Cubits and Blocs.
- `lib/src/<workspace>/services/`: a Workspace's own plain-Dart services, such as the Image Workspace's image facts and regions.
- `lib/src/ui/shell/`: the rail, Settings, About and widgets shared by Workspaces. Shared Cubits and Blocs, such as the Job queue, sit directly in `lib/src/state/`, and shared services in `lib/src/services/`.

To add a Workspace (for example `video`):

1. Add its name to `appWorkspaces` in `test/import_boundaries_test.dart` and to the Workspaces section of `.claude/rules/architecture.md`.
2. Create `lib/src/<workspace>/ui/<workspace>_workspace.dart` with the entry widget, and `lib/src/<workspace>/state/` and `lib/src/<workspace>/services/` as it needs them.
3. Add it to the rail in `ui/shell`, with its label in `l10n`.
4. Move anything it shares with another Workspace into `ui/shell`, shared `state` or `services`; never import the other Workspace.

## State

- State management is `flutter_bloc`. Use a **Cubit** by default, and a **Bloc** when the state needs explicit events or transitions. Cubits and Blocs go in `lib/src/state/`, or in `lib/src/<workspace>/state/` when only one Workspace uses them.
- `setState` is only for local UI state of one widget, such as a hover highlight or a text field's focus.
- Business logic lives in Cubits, Blocs and `services`. Widgets render state and forward user input.
- Cubits and Blocs receive their `services` through constructors, so tests can pass fakes.
- The Device chosen in Settings is saved as a `SavedDevice` (`services/settings_service.dart`): a GPU with its PCI vendor id, device id and name, any other Device by its id alone. A GPU's id can change, so `savedDevice` (`services/device_choice.dart`) falls back to the only GPU with the same vendor id, device id and name. When no Device matches, or several identical GPUs do, the App chooses automatically and the Device card says so.
- The Model chosen for each Task is saved by its id (`Settings.models`). `chooseModel` (`services/model_choice.dart`) takes only Models that run on the Device Jobs use (`devices` in `engine.hello`) and falls back to `RealESRGAN_x4plus`, then to the first usable Model, and the choice (`ui/shell/model_setting.dart`, which any Workspace can show for its Task) says so when the saved one can't be used. A Model's name and hint are in `ui/shell/model_names.dart`.
- Automatic (`chooseDevice` in `services/device_choice.dart`) prefers a discrete GPU, then the CPU, then any other GPU, among those that an installed Model can run on. A Job can run on the CPU for that Job only (`JobSpec.onCpu`): the error card offers it when a Job ran out of memory on a GPU.

## Text and colors

- Every user-facing string comes from the localization files (`l10n`), in English and Vietnamese. Add it to `lib/src/l10n/app_en.arb` (the template, with a `description`) and to `app_vi.arb`; `test/l10n_test.dart` fails on a key missing from either. `flutter pub get` generates `AppLocalizations` into `lib/src/l10n/generated/`, which is not committed.
- Add each new screen or state to `test/vietnamese_layout_test.dart`, which renders it in Vietnamese at the minimum window size and fails on overflow.
- Every color comes from the design tokens (`theme`): widgets read `Theme.of(context).colorScheme` and `AppColors.of(context)`, never the palette or a color value. See "Colors" in `.claude/rules/architecture.md`.
- Text uses the bundled font, Be Vietnam Pro (`assets/fonts/`), which covers Vietnamese.
- Readable text is selectable by default: the shell wraps each page in a `SelectionArea`, except the Image Workspace, which wraps its canvas and its side panel each in their own (its toasts sit over the canvas, outside both). Use plain `Text`, never `SelectableText`. Controls are excluded: the theme covers filled, text, elevated, outlined, icon and menu buttons; wrap any other control with a text label (`DropdownButton`, `SegmentedButton`, a tappable `ListTile`, `Chip` or `InkWell`) in `SelectionContainer.disabled`. Open dialogs with `showAppDialog` (`ui/shell/dialogs.dart`), and give a pane that sits beside another its own `SelectionArea`, as the Image Workspace's side panel has. The one exception is Flutter's third-party licenses page (`showLicensePage`), whose text isn't selectable: wrapping it would make its clickable package list selectable too.
- About's Third-party licenses page (`ui/shell/licenses.dart`) lists Flutter's packages, the bundled notices in `assets/licenses/`, the notices for everything the bundled Python ships, and each installed Package's license files, and each of its Models' under the Model's id, which the App reads when the page opens: the files `engine.hello` names when the Engine is ready, or else those that the manifests in the packages folder it last started the Engine with name (known from the moment the Engine's process starts), read with the same manifest reader (`services/package_manifests.dart`) as the Runtime packages' import paths. There a license file must follow the schema's `RelativePath` rule and, once links and junctions are followed, still lie inside its Package's folder. Every installed Package is listed: one whose manifest or license file can't be read shows "License file unavailable." The bundled Python's notices come from `third-party-notices.json` in the folder of the Python the App last started the Engine with, which the installer's payload build generates (`installer/python_notices.py`); when it can't be read, as for a development Python, the page lists Python as unavailable. Bundle a notice in `assets/licenses/` only for software the installer ships outside Packages and outside the bundled Python: a Package carries its own license. Load the page's assets with `cache: false`: the asset bundle keeps each string's future for the whole process, and one started under a widget test's fake clock can hang the next test that opens the page.

## Tests

- Widget tests pump the App with a fake Engine. See `.claude/rules/testing.md`.
- The Engine's lifecycle is tested at `EngineSupervisor`'s interface (`test/engine_supervisor_test.dart`), against the same fake Engine on real time with short `EngineTimings`. See "Seam 3" in `.claude/rules/testing.md`.
- `test/import_boundaries_test.dart` enforces the layering, the Workspace slices and their boundaries, that `lib/main.dart` imports no Workspace code, that no import cycle runs through the shell, generic file and folder names, and the network and process rules. Update its map when adding a module and `appWorkspaces` when adding a Workspace.
