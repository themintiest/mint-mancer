import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// The version folders of the Packages installed in [packagesFolder], where
/// each Package is at `<id>/<version>/`: one list for each Package id, in
/// order of id, each newest first, ordered as the Engine orders them. Folders
/// whose names can't be a Package id or a version are left out. A missing or
/// unreadable folder means no Packages.
Future<List<List<Directory>>> installedPackageFolders(
  String packagesFolder,
) async => [
  for (final idFolder in await _folders(Directory(packagesFolder), _packageId))
    _newestFirst(await _folders(idFolder, _version)),
];

/// A Package's manifest, `package.json`, as read from its folder.
class PackageManifest {
  const PackageManifest({
    required this.id,
    required this.version,
    this.manifest,
    this.problem,
  });

  /// The Package's id and version, from its folders' names.
  final String id;
  final String version;

  /// The manifest, of format 2 and naming the Package's id and version; null
  /// when it can't be used, for [problem].
  final Map<String, Object?>? manifest;
  final String? problem;
}

/// Reads the manifest in the Package [folder], `<id>/<version>/`.
Future<PackageManifest> readPackageManifest(Directory folder) async {
  final id = _nameOf(folder.parent);
  final version = _nameOf(folder);
  PackageManifest unusable(String problem) =>
      PackageManifest(id: id, version: version, problem: problem);

  final Object? manifest;
  try {
    final file = File('${folder.path}${Platform.pathSeparator}package.json');
    manifest = jsonDecode(utf8.decode(await file.readAsBytes()));
  } on FileSystemException {
    return unusable("package.json can't be read");
  } on FormatException {
    return unusable('package.json is not JSON');
  }
  if (manifest is! Map<String, Object?> || manifest['format'] != 2) {
    return unusable('package.json is not a manifest of format 2');
  }
  if (manifest['id'] != id || manifest['version'] != version) {
    return unusable("the id and version don't match the Package's folders");
  }
  return PackageManifest(id: id, version: version, manifest: manifest);
}

/// Whether [path] follows the `RelativePath` rule of the Package schema: a
/// path inside the Package's folder, with forward slashes: not absolute, no
/// drive, no backslash, no `.` or `..` part.
bool isPackageRelativePath(String path) => _relativePath.hasMatch(path);

/// The file or folder at [relativePath], which follows the `RelativePath`
/// rule, in the Package [folder].
String packageFilePath(Directory folder, String relativePath) =>
    [folder.path, ...relativePath.split('/')].join(Platform.pathSeparator);

/// Whether [id] follows the `PackageId` rule of the Package schema.
bool isPackageId(String id) => _packageId.hasMatch(id);

/// Whether [version] follows the `Version` rule of the Package schema.
bool isPackageVersion(String version) => _version.hasMatch(version);

/// The `PackageId` rule of the Package schema. A folder whose name breaks it
/// can't hold a Package: a manifest's id must equal its folder's name.
final _packageId = RegExp(r'^[a-z0-9][a-z0-9._-]{0,99}$');

/// The `Version` rule of the Package schema.
final _version = RegExp(r'^[0-9]+(\.[0-9]+)*$');

/// The `RelativePath` rule of the Package schema. `dotAll` makes it stricter than the schema's pattern in one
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
      final byVersion = compareVersions(_nameOf(b), _nameOf(a));
      return byVersion != 0 ? byVersion : _nameOf(a).compareTo(_nameOf(b));
    });

/// Compares two versions number by number, as the Engine does: see
/// [installedPackageFolders].
int compareVersions(String a, String b) {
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
