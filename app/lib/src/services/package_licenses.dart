import 'dart:io';

import 'package:mintmancer/src/services/package_manifests.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// One license file of an installed Package or of one of its Models, or the
/// lack of one.
class PackageLicenseText {
  const PackageLicenseText({required this.name, this.text});

  /// The id of the Package, or of the Model, whose license it is.
  final String name;

  /// The license's text; null when it is unavailable: the Package's manifest
  /// can't be read, it names no license file, or the file can't be read.
  final String? text;
}

/// The license texts of [packages] and of their [models], as the Engine
/// reported them, from the files it named, in order. Every Package is
/// listed, with a null text for each license that is unavailable, and so is
/// every Model with a license.
Future<List<PackageLicenseText>> readPackageLicenses(
  Iterable<InstalledPackage> packages,
  Iterable<Model> models,
) async => [
  for (final package in packages)
    ...await _texts(package.id, package.license?.files ?? const []),
  for (final model in models)
    if (model.license case final license?)
      ...await _texts(model.id, license.files),
];

Future<List<PackageLicenseText>> _texts(
  String name,
  List<String> files,
) async => [
  for (final path in files)
    PackageLicenseText(name: name, text: await _read(File(path))),
  if (files.isEmpty) PackageLicenseText(name: name),
];

/// The license texts of every version of each Package installed in
/// [packagesFolder], and of their Models, from their manifests, for when the
/// Engine hasn't reported its Packages. Every Package is listed, with a null
/// text for each license that is unavailable, and so is every Model with a
/// license.
///
/// A license file must follow the `RelativePath` rule of the Package schema,
/// and must still lie inside its Package's folder, `<id>/<version>/` of
/// [packagesFolder], once links and junctions are followed, as the Engine
/// requires of a sound Package.
Future<List<PackageLicenseText>> readInstalledPackageLicenses(
  String packagesFolder,
) async {
  final String root;
  try {
    root = await Directory(packagesFolder).resolveSymbolicLinks();
  } on FileSystemException {
    return const [];
  }
  return [
    for (final versions in await installedPackageFolders(packagesFolder))
      for (final folder in versions) ...await _manifestLicenses(root, folder),
  ];
}

Future<List<PackageLicenseText>> _manifestLicenses(
  String root,
  Directory folder,
) async {
  final PackageManifest(:id, :version, :manifest) = await readPackageManifest(
    folder,
  );
  final inside = [root, id, version, ''].join(Platform.pathSeparator);
  Future<List<PackageLicenseText>> texts(String name, Object? license) async {
    final files = switch (license) {
      {'files': final List<Object?> files} => files,
      _ => const <Object?>[],
    };
    return [
      for (final file in files)
        PackageLicenseText(
          name: name,
          text: file is String && isPackageRelativePath(file)
              ? await _readInside(inside, packageFilePath(folder, file))
              : null,
        ),
      if (files.isEmpty) PackageLicenseText(name: name),
    ];
  }

  return [
    ...await texts(id, manifest?['license']),
    if (manifest?['models'] case final List<Object?> models)
      for (final model in models)
        if (model case {
          'id': final String modelId,
          'license': final Object license,
        })
          ...await texts(modelId, license),
  ];
}

/// The text of the file at [path] when, with links and junctions followed,
/// it lies in the folder [inside] (which ends with a separator); null
/// otherwise, or when it can't be read.
Future<String?> _readInside(String inside, String path) async {
  try {
    final resolved = await File(path).resolveSymbolicLinks();
    // Windows paths compare without case.
    if (!resolved.toLowerCase().startsWith(inside.toLowerCase())) return null;
    return await _read(File(resolved));
  } on FileSystemException {
    return null;
  }
}

Future<String?> _read(File file) async {
  try {
    return await file.readAsString();
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}
