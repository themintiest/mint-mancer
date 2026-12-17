import 'dart:convert';
import 'dart:io';

import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/package_manifests.dart';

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
/// than the rule in one way: an import path may not hold a control
/// character, which no folder name can hold and which, as a NUL, would cut
/// the Engine's command line off.
///
/// A missing or unreadable folder means no Runtime packages. Whether a folder
/// leads elsewhere through a link or junction is for the Engine to check.
Future<List<RuntimePackage>> readRuntimePackages(String packagesFolder) async {
  final packages = <RuntimePackage>[];
  for (final versionFolders in await installedPackageFolders(packagesFolder)) {
    for (final versionFolder in versionFolders) {
      final package = await _read(versionFolder);
      if (package != null) packages.add(package);
      if (package?.skipped == null) break;
    }
  }
  return packages;
}

/// Characters no folder name can hold.
final _controlCharacter = RegExp(r'[\x00-\x1f]');

/// The Runtime package in [folder]: with its import paths, or skipped with
/// why. Null when its manifest can be read but puts nothing on the import
/// path.
Future<RuntimePackage?> _read(Directory folder) async {
  final PackageManifest(:id, :version, :manifest, :problem) =
      await readPackageManifest(folder);
  RuntimePackage skipped(String why) =>
      RuntimePackage(id: id, version: version, skipped: why);

  if (manifest == null) return skipped(problem!);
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
    if (path is! String || !isPackageRelativePath(path)) {
      return skipped(
        'an import path breaks the RelativePath rule: ${jsonEncode(path)}',
      );
    }
    if (path.contains(_controlCharacter)) {
      return skipped(
        'an import path holds a control character: ${jsonEncode(path)}',
      );
    }
  }
  return RuntimePackage(
    id: id,
    version: version,
    importPaths: [
      for (final path in paths.cast<String>()) packageFilePath(folder, path),
    ],
  );
}
