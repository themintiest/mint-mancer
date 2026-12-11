import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mintmancer/src/engine_client/engine_process.dart';

/// Reads the installed Runtime packages in [packagesFolder], where each
/// Package is at `<id>/<version>/package.json`. It is the
/// [RuntimePackagesReader] of the Engine starter.
///
/// For each Package id, in order, it reads the versions newest first, ordered
/// as the Engine orders them, until it finds a manifest it can read. That
/// version is the one used, and older versions are left out. A Runtime
/// package's import paths are the folders that `runtime.import_paths` lists,
/// in its order. A Model package, or a Runtime package with an `executable`,
/// puts nothing on the import path and isn't listed. A version it skipped on
/// the way is listed with why: a manifest it can't read, a runtime with both
/// `import_paths` and `executable`, or an import path that breaks the
/// `RelativePath` rule of `protocol/package.schema.json`. The App is stricter
/// than the rule in two ways: an import path may not hold the
/// [importPathSeparator] (`;` on Windows), which would split it in two, or a
/// control character, which no folder name can hold and which, as a NUL,
/// would cut the import path off.
///
/// A missing or unreadable folder means no Runtime packages. Whether a folder
/// leads elsewhere through a link or junction is for the Engine to check.
Future<List<RuntimePackage>> readRuntimePackages(String packagesFolder) async {
  final packages = <RuntimePackage>[];
  for (final idFolder in await _folders(
    Directory(packagesFolder),
    _packageId,
  )) {
    final versionFolders = await _folders(idFolder, _version);
    for (final versionFolder in _newestFirst(versionFolders)) {
      final package = await _read(versionFolder);
      if (package != null) packages.add(package);
      if (package?.skipped == null) break;
    }
  }
  return packages;
}

/// The `PackageId` rule of the Package schema. A folder whose name breaks it
/// can't hold a Package: a manifest's id must equal its folder's name.
final _packageId = RegExp(r'^[a-z0-9][a-z0-9._-]{0,99}$');

/// The `Version` rule of the Package schema.
final _version = RegExp(r'^[0-9]+(\.[0-9]+)*$');

/// Characters no folder name can hold.
final _controlCharacter = RegExp(r'[\x00-\x1f]');

/// The `RelativePath` rule of the Package schema: a path inside the Package's
/// folder, with forward slashes: not absolute, no drive, no backslash, no `.`
/// or `..` part. `dotAll` makes it stricter than the schema's pattern in one
/// way: a line break can't hide a `..` part.
final _relativePath = RegExp(
  r'''^(?!.*(^|/)\.{1,2}(/|$))[^/\\:*?"<>|]+(/[^/\\:*?"<>|]+)*$''',
  dotAll: true,
);

/// The folders in [parent] whose names match [name], in order of name; none
/// when [parent] can't be read.
Future<List<Directory>> _folders(Directory parent, RegExp name) async {
  try {
    final entries = await parent.list().toList();
    return [
      for (final entry in entries)
        if (entry is Directory && name.hasMatch(_nameOf(entry))) entry,
    ]..sort((a, b) => _nameOf(a).compareTo(_nameOf(b)));
  } on FileSystemException {
    return const [];
  }
}

String _nameOf(FileSystemEntity entity) =>
    entity.path.split(RegExp(r'[\\/]')).lastWhere((part) => part.isNotEmpty);

/// [folders], named for versions, newest first. As in the Engine, versions
/// compare number by number: `2.10` is newer than `2.9`, and trailing zero
/// parts don't count, so `2.5` equals `2.5.0`. Equal versions stay in order
/// of name.
List<Directory> _newestFirst(List<Directory> folders) =>
    [...folders]..sort((a, b) {
      final byVersion = _compareVersions(_nameOf(b), _nameOf(a));
      return byVersion != 0 ? byVersion : _nameOf(a).compareTo(_nameOf(b));
    });

int _compareVersions(String a, String b) {
  final aParts = _versionParts(a);
  final bParts = _versionParts(b);
  for (var i = 0; i < min(aParts.length, bParts.length); i++) {
    final (aPart, bPart) = (aParts[i], bParts[i]);
    // Without leading zeros, a longer number is a greater one.
    final byPart = aPart.length != bPart.length
        ? aPart.length.compareTo(bPart.length)
        : aPart.compareTo(bPart);
    if (byPart != 0) return byPart;
  }
  return aParts.length.compareTo(bParts.length);
}

/// A version's numbers as text, without leading zeros and without the zero
/// parts at its end.
List<String> _versionParts(String version) {
  final parts = [
    for (final part in version.split('.')) part.replaceFirst(RegExp('^0+'), ''),
  ];
  while (parts.isNotEmpty && parts.last.isEmpty) {
    parts.removeLast();
  }
  return parts;
}

/// The Runtime package in [folder]: with its import paths, or skipped with
/// why. Null when its manifest can be read but puts nothing on the import
/// path.
Future<RuntimePackage?> _read(Directory folder) async {
  final id = _nameOf(folder.parent);
  final version = _nameOf(folder);
  RuntimePackage skipped(String why) =>
      RuntimePackage(id: id, version: version, skipped: why);

  final Object? manifest;
  try {
    final file = File('${folder.path}${Platform.pathSeparator}package.json');
    manifest = jsonDecode(utf8.decode(await file.readAsBytes()));
  } on FileSystemException {
    return skipped("package.json can't be read");
  } on FormatException {
    return skipped('package.json is not JSON');
  }
  if (manifest is! Map<String, Object?> || manifest['format'] != 1) {
    return skipped('package.json is not a manifest of format 1');
  }
  if (manifest['id'] != id || manifest['version'] != version) {
    return skipped("the id and version don't match the Package's folders");
  }
  switch (manifest['kind']) {
    case 'model':
      return null;
    case 'runtime':
      break;
    default:
      return skipped('the kind is unknown');
  }
  final runtime = manifest['runtime'];
  if (runtime is Map<String, Object?> &&
      runtime.containsKey('import_paths') &&
      runtime.containsKey('executable')) {
    return skipped('the runtime has both import_paths and executable');
  }
  final (paths, executable) = runtime is Map<String, Object?>
      ? (runtime['import_paths'], runtime['executable'])
      : (null, null);
  if (executable is String) return null;
  if (paths is! List<Object?> || paths.isEmpty) {
    return skipped('the runtime has no import paths or executable');
  }
  for (final path in paths) {
    if (path is! String || !_relativePath.hasMatch(path)) {
      return skipped(
        'an import path breaks the RelativePath rule: ${jsonEncode(path)}',
      );
    }
    if (path.contains(_controlCharacter)) {
      return skipped(
        'an import path holds a control character: ${jsonEncode(path)}',
      );
    }
    if (path.contains(importPathSeparator)) {
      return skipped(
        "an import path holds '$importPathSeparator', which separates the "
        'folders of the import path: ${jsonEncode(path)}',
      );
    }
  }
  return RuntimePackage(
    id: id,
    version: version,
    importPaths: [
      for (final path in paths.cast<String>())
        [folder.path, ...path.split('/')].join(Platform.pathSeparator),
    ],
  );
}
