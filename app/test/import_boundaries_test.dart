// Static checks of the App's source: import boundaries (see
// .claude/rules/architecture.md) and file and folder names (see
// .claude/rules/code-organization.md).
//
// These tests read source files as text; they do not run App code.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Each shared App module (a folder under lib/src/) and the shared modules it
/// may import. Imports point downward only: ui -> state -> services ->
/// engine_client and package_downloads. `state` holds the Cubits and Blocs. `l10n` and `theme` are
/// leaves that only `ui` uses.
/// A folder under lib/src/ that is neither in this map nor in [appWorkspaces]
/// fails the check: add it here and to .claude/rules/architecture.md in the
/// same change.
const allowedImports = <String, Set<String>>{
  'ui': {'state', 'l10n', 'theme'},
  'state': {'services'},
  'services': {'engine_client', 'package_downloads'},
  'engine_client': {},
  'package_downloads': {},
  'l10n': {},
  'theme': {},
};

/// The Workspaces, one per Media type. Each is a slice, `lib/src/<workspace>/`,
/// that holds only the layers in [sliceImports]. Add a new Workspace here and
/// to .claude/rules/architecture.md in the same change.
const appWorkspaces = {'image'};

/// Each layer of a Workspace's slice and the shared modules it may import. A
/// layer may also import its own Workspace's same layer and the layer below it
/// ([sliceLayerBelow]), and nothing of another Workspace.
const sliceImports = <String, Set<String>>{
  'ui': {'ui', 'state', 'l10n', 'theme'},
  'state': {'state', 'services'},
  'services': {'services', 'engine_client'},
};

/// The one layer of its own slice, below its own, that each slice layer may
/// import. No layer is skipped: `ui` never imports `services`.
const sliceLayerBelow = <String, String?>{
  'ui': 'state',
  'state': 'services',
  'services': null,
};

/// Modules that must stay plain Dart, with no Flutter imports. Every
/// Workspace's `services` layer is plain Dart too.
const pureDartModules = {'services', 'engine_client', 'package_downloads'};

/// The one module that may use the network.
const networkModule = 'package_downloads';

/// The shared shell (navigation rail, Settings, About) in `ui/`, which holds
/// all of shared `ui`.
const shellFolder = 'shell';

/// The one file of a Workspace that the shell may import: the file that
/// defines the Workspace's entry widget, `<workspace>/ui/<workspace>_workspace.dart`.
String workspaceEntryFile(String workspace) =>
    '$workspace/ui/${workspace}_workspace.dart';

/// Generic words that say nothing about what a file or folder holds: none may
/// be a word of a file name or of any folder on its path.
const bannedNameWords = {
  'util',
  'utils',
  'helper',
  'helpers',
  'common',
  'misc',
  'manager',
  'core',
  'feature',
  'features',
};

/// The paths in which the file name, or a folder on the path, contains a
/// generic word, such as `helpers.dart`, `job_manager.dart` or `core/jobs.dart`.
List<String> bannedNames(Iterable<String> paths) => [
  for (final path in paths)
    if (_pathNames(path).expand(_nameWords).any(bannedNameWords.contains)) path,
];

