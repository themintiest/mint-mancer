# Architecture boundaries

## The App ↔ Engine boundary

- The App and the Engine talk only through JSON-RPC 2.0 over the Engine's stdin/stdout, in the shape defined by the protocol JSON Schema, `protocol/protocol.schema.json`. Both sides validate against that one schema in their tests.
- Each message is one line of UTF-8 JSON. `x-protocol-version` in the schema is the protocol version; the App and the Engine each hold it as a constant, tested to match. Change the version only for a change that breaks the other side; new codes don't need one.
- What crosses the boundary: the command line the App starts the Engine with, `python -I -m mintmancer_engine --packages-dir <packages folder>` followed by one `--import-path <folder>` for each import-path folder of the Runtime packages the App chose; JSON-RPC messages; the file paths that a Job names; and the paths of installed Packages' license files in `engine.hello`. Image bytes and shared source code stay on their own side.
- The App starts the Engine's Python in isolated mode (`-I`), in that Python's own folder, and sets no `PYTHON*` variables: the Engine's import path holds its own site-packages and then the `--import-path` folders, which the Engine appends before it imports its own dependencies. It appends only the folders that a Runtime package it discovered as sound lists in its manifest, logs every other folder as refused, and reads no `.pth` file in any of them.
- The App starts the Engine without `VK_ICD_FILENAMES`, `VK_DRIVER_FILES` and `NCNN_VULKAN_DRIVER` in its environment (removed, not set empty), which would make ncnn load a Vulkan driver DLL itself instead of going through the Vulkan loader. Every other variable of the App's own environment reaches the Engine.
- The Catalog and the signatures have their own schema, `protocol/catalog.schema.json`, shared by the publishing script and the App. Neither crosses to the Engine.
- The Package manifest, `package.json`, has its own schema, `protocol/package.schema.json`. Tests validate every manifest they install against it.
- The Engine's stdout carries JSON-RPC messages only. Logging goes to the log file and stderr. (`ruff` rule T201 bans `print`.) At startup `logs` points the process's stdout into the log and hands `rpc` a private copy of the original, so a library or native code that prints can't break the protocol.
- All user-facing text comes from the App. The Engine sends codes and parameters, and the schema lists every code. The App maps each code to a localized message. The one exception is what a Model to download is for, which the signed Catalog says in each language, since a Model can be published after the App.

## Ownership

| Owner | Owns |
|---|---|
| App | the Job queue (and Batches), settings, the working folder, Export, Engine start/restart/kill, installing, verifying and removing Packages and the packages folder, all wording |
| Engine | running one Job at a time, Device detection, discovering installed Packages (read-only) and which Runtimes and Models are usable, the Model cache |

The Engine keeps no state between Jobs other than its Model cache.

## Import direction

Imports point downward only. Each side has a static check that reads the source tree and fails on an import against the arrows, or on a module that isn't in its map. To add a module, add it to the map in the check **and** to this file in the same change.

**Engine** (`engine/tests/test_import_boundaries.py`):

