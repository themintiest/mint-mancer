// Static checks of the App's source: import boundaries (see
// .claude/rules/architecture.md) and file names (see
// .claude/rules/code-organization.md).
//
// These tests read source files as text; they do not run App code.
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

/// The Workspaces, one per Media type. Each has a folder in `ui/` and may have
/// one in `state/`. A folder in `ui/` or `state/` that is neither a Workspace
/// nor `ui/shell` fails the check: add a new Workspace here and to
/// .claude/rules/architecture.md in the same change.
const appWorkspaces = {'image'};

/// The shared shell (navigation rail, Settings, About) in `ui/`.
const shellFolder = 'shell';

/// The one file of a Workspace that the shell may import: the file that
/// defines the Workspace's entry widget, `ui/<workspace>/<workspace>_workspace.dart`.
String workspaceEntryFile(String workspace) =>
    'ui/$workspace/${workspace}_workspace.dart';

/// Generic words that say nothing about what a file holds: none may be a word
/// of a file name.
const bannedNameWords = {
  'util',
  'utils',
  'helper',
  'helpers',
  'common',
  'misc',
  'manager',
};

/// The files whose names contain a generic word, such as `helpers.dart` or
/// `job_manager.dart`.
List<String> bannedFileNames(Iterable<String> paths) => [
  for (final path in paths)
    if (_nameWords(path).any(bannedNameWords.contains)) path,
];

