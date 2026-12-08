// Static check of the App's import boundaries (see .claude/rules/architecture.md).
//
// This test reads source files as text; it does not run App code.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Each App module (a folder under lib/src/) and the App modules it may import.
/// Imports point downward only: ui -> state -> services -> engine_client.
/// `state` holds the Cubits and Blocs.
/// `l10n` and `theme` are leaves that only `ui` uses.
/// A module missing from this map fails the check: add it here and to
/// .claude/rules/architecture.md in the same change.
const allowedImports = <String, Set<String>>{
  'ui': {'state', 'l10n', 'theme'},
  'state': {'services'},
  'services': {'engine_client'},
  'engine_client': {},
  'l10n': {},
  'theme': {},
};

/// Modules that must stay plain Dart, with no Flutter imports.
const pureDartModules = {'services', 'engine_client'};

final _importPattern = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);
final _processPattern = RegExp(r'\bProcess\s*\.\s*(start|run|runSync)\b');
final _networkPattern = RegExp(
  r'\b(HttpClient|WebSocket|Socket|RawSocket|HttpServer)\b',
);

List<File> _dartFiles(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) return [];
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();
}

/// `lib/src/state/job_cubit.dart` -> `state`; files outside lib/src/ -> null.
String? _moduleOfPath(String path) {
  final normalized = path.replaceAll(r'\', '/');
  const marker = 'lib/src/';
  final start = normalized.indexOf(marker);
  if (start < 0) return null;
  final rest = normalized.substring(start + marker.length).split('/');
  return rest.length >= 2 ? rest.first : null;
}

/// `package:mintmancer/src/services/x.dart` -> `services`.
String? _moduleOfImport(String uri) {
  const prefix = 'package:mintmancer/src/';
  if (!uri.startsWith(prefix)) return null;
  return uri.substring(prefix.length).split('/').first;
}

Iterable<String> _imports(File file) =>
    _importPattern.allMatches(file.readAsStringSync()).map((m) => m.group(1)!);

void main() {
  final libFiles = _dartFiles('lib');

  test('every App module is in the layer map', () {
    final unknown = {for (final f in libFiles) ?_moduleOfPath(f.path)}
        .where((m) => !allowedImports.containsKey(m));
    expect(
      unknown,
      isEmpty,
      reason: 'Add these to allowedImports and architecture.md',
    );
  });

  test('App modules import only downward', () {
    final violations = <String>[];
    for (final file in libFiles) {
      final owner = _moduleOfPath(file.path);
      if (owner == null) continue;
      for (final uri in _imports(file)) {
        final target = _moduleOfImport(uri);
        if (target == null || target == owner) continue;
        if (!(allowedImports[owner] ?? {}).contains(target)) {
          violations.add('${file.path}: $owner -> $target');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('services and engine_client are plain Dart', () {
    final violations = [
      for (final file in libFiles)
        if (pureDartModules.contains(_moduleOfPath(file.path)))
          for (final uri in _imports(file))
            if (uri.startsWith('package:flutter/') ||
                uri.startsWith('package:flutter_bloc/'))
              '${file.path}: $uri',
    ];
    expect(violations, isEmpty);
  });

  test('only engine_client starts processes', () {
    final violations = [
      for (final file in libFiles)
        if (_moduleOfPath(file.path) != 'engine_client' &&
            _processPattern.hasMatch(file.readAsStringSync()))
          file.path,
    ];
    expect(violations, isEmpty);
  });

  test('the App makes no network calls', () {
    final violations = [
      for (final file in libFiles)
        if (_imports(
              file,
            ).any((u) => u.startsWith('package:http/') || u == 'dart:html') ||
            _networkPattern.hasMatch(file.readAsStringSync()))
          file.path,
    ];
    expect(violations, isEmpty);
  });
}
