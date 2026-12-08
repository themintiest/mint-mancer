# Architecture boundaries

## The App ↔ Engine boundary

- The App and the Engine talk only through JSON-RPC 2.0 over the Engine's stdin/stdout, in the shape defined by the protocol JSON Schema. Both sides validate against that one schema in their tests.
- What crosses the boundary: JSON-RPC messages, and file paths that a Job names. Image bytes and shared source code stay on their own side.
- The Engine's stdout carries JSON-RPC messages only. Logging goes to the log file and stderr. (`ruff` rule T201 bans `print`.)
- All user-facing text comes from the App. The Engine sends codes and parameters, and the schema lists every code. The App maps each code to a localized message.

## Ownership

| Owner | Owns |
|---|---|
| App | the Job queue (and Batches), settings, the working folder, Export, Engine start/restart/kill, all wording |
| Engine | running one Job at a time, Device detection, the Model cache |

The Engine keeps no state between Jobs other than its Model cache.

## Import direction

Imports point downward only. Each side has a static check that reads the source tree and fails on an import against the arrows, or on a module that isn't in its map. To add a module, add it to the map in the check **and** to this file in the same change.

**Engine** (`engine/tests/test_import_boundaries.py`):

| Module | May import |
|---|---|
| `rpc` (stdio framing, dispatch, schema validation) | `jobs`, `devices` |
| `jobs` (`job.run` / `job.cancel`, mapping errors to protocol codes) | `pipeline`, `imaging`, `devices` |
| `pipeline` (tiling, OOM back-off, progress, cancel checks, resampling) | `architectures`, `imaging` |
| `architectures` (the contract plus each Architecture) | `devices` |
| `imaging` (reading and writing images, EXIF, ICC, alpha) | nothing |
| `devices` (Device detection) | nothing |

- `torch` is imported only in `architectures` and `devices`.
- An Architecture implements only "load a Model onto a Device" and "upscale one tile". Tiling, progress, cancellation and resampling live in `pipeline`.

**App** (`app/test/import_boundaries_test.dart`), modules are folders under `lib/src/`:

```text
ui ──► state ──► services ──► engine_client
ui ──► l10n, theme
```

- `state` holds every Cubit and Bloc, and nothing else.
- `services` and `engine_client` are plain Dart, with no Flutter or `flutter_bloc` imports.
- Only `engine_client` starts processes and speaks JSON-RPC.

## Scope

Create a module when a task needs it, under the names above. The maps list the agreed names, so they can include modules that don't exist yet; that's fine.