Set<String> _nameWords(String path) {
  final name = path.replaceAll(r'\', '/').split('/').last;
  return name
      .replaceAll(RegExp(r'\.dart$'), '')
      .toLowerCase()
      .split('_')
      .toSet();
}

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

/// `lib/src/ui/image/x.dart` -> `ui/image/x.dart`; files outside lib/src/ -> null.
String? _srcPathOfFile(String path) {
  final normalized = path.replaceAll(r'\', '/');
  const marker = 'lib/src/';
  final start = normalized.indexOf(marker);
  return start < 0 ? null : normalized.substring(start + marker.length);
}

/// `package:mintmancer/src/ui/image/x.dart` -> `ui/image/x.dart`.
String? _srcPathOfImport(String uri) {
  const prefix = 'package:mintmancer/src/';
  return uri.startsWith(prefix) ? uri.substring(prefix.length) : null;
}

/// `ui/image/x.dart` or `state/image/y.dart` -> `image`; shared code -> null.
String? _workspaceOf(String srcPath, Set<String> workspaces) {
  final parts = srcPath.split('/');
  if (parts.length < 3 || !{'ui', 'state'}.contains(parts[0])) return null;
  return workspaces.contains(parts[1]) ? parts[1] : null;
}

/// Files in `ui/` and `state/` that sit outside the agreed folders.
/// Takes paths relative to lib/src/.
List<String> workspaceLayoutViolations(
  Iterable<String> srcPaths, {
  Set<String> workspaces = appWorkspaces,
}) => [
  for (final path in srcPaths)
    if (_layoutProblem(path, workspaces) case final problem?) '$path: $problem',
];

String? _layoutProblem(String srcPath, Set<String> workspaces) {
  final parts = srcPath.split('/');
  switch (parts[0]) {
    case 'ui':
      if (parts.length < 3) {
        return 'ui files live in ui/$shellFolder/ or a Workspace folder';
      }
      if (parts[1] != shellFolder && !workspaces.contains(parts[1])) {
        return "'${parts[1]}' is not ui/$shellFolder/ or a Workspace "
            '(add new Workspaces to `appWorkspaces`)';
      }
    case 'state':
      if (parts.length >= 3 && !workspaces.contains(parts[1])) {
        return "'${parts[1]}' is not a Workspace; shared Cubits and Blocs "
            'sit directly in state/';
      }
  }
  return null;
}

/// Imports that cross a Workspace boundary. Takes each file's path relative to
/// lib/src/ and the URIs it imports.
///
/// - A Workspace never imports another Workspace's `ui` or `state` code.
/// - Shared code imports no Workspace code, except that `ui/shell` may import
///   a Workspace's entry widget file.
List<String> workspaceImportViolations(
  Map<String, Iterable<String>> importsBySrcPath, {
  Set<String> workspaces = appWorkspaces,
}) => [
  for (final MapEntry(key: path, value: uris) in importsBySrcPath.entries)
    for (final uri in uris)
      if (_workspaceImportProblem(path, uri, workspaces) case final problem?)
        '$path -> $uri: $problem',
];

String? _workspaceImportProblem(
  String ownerPath,
  String uri,
  Set<String> workspaces,
) {
  final targetPath = _srcPathOfImport(uri);
  if (targetPath == null) return null;
  final target = _workspaceOf(targetPath, workspaces);
  if (target == null) return null;
  final owner = _workspaceOf(ownerPath, workspaces);
  if (owner == target) return null;
  if (owner != null) {
    return "the '$owner' Workspace imports the '$target' Workspace; "
        'move shared code to ui/$shellFolder/ or services';
  }
  final inShell = ownerPath.startsWith('ui/$shellFolder/');
  if (inShell && targetPath == workspaceEntryFile(target)) return null;
  return inShell
      ? 'ui/$shellFolder may import only ${workspaceEntryFile(target)}'
      : "shared code imports the '$target' Workspace";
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

  test('ui and state folders are the shell or a Workspace', () {
    expect(
      workspaceLayoutViolations([
        for (final f in libFiles) ?_srcPathOfFile(f.path),
      ]),
      isEmpty,
    );
  });

  test('Workspaces stay apart', () {
    expect(
      workspaceImportViolations({
        for (final f in libFiles) ?_srcPathOfFile(f.path): _imports(f),
      }),
      isEmpty,
    );
  });

  group('the Workspace check', () {
    // Planted layouts, as paths relative to lib/src/. They exist only in this
    // test; `video` stands in for a second Workspace.
    const planted = {'image', 'video'};
    const image = 'package:mintmancer/src/ui/image/image_workspace.dart';
    const imagePanel = 'package:mintmancer/src/ui/image/upscale_panel.dart';
    const imageCubit = 'package:mintmancer/src/state/image/upscale_cubit.dart';

    List<String> check(Map<String, List<String>> files) =>
        workspaceImportViolations(files, workspaces: planted);

    test('passes a correct layout', () {
      expect(
        check({
          'ui/shell/app_shell.dart': [
            image,
            'package:mintmancer/src/ui/video/video_workspace.dart',
            'package:mintmancer/src/state/job_queue_cubit.dart',
          ],
          'ui/image/image_workspace.dart': [
            imagePanel,
            imageCubit,
            'package:mintmancer/src/ui/shell/section_header.dart',
            'package:mintmancer/src/state/job_queue_cubit.dart',
            'package:mintmancer/src/l10n/strings.dart',
          ],
          'state/image/upscale_cubit.dart': [
            'package:mintmancer/src/services/job_queue.dart',
          ],
        }),
        isEmpty,
      );
    });

    test('fails a cross-Workspace import in ui', () {
      expect(
        check({
          'ui/video/video_workspace.dart': [image],
        }),
        hasLength(1),
      );
    });

    test('fails a cross-Workspace import in state', () {
      expect(
        check({
          'state/video/frames_cubit.dart': [imageCubit],
        }),
        hasLength(1),
      );
    });

    test("fails a Workspace's ui importing another Workspace's state", () {
      expect(
        check({
          'ui/video/video_workspace.dart': [imageCubit],
        }),
        hasLength(1),
      );
    });

    test('fails the shell importing past the entry widget', () {
      expect(
        check({
          'ui/shell/app_shell.dart': [imagePanel],
        }),
        hasLength(1),
      );
    });

    test('fails shared code importing a Workspace', () {
      expect(
        check({
          'state/job_queue_cubit.dart': [imageCubit],
          'ui/shell/settings/settings_page.dart': [imageCubit],
        }),
        hasLength(2),
      );
    });

    test('fails files outside the shell and the Workspace folders', () {
      expect(
        workspaceLayoutViolations([
          'ui/home.dart',
          'ui/settings/settings_page.dart',
          'state/shared/job_queue_cubit.dart',
        ], workspaces: planted),
        hasLength(3),
      );
    });

    test('passes files in the shell and the Workspace folders', () {
      expect(
        workspaceLayoutViolations([
          'ui/shell/app_shell.dart',
          'ui/shell/settings/settings_page.dart',
          'ui/image/image_workspace.dart',
          'state/image/upscale_cubit.dart',
          'state/video/frames_cubit.dart',
          'state/job_queue_cubit.dart',
        ], workspaces: planted),
        isEmpty,
      );
    });
  });

  test('no file has a generic name', () {
    expect(
      bannedFileNames([...libFiles, ..._dartFiles('test')].map((f) => f.path)),
      isEmpty,
      reason: 'Name files for what they contain',
    );
  });

  test('the name check fails generic names', () {
    const planted = [
      'lib/src/ui/shell/helpers.dart',
      r'lib\src\services\utils.dart',
      'lib/src/state/job_manager.dart',
      'lib/src/services/Common.dart',
    ];
    const fine = [
      'lib/src/services/image_facts.dart',
      'lib/src/state/job_queue_state.dart',
      'lib/src/ui/shell/commonwealth.dart',
    ];
    expect(bannedFileNames([...planted, ...fine]), planted);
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