List<String> _pathNames(String path) {
  final parts = path.replaceAll(r'\', '/').split('/');
  return [
    ...parts.take(parts.length - 1),
    parts.last.replaceAll(RegExp(r'\.dart$'), ''),
  ];
}

Iterable<String> _nameWords(String name) => name.toLowerCase().split('_');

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

/// `lib/src/image/ui/x.dart` -> `image/ui/x.dart`; files outside lib/src/ -> null.
String? _srcPathOfFile(String path) {
  final normalized = path.replaceAll(r'\', '/');
  const marker = 'lib/src/';
  final start = normalized.indexOf(marker);
  return start < 0 ? null : normalized.substring(start + marker.length);
}

/// `package:mintmancer/src/image/ui/x.dart` -> `image/ui/x.dart`.
String? _srcPathOfImport(String uri) {
  const prefix = 'package:mintmancer/src/';
  return uri.startsWith(prefix) ? uri.substring(prefix.length) : null;
}

/// The top folder of a path relative to lib/src/: a shared module or a
/// Workspace. Files directly in lib/src/ -> null.
String? _topFolder(String srcPath) {
  final parts = srcPath.split('/');
  return parts.length >= 2 ? parts.first : null;
}

/// `image/ui/x.dart` -> `image`; shared code -> null.
String? _workspaceOf(String srcPath, Set<String> workspaces) {
  final top = _topFolder(srcPath);
  return workspaces.contains(top) ? top : null;
}

/// `image/ui/x.dart` -> `ui`: the slice layer of a Workspace file, if any.
String? _sliceLayerOf(String srcPath) {
  final parts = srcPath.split('/');
  return parts.length >= 3 ? parts[1] : null;
}

/// Files under lib/src/ that sit outside the agreed folders. Takes paths
/// relative to lib/src/.
///
/// - Every top folder is a shared module in [allowedImports] or a Workspace.
/// - A Workspace holds only the layers in [sliceImports].
/// - Shared `ui` is the shell; shared Cubits and Blocs sit directly in `state/`.
List<String> layoutViolations(
  Iterable<String> srcPaths, {
  Set<String> workspaces = appWorkspaces,
}) => [
  for (final path in srcPaths)
    if (_layoutProblem(path, workspaces) case final problem?) '$path: $problem',
];

String? _layoutProblem(String srcPath, Set<String> workspaces) {
  final top = _topFolder(srcPath);
  if (top == null) return null;
  final parts = srcPath.split('/');
  if (workspaces.contains(top)) {
    if (parts.length < 3 || !sliceImports.containsKey(parts[1])) {
      return "the '$top' Workspace holds only "
          '${sliceImports.keys.map((l) => '$l/').join(', ')}';
    }
    return null;
  }
  if (!allowedImports.containsKey(top)) {
    return "'$top' is neither a shared module nor a Workspace (add it to "
        '`allowedImports` or `appWorkspaces`, and to architecture.md)';
  }
  if (top == 'ui' && (parts.length < 3 || parts[1] != shellFolder)) {
    return "shared ui files live in ui/$shellFolder/; a Workspace's go in "
        '<workspace>/ui/';
  }
  if (top == 'state' && parts.length >= 3) {
    return 'shared Cubits and Blocs sit directly in state/; a '
        "Workspace's go in <workspace>/state/";
  }
  return null;
}

/// Imports against the layers or across a Workspace boundary. Takes each
/// file's path relative to lib/src/ and the URIs it imports.
///
/// - Shared modules import only downward, as [allowedImports] says.
/// - A slice layer imports what [sliceImports] and [sliceLayerBelow] allow,
///   and never another Workspace.
/// - Shared code imports no Workspace code, except that `ui/shell` may import
///   a Workspace's entry widget file.
List<String> importViolations(
  Map<String, Iterable<String>> importsBySrcPath, {
  Set<String> workspaces = appWorkspaces,
}) => [
  for (final MapEntry(key: path, value: uris) in importsBySrcPath.entries)
    for (final uri in uris)
      if (_importProblem(path, uri, workspaces) case final problem?)
        '$path -> $uri: $problem',
];

String? _importProblem(String ownerPath, String uri, Set<String> workspaces) {
  final targetPath = _srcPathOfImport(uri);
  final owner = _topFolder(ownerPath);
  final target = targetPath == null ? null : _topFolder(targetPath);
  if (targetPath == null || owner == null || target == null) return null;
  final ownerWorkspace = _workspaceOf(ownerPath, workspaces);
  final targetWorkspace = _workspaceOf(targetPath, workspaces);

  if (ownerWorkspace == null) {
    if (targetWorkspace != null) {
      final inShell = ownerPath.startsWith('ui/$shellFolder/');
      if (inShell && targetPath == workspaceEntryFile(targetWorkspace)) {
        return null;
      }
      return inShell
          ? 'ui/$shellFolder may import only '
                '${workspaceEntryFile(targetWorkspace)}'
          : "shared code imports the '$targetWorkspace' Workspace";
    }
    if (owner == target || (allowedImports[owner] ?? {}).contains(target)) {
      return null;
    }
    return '$owner -> $target is against the layer direction';
  }

  final layer = _sliceLayerOf(ownerPath);
  if (layer == null || !sliceImports.containsKey(layer)) return null;
  if (targetWorkspace != null) {
    if (targetWorkspace != ownerWorkspace) {
      return "the '$ownerWorkspace' Workspace imports the '$targetWorkspace' "
          'Workspace; move shared code to ui/$shellFolder, state or services';
    }
    final targetLayer = _sliceLayerOf(targetPath);
    if (targetLayer == layer || targetLayer == sliceLayerBelow[layer]) {
      return null;
    }
    return '$ownerWorkspace/$layer -> $ownerWorkspace/$targetLayer is '
        'against the layer direction';
  }
  if (sliceImports[layer]!.contains(target)) return null;
  return '$ownerWorkspace/$layer -> $target is against the layer direction';
}

/// Imports from a Workspace into a shell file from which, following shell
/// imports, Workspace code can be reached: a cycle back into the Workspace.
/// Each violation prints the chain.
List<String> shellCycleViolations(
  Map<String, Iterable<String>> importsBySrcPath, {
  Set<String> workspaces = appWorkspaces,
}) {
  List<String> targets(String path) => [
    for (final uri in importsBySrcPath[path] ?? const <String>[])
      ?_srcPathOfImport(uri),
  ];
  bool inShell(String path) => path.startsWith('ui/$shellFolder/');

  // The shortest chain of shell imports from `start` to a Workspace file.
  List<String>? chainToWorkspace(String start) {
    final previous = <String, String>{};
    final queue = [start];
    final seen = {start};
    while (queue.isNotEmpty) {
      final file = queue.removeAt(0);
      for (final target in targets(file)) {
        if (_workspaceOf(target, workspaces) != null) {
          final chain = [target, file];
          while (chain.last != start) {
            chain.add(previous[chain.last]!);
          }
          return chain.reversed.toList();
        }
        if (inShell(target) && seen.add(target)) {
          previous[target] = file;
          queue.add(target);
        }
      }
    }
    return null;
  }

  return [
    for (final path in importsBySrcPath.keys)
      if (_workspaceOf(path, workspaces) != null)
        for (final target in targets(path))
          if (inShell(target))
            if (chainToWorkspace(target) case final chain?)
              '${[path, ...chain].join(' -> ')}: a Workspace imports a shell '
                  'file that leads back into Workspace code',
  ];
}

/// Imports of Workspace code from the App's entry point, `lib/main.dart`, and
/// any other file in lib/ outside lib/src/. Takes each file's path relative to
/// lib/ and the URIs it imports. The entry point builds the App from shared
/// code and the shell, which reaches each Workspace through its entry widget,
/// so it imports no Workspace file, the entry widget included.
List<String> entryPointViolations(
  Map<String, Iterable<String>> importsByLibPath, {
  Set<String> workspaces = appWorkspaces,
}) => [
  for (final MapEntry(key: path, value: uris) in importsByLibPath.entries)
    for (final uri in uris)
      if (_srcPathOfImport(uri) ?? _srcPathOfRelativeImport(uri)
          case final target?)
        if (_workspaceOf(target, workspaces) case final workspace?)
          "$path -> $uri: the entry point imports the '$workspace' "
              'Workspace; reach it through ui/$shellFolder',
];

/// `src/image/ui/x.dart`, imported relative to lib/ -> `image/ui/x.dart`.
String? _srcPathOfRelativeImport(String uri) {
  const prefix = 'src/';
  return uri.startsWith(prefix) ? uri.substring(prefix.length) : null;
}

/// `lib/main.dart` -> `main.dart`; files under lib/src/ -> null.
String? _entryPointPathOfFile(String path) {
  final normalized = path.replaceAll(r'\', '/');
  if (_srcPathOfFile(normalized) != null) return null;
  const marker = 'lib/';
  final start = normalized.indexOf(marker);
  return start < 0 ? null : normalized.substring(start + marker.length);
}

Iterable<String> _imports(File file) =>
    _importPattern.allMatches(file.readAsStringSync()).map((m) => m.group(1)!);

bool _isPlainDart(String srcPath) {
  final top = _topFolder(srcPath);
  if (top == null) return false;
  if (appWorkspaces.contains(top)) return _sliceLayerOf(srcPath) == 'services';
  return pureDartModules.contains(top);
}

void main() {
  final libFiles = _dartFiles('lib');
  final importsBySrcPath = {
    for (final f in libFiles) ?_srcPathOfFile(f.path): _imports(f).toList(),
  };

  test('every folder in lib/src/ is a shared module or a Workspace slice', () {
    expect(layoutViolations(importsBySrcPath.keys), isEmpty);
  });

  test('imports follow the layers and stay inside their Workspace', () {
    expect(importViolations(importsBySrcPath), isEmpty);
  });

  test('no import cycle runs through the shell', () {
    expect(shellCycleViolations(importsBySrcPath), isEmpty);
  });

  test('lib/main.dart imports shared code and the shell, no Workspace', () {
    final importsByEntryPoint = {
      for (final f in libFiles)
        ?_entryPointPathOfFile(f.path): _imports(f).toList(),
    };
    expect(importsByEntryPoint.keys, contains('main.dart'));
    expect(entryPointViolations(importsByEntryPoint), isEmpty);
  });

  group('the entry point check', () {
    // A planted main.dart; `video` stands in for a second Workspace.
    const planted = {'image', 'video'};
    const src = 'package:mintmancer/src';

    List<String> check(List<String> imports) =>
        entryPointViolations({'main.dart': imports}, workspaces: planted);

    test('passes shared code and the shell', () {
      expect(
        check([
          'package:flutter/material.dart',
          '$src/engine_client/engine_process.dart',
          '$src/services/engine_supervisor.dart',
          '$src/state/job_queue_cubit.dart',
          '$src/ui/shell/mintmancer_app.dart',
          '$src/l10n/generated/app_localizations.dart',
          '$src/theme/app_theme.dart',
        ]),
        isEmpty,
      );
    });

    test('fails Workspace code, the entry widget included', () {
      expect(
        check([
          '$src/video/ui/video_workspace.dart',
          '$src/video/state/frames_cubit.dart',
          '$src/image/services/image_facts.dart',
          'src/image/state/upscale_cubit.dart',
        ]),
        hasLength(4),
      );
    });
  });

  group('the layout and import checks', () {
    // Planted layouts, as paths relative to lib/src/. They exist only in this
    // test; `video` stands in for a second Workspace.
    const planted = {'image', 'video'};
    const src = 'package:mintmancer/src';
    const imageEntry = '$src/image/ui/image_workspace.dart';
    const imagePanel = '$src/image/ui/side_panel.dart';
    const imageCubit = '$src/image/state/upscale_cubit.dart';
    const imageFacts = '$src/image/services/image_facts.dart';

    List<String> check(Map<String, List<String>> files) =>
        importViolations(files, workspaces: planted);

    test('passes a correct layout', () {
      expect(
        check({
          'ui/shell/app_shell.dart': [
            imageEntry,
            '$src/video/ui/video_workspace.dart',
            '$src/state/job_queue_cubit.dart',
          ],
          'image/ui/image_workspace.dart': [
            imagePanel,
            imageCubit,
            '$src/ui/shell/toast.dart',
            '$src/state/job_queue_cubit.dart',
            '$src/l10n/generated/app_localizations.dart',
            '$src/theme/app_colors.dart',
          ],
          'image/state/upscale_cubit.dart': [
            imageFacts,
            '$src/state/engine_cubit.dart',
            '$src/services/engine_supervisor.dart',
          ],
          'image/services/image_facts.dart': [
            '$src/services/protocol_types.dart',
            '$src/engine_client/engine_process.dart',
          ],
          'state/engine_cubit.dart': ['$src/services/engine_supervisor.dart'],
        }),
        isEmpty,
      );
    });

    test('fails a shared module importing upward', () {
      expect(
        check({
          'services/engine_supervisor.dart': ['$src/state/engine_cubit.dart'],
        }),
        hasLength(1),
      );
    });

    test('fails a cross-Workspace import in each layer', () {
      expect(
        check({
          'video/ui/video_workspace.dart': [imageEntry],
          'video/state/frames_cubit.dart': [imageCubit],
          'video/services/video_facts.dart': [imageFacts],
          'video/ui/frame_strip.dart': [imageCubit],
        }),
        hasLength(4),
      );
    });

    test('fails a slice layer importing upward or skipping a layer', () {
      expect(
        check({
          'image/state/upscale_cubit.dart': [imagePanel],
          'image/services/image_facts.dart': [imageCubit],
          'image/ui/side_panel.dart': [imageFacts],
          'image/ui/job_footer.dart': ['$src/services/engine_supervisor.dart'],
          'image/state/upscale_state.dart': [
            '$src/engine_client/engine_process.dart',
          ],
          'image/services/image_regions.dart': ['$src/state/engine_cubit.dart'],
        }),
        hasLength(6),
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
          'services/job_queue.dart': [imageFacts],
          'ui/shell/settings/settings_page.dart': [imageCubit],
        }),
        hasLength(3),
      );
    });

    test('fails files outside the shared modules and the slices', () {
      expect(
        layoutViolations([
          'features/image/x.dart',
          'image/image_workspace.dart',
          'image/widgets/side_panel.dart',
          'ui/home.dart',
          'ui/image/image_workspace.dart',
          'state/image/upscale_cubit.dart',
        ], workspaces: planted),
        hasLength(6),
      );
    });

    test('passes files in the shared modules and the slices', () {
      expect(
        layoutViolations([
          'ui/shell/app_shell.dart',
          'ui/shell/settings/settings_page.dart',
          'image/ui/image_workspace.dart',
          'image/state/upscale_cubit.dart',
          'image/services/image_facts.dart',
          'video/state/frames_cubit.dart',
          'state/job_queue_cubit.dart',
          'l10n/generated/app_localizations.dart',
        ], workspaces: planted),
        isEmpty,
      );
    });
  });

  group('the shell cycle check', () {
    const planted = {'image', 'video'};
    const src = 'package:mintmancer/src';
    // The host imports the shell, which imports the Workspace's entry widget.
    const shell = {
      'ui/shell/mintmancer_app.dart': ['$src/ui/shell/app_shell.dart'],
      'ui/shell/app_shell.dart': [
        '$src/image/ui/image_workspace.dart',
        '$src/ui/shell/toast.dart',
      ],
      'ui/shell/toast.dart': <String>[],
    };

    List<String> check(Map<String, List<String>> workspaceFiles) =>
        shellCycleViolations({
          ...shell,
          ...workspaceFiles,
        }, workspaces: planted);

    test('passes a Workspace importing a shell leaf', () {
      expect(
        check({
          'image/ui/image_workspace.dart': ['$src/ui/shell/toast.dart'],
        }),
        isEmpty,
      );
    });

    test('fails a Workspace importing the shell that imports it', () {
      expect(
        check({
          'image/ui/side_panel.dart': ['$src/ui/shell/app_shell.dart'],
        }),
        [
          'image/ui/side_panel.dart -> ui/shell/app_shell.dart -> '
              'image/ui/image_workspace.dart: a Workspace imports a shell '
              'file that leads back into Workspace code',
        ],
      );
    });

    test('fails an indirect chain through a second shell file', () {
      final violations = check({
        'video/ui/video_workspace.dart': ['$src/ui/shell/mintmancer_app.dart'],
      });
      expect(violations, hasLength(1));
      expect(
        violations.single,
        startsWith(
          'video/ui/video_workspace.dart -> ui/shell/mintmancer_app.dart -> '
          'ui/shell/app_shell.dart -> image/ui/image_workspace.dart',
        ),
      );
    });
  });

  test('no file or folder has a generic name', () {
    expect(
      bannedNames([...libFiles, ..._dartFiles('test')].map((f) => f.path)),
      isEmpty,
      reason: 'Name files and folders for what they contain',
    );
  });

  test('the name check fails generic file names', () {
    const planted = [
      'lib/src/ui/shell/helpers.dart',
      r'lib\src\services\utils.dart',
      'lib/src/state/job_manager.dart',
      'lib/src/services/Common.dart',
      'lib/src/services/core.dart',
      'lib/src/state/feature_flags.dart',
    ];
    const fine = [
      'lib/src/image/services/image_facts.dart',
      'lib/src/state/job_queue_state.dart',
      'lib/src/ui/shell/commonwealth.dart',
      'lib/src/ui/shell/scores.dart',
    ];
    expect(bannedNames([...planted, ...fine]), planted);
  });

  test('the name check fails generic folder names', () {
    const planted = [
      'lib/src/core/job_queue.dart',
      r'lib\src\features\image\ui\side_panel.dart',
      'lib/src/ui/shell_helpers/toast.dart',
      'test/utils/fake_engine.dart',
    ];
    const fine = [
      'lib/src/image/ui/side_panel.dart',
      'lib/src/l10n/generated/app_localizations.dart',
      'test/support/fake_engine.dart',
    ];
    expect(bannedNames([...planted, ...fine]), planted);
  });

  test('services, engine_client and Workspace services are plain Dart', () {
    final violations = [
      for (final MapEntry(key: path, value: uris) in importsBySrcPath.entries)
        if (_isPlainDart(path))
          for (final uri in uris)
            if (uri.startsWith('package:flutter/') ||
                uri.startsWith('package:flutter_bloc/'))
              '$path: $uri',
    ];
    expect(violations, isEmpty);
  });

  test('only services import package_downloads', () {
    const src = 'package:mintmancer/src';
    const downloader = '$src/package_downloads/package_downloader.dart';
    expect(
      importViolations({
        'services/package_installer.dart': [downloader],
      }),
      isEmpty,
    );
    expect(
      importViolations({
        'state/package_catalog_cubit.dart': [downloader],
        'ui/shell/models_page.dart': [downloader],
        'image/services/image_facts.dart': [downloader],
        'package_downloads/package_downloader.dart': [
          '$src/services/catalog.dart',
        ],
      }),
      hasLength(4),
    );
  });

  test('the plain Dart check covers Workspace services', () {
    expect(_isPlainDart('image/services/image_facts.dart'), isTrue);
    expect(_isPlainDart('image/state/upscale_cubit.dart'), isFalse);
    expect(_isPlainDart('services/engine_supervisor.dart'), isTrue);
  });

  test('only engine_client starts processes', () {
    final violations = [
      for (final file in libFiles)
        if (_topFolder(_srcPathOfFile(file.path) ?? '') != 'engine_client' &&
            _processPattern.hasMatch(file.readAsStringSync()))
          file.path,
    ];
    expect(violations, isEmpty);
  });

  test('only package_downloads uses the network', () {
    final violations = [
      for (final file in libFiles)
        if (_topFolder(_srcPathOfFile(file.path) ?? '') != networkModule &&
            (_imports(file).any(
                  (u) => u.startsWith('package:http/') || u == 'dart:html',
                ) ||
                _networkPattern.hasMatch(file.readAsStringSync())))
          file.path,
    ];
    expect(violations, isEmpty);
  });
}
