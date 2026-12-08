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

## Layout

Code lives in `lib/src/<module>/`, with modules and import direction as defined in `.claude/rules/architecture.md`: `ui` → `state` → `services` → `engine_client`, plus `l10n` and `theme` for `ui`. Import other App files as `package:mintmancer/...`.

## State

- State management is `flutter_bloc`. Use a **Cubit** by default, and a **Bloc** when the state needs explicit events or transitions. Cubits and Blocs go in `lib/src/state/`.
- `setState` is only for local UI state of one widget, such as a hover highlight or a text field's focus.
- Business logic lives in Cubits, Blocs and `services`. Widgets render state and forward user input.
- Cubits and Blocs receive their `services` through constructors, so tests can pass fakes.

## Text and colors

- Every user-facing string comes from the localization files (`l10n`), in English and Vietnamese.
- Every color comes from the design tokens (`theme`).

## Tests

- Widget tests pump the App with a fake Engine. See `.claude/rules/testing.md`.
- `test/import_boundaries_test.dart` enforces the layering and the no-network and process rules. Update its map when adding a module.
