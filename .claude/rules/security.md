# Security and privacy

MintMancer processes the user's images locally and offline. These rules keep it that way.

| Rule | Enforced by |
|---|---|
| The App and the Engine make no network calls. | Engine: `ruff` TID251 bans `socket`, `urllib`, `http.client`, `requests` and `httpx`. Only the developer scripts `engine/scripts/build_model_packages.py` and `installer/build_payload.py`, outside the Engine package, are exempt (the latter with an inline `noqa`). The ncnn Runtime package leaves out the ncnn wheel's `model_zoo` and `utils` folders, its only code that downloads (`engine/scripts/build_runtime_packages.py`). App: `import_boundaries_test.dart` bans `package:http`, `HttpClient`, `WebSocket` and sockets in `lib/`. |
| Processes are started with an argument list, never through a shell. The App starts only the Engine; the Engine starts only fixed tools: `nvidia-smi`, and the Vulkan probe, which is the Engine's own Python on a fixed module. | Engine: `ruff` S602–S607. App: only `engine_client` may start processes (`import_boundaries_test.dart`). |
| Model weights load with `torch.load(..., weights_only=True)`, and each Model's weights file has a pinned SHA-256 checksum, taken from its Model package's manifest, that is checked before loading. Untrusted data is never unpickled. | `ruff` TID251 bans `pickle`; review for `weights_only`. |
| The Engine writes only to the output path named in `job.run` and to its own log folder, and deletes nothing outside them. It only reads the packages folder. | Review; Engine tests assert that no other files appear and that the packages folder is unchanged. |
| Packages carry files, never code. Every path in a manifest stays inside its Package's folder. | `protocol/package.schema.json` and the Engine's manifest reader reject other paths, and discovery reports a Package whose paths lead out through a link or junction as `invalid_manifest`, reporting none of its paths; Engine tests cover both. |
| Log lines never contain the user's home folder. Paths are logged as the file name only, or with the home folder replaced by `~`, because "Copy diagnostics" shares the log. | Review; the logging tests assert it once logging exists. |
| The Engine loads DLLs only from System32, its Python's own folder and folders added on purpose (`os.add_dll_directory`), never from the working folder or PATH: it calls `SetDefaultDllDirectories` at startup, before any Runtime or Vulkan is loaded. It loads the Vulkan loader as `System32\vulkan-1.dll`, by its full path. | Engine tests plant a DLL in the working folder and on PATH and check that loading it by bare name fails. |
| Secrets never enter the repo. `.env` files are gitignored. | `.gitignore` |