| Module | May import |
|---|---|
| `rpc` (stdio framing, dispatch, schema validation) | `jobs` |
| `jobs` (`job.run` / `job.cancel`, the Task mapping, which Runtimes and Models are usable, the Model cache, which checks a Model's weights checksum before loading it, mapping errors to protocol codes) | `image_upscaling`, `architectures`, `imaging`, `devices`, `packages` |
| `image_upscaling` (one Image Upscaling Job: read, upscale through `ImageUpscaler`, resample to the Target scale, write; owns progress and cancellation; loads its `ImageUpscaler` through the loader that `jobs` hands it, once the image is read) | `architectures`, `imaging` |
| `architectures` (shared by every upscaling Task: the upscaling contracts, their adapters, such as `tiled()`, which logs each image's tiling and peak memory, the registry, every implementation, and the Runtime checks, one usability check per Runtime) | `devices` |
| `imaging` (reading, writing and resampling images, EXIF, ICC, alpha) | nothing |
| `devices` (Device detection: hardware facts with no Runtime's requirements in them, the Vulkan probe, the Engine's own Vulkan instance, free-memory snapshots, readings of the memory the Engine itself uses: its commit charge and its `heapUsage` of a GPU, and what the Engine sets up in Windows for its own process at startup: its DLL search, and the job object that ends its child processes with it) | nothing |
| `packages` (finding installed Packages under `--packages-dir` and reading their manifests, read-only; which `--import-path` folders belong to sound Runtime packages) | nothing |
| `logs` (the rotating log file, stdout and stderr capture, removing the home folder from log lines; set up by `__main__`) | nothing |

- `torch` is imported only in `architectures` and `devices`, and `ncnn` only in `architectures`.
- A Device is the hardware: one GPU, or the CPU. A GPU's id is its Vulkan `deviceUUID`, which for NVIDIA equals the CUDA UUID. `devices` first touches Vulkan in a child process, the probe (the Engine's own Python on a fixed module, with a timeout), once at startup; only after the probe has succeeded does it create a Vulkan instance in the Engine's own process, on the same `System32\vulkan-1.dll`, loaded by its full path. A probe that crashes or hangs means no GPUs, with a reason.
- Each Runtime's check reports whether the Runtime works and which Devices it can use, with a reason for each other one, and which of those it is slow on. A Device is usable when an available Runtime can use it. `rpc` takes the Devices from `jobs`, and `jobs` chooses each Job's Runtime among those that have the Model's weights and can use its Device: in a fixed order for each Device kind (on a GPU PyTorch before ncnn, on the CPU ncnn before PyTorch), with a Runtime that is slow on the Device last. PyTorch is slow on a GPU without fast FP16 (CUDA compute capability below 7.0, or a GeForce GTX 16, whose FP16 gives NaN), where it computes in FP32; on any other GPU it computes in FP16, until a tile there is finite in FP32 only: from then on, until the Engine restarts, it computes in FP32 on that GPU. PyTorch is optional: without it, ncnn is the only Runtime for a GPU.
- No module imports a Runtime (`torch`, `onnxruntime`, `ncnn`, …) at the top level, only inside a function: the Engine starts and runs with no Runtime installed. `test_import_boundaries.py` enforces it.
- A Package carries files (Model weights, a Runtime's installed Python files or executables) and a manifest, never MintMancer code. Every implementation ships in the Engine; installing a Package makes an existing registry entry usable.
- A Runtime is available only when it works (for PyTorch: `torch` imports), never because a Package or a flag says so. A Model is usable only when its Model package is sound, its Runtime is available and the registry has its (Architecture, Runtime) entry. A broken Package is reported in `engine.hello`, never a crash.
- An implementation of the upscaling contract, `ImageUpscaler`, provides `load(model, device)` and `upscale(image, ctx)`. A tile-based one provides only `load(model, device)` and `upscale_tile(tile)` and is registered wrapped in `tiled()`, which owns tiling, overlap and blending, the tile size and the out-of-memory back-off. It fails the Job on a tile whose output holds NaN or infinity; an implementation that clips its output checks for them first. The registry maps (Architecture, Runtime) to an implementation. `jobs` and `image_upscaling` use only `ImageUpscaler` and the registry: they never refer to tiles or to a specific implementation, and the Device reaches implementations as plain data.
- The App chooses each Job's Device. Automatic takes the first usable one that an installed Model can run on, in this order: a discrete GPU, the CPU, any other GPU, since an integrated GPU can be many times slower than the CPU. The type is the one Vulkan reports, which the Engine sends as `gpu_type`, never guessed from the name. The user's choice in Settings goes first, and no fallback picks an integrated GPU while the CPU is usable.
- The App chooses each Job's Model, among those that the Engine says can run on the Job's Device: the one the user chose for the Job's Task, or else its default.

### Tasks

- Every `job.run` names its Task. `jobs` picks the code for a Job from one plain mapping of Task id to implementation, in `jobs/tasks.py`; it does not branch on the Task elsewhere. That mapping is the one file of `jobs` that imports a Task package (`image_upscaling` today), and it imports only the Task's `prepare`. What every Task shares, such as `Cancelled`, lives in `architectures`.
- `jobs` owns the Model cache and hands each Job's Task code a loader for the Job's `ImageUpscaler`. The Task's code calls it at most once, when it is ready to upscale (after reading its input), and never once the Job is cancelled; it never deals with caching or weights. A second call is a programming error: the loader raises `RuntimeError`, and the Job fails as `internal`.
- Adding a Task means a new entry in that mapping, plus new sibling modules in the map above when the Task needs them. `image_upscaling` belongs to the Image Upscaling Task, and `architectures` is shared by the upscaling Tasks; another Task gets its own modules instead of a branch inside them.
- The Engine knows nothing about Workspaces. It deals in Tasks and their Media types only.

**App** (`app/test/import_boundaries_test.dart`). Every folder at the top of `lib/src/` is either a shared module or a Workspace's slice. The shared modules form layers:

```text
ui ──► state ──► services ──► engine_client, package_downloads
ui ──► l10n, theme
```

- `state` holds every shared Cubit and Bloc and their state types, and nothing else. A Workspace's own Cubits and Blocs live in its slice's `state/`.
- `services`, `engine_client` and `package_downloads` are plain Dart, with no Flutter or `flutter_bloc` imports.
- Only `engine_client` starts processes and speaks JSON-RPC.
- `package_downloads` downloads files: a shared, plain-Dart module next to `engine_client`, imported only by `services`, and the App's only exemption from the network ban. It knows nothing about Packages; `services` checks what it fetched.

### Workspaces

The App has one Workspace per Media type. Only the Image Workspace exists today.

```text
lib/src/<workspace>/ui/        one Workspace's screens
lib/src/<workspace>/state/     one Workspace's Cubits and Blocs
lib/src/<workspace>/services/  one Workspace's plain-Dart services
lib/src/ui/shell/              shared shell: navigation rail, Settings, About, shared widgets
lib/src/state/                 shared Cubits and Blocs (for example the Job queue), directly in the folder
lib/src/services/              shared services
```

- A Workspace's slice holds only `ui/`, `state/` and `services/`. Shared `ui` is `ui/shell/`, and shared `state` holds no folders.
- Inside a slice, imports point down as they do in the shared layers. A slice layer may import its own layer, the same Workspace's layer just below it, and these shared modules:

  | From | May import |
  |---|---|
  | `<workspace>/ui` | `<workspace>/state`, `ui/shell`, `state`, `l10n`, `theme` |
  | `<workspace>/state` | `<workspace>/services`, `state`, `services` |
  | `<workspace>/services` | `services`, `engine_client` |

  No layer is skipped: a Workspace's `ui` never imports `services`, its own or the shared ones. `<workspace>/services` is plain Dart, like `services`.
- A Workspace imports only itself and shared code, never another Workspace. Code two Workspaces need goes in `ui/shell`, shared `state` or `services`.
- `lib/main.dart`, the App's entry point, imports shared code and `ui/shell` only, never Workspace code (not even an entry widget).
- Shared code imports no Workspace code, with one exception: `ui/shell` may import a Workspace's **entry widget**, which is the file `<workspace>/ui/<workspace>_workspace.dart` (for example `image/ui/image_workspace.dart`, defining `ImageWorkspace`). It is identified by that path.
- No import cycle runs through the shell. A Workspace file may not import a shell file from which, by following shell imports, Workspace code can be reached (today `app_shell.dart` and `mintmancer_app.dart`). The test follows the chain, and a failure prints it.
- Shared code knows Workspace ids (`WorkspaceId`), never Workspace code. The shell decides which Workspace receives a dropped or picked file, by its file type.
- `import_boundaries_test.dart` enforces this from its `allowedImports` map and `appWorkspaces` list. To add a Workspace, add its name to `appWorkspaces` and to the first line of this section in the same change.

### Colors

- Every color value lives in the palette in `lib/src/theme/design_tokens.dart`, and each color scheme's roles point at palette entries: Material roles in a `ColorScheme`, the rest in the `AppColors` theme extension.
- Widgets read roles only, through `Theme.of(context).colorScheme` and `AppColors.of(context)`.
- `test/color_tokens_check_test.dart` enforces this: outside `lib/src/theme/` it fails on `Color(…)`, `Color.fromARGB`, `Color.fromRGBO`, `Color.from`, `Colors.<name>` and `CupertinoColors.<name>` (`Colors.transparent` is allowed), and on any use of `Palette` or import of `design_tokens.dart`.

## Scope

Create a module when a task needs it, under the names above. The maps list the agreed names, so they can include modules that don't exist yet; that's fine.
