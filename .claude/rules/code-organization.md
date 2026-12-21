# Code organization

How code is laid out in files, on both sides. Where modules sit and what they may import is in `architecture.md`.

1. **A file's or folder's name says what is in it.** No generic names: `utils`, `helpers`, `common`, `misc`, `manager`, `core` or `feature(s)`, alone or as a word of a longer name (`job_manager.dart`, `core/`). This holds for every folder on a file's path as well as for the file itself.
2. **One main concept per file.** Passing about 300 lines is a signal to split by responsibility. This is a review guideline, not a check.
3. **Engine: `__init__.py` only lists the module's public names.** It holds imports, `__all__` and a docstring, with no function or class definitions. The code lives in files named for what they contain, for example `devices/detection.py`.
4. **App: a Cubit's state types live in `<name>_state.dart` next to `<name>_cubit.dart`** when the state has more than one class, in shared `state/` and in a Workspace's `state/` alike. Protocol data types live in `services/protocol_types.dart`.
5. **No abstraction with a single user.** Add an interface, base class or layer when a second user needs it.

| Rule | Enforced by |
|---|---|
| 1 | Engine: `tests/test_import_boundaries.py` (file and folder names). App: `test/import_boundaries_test.dart` (file and folder names). |
| 3 | Engine: `tests/test_import_boundaries.py`. |
| 2, 4, 5 | Review. |
