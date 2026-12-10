# Security and privacy

MintMancer processes the user's images locally and offline. These rules keep it that way.

| Rule | Enforced by |
|---|---|
| The App and the Engine make no network calls. | Engine: `ruff` TID251 bans `socket`, `urllib`, `http.client`, `requests` and `httpx`. Only the developer script `engine/scripts/build_dev_model_package.py`, outside the Engine package, is exempt. App: `import_boundaries_test.dart` bans `package:http`, `HttpClient`, `WebSocket` and sockets in `lib/`. |
| Processes are started with an argument list, never through a shell. The App starts only the Engine; the Engine starts only fixed tools (for example `nvidia-smi`). | Engine: `ruff` S602–S607. App: only `engine_client` may start processes (`import_boundaries_test.dart`). |
| Model weights load with `torch.load(..., weights_only=True)`, and each Model's weights file has a pinned SHA-256 checksum, taken from its Model package's manifest, that is checked before loading. Untrusted data is never unpickled. | `ruff` TID251 bans `pickle`; review for `weights_only`. |
| The Engine writes only to the output path named in `job.run` and to its own log folder, and deletes nothing outside them. It only reads the packages folder. | Review; Engine tests assert that no other files appear and that the packages folder is unchanged. |
| Packages carry files, never code. Every path in a manifest stays inside its Package's folder. | `protocol/package.schema.json` and the Engine's manifest reader reject other paths, and discovery reports a Package whose paths lead out through a link or junction as `invalid_manifest`, reporting none of its paths; Engine tests cover both. |
| Log lines never contain the user's home folder. Paths are logged as the file name only, or with the home folder replaced by `~`, because "Copy diagnostics" shares the log. | Review; the logging tests assert it once logging exists. |
| Secrets never enter the repo. `.env` files are gitignored. | `.gitignore` |
