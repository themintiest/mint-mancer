import 'dart:io';

import 'package:mintmancer/src/services/package_manifests.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// One license file of an installed Package, or the lack of one.
class PackageLicenseText {
  const PackageLicenseText({required this.package, this.text});

  /// The Package's id.
  final String package;

  /// The license's text; null when it is unavailable: the Package's manifest
  /// can't be read, it names no license file, or the file can't be read.
  final String? text;
}

/// The license texts of [packages], as the Engine reported them, from the
/// files it named, in order. Every Package is listed, with a null text for
/// each license that is unavailable.
Future<List<PackageLicenseText>> readPackageLicenses(
  Iterable<InstalledPackage> packages,
) async => [
  for (final package in packages)
    ...await _texts(package.id, package.license?.files ?? const []),
];

/// The license texts of every version of each Package installed in
/// [packagesFolder], from their manifests, for when the Engine hasn't
/// reported its Packages. Every Package is listed, with a null text for each
/// license that is unavailable. A license file must follow the `RelativePath`
/// rule of the Package schema, so that it lies inside its Package's folder.
/// Whether that folder leads elsewhere through a link or junction is for the
/// Engine to check.
Future<List<PackageLicenseText>> readInstalledPackageLicenses(
  String packagesFolder,
) async => [
  for (final versions in await installedPackageFolders(packagesFolder))
    for (final folder in versions) ...await _manifestLicenses(folder),
];

Future<List<PackageLicenseText>> _manifestLicenses(Directory folder) async {
  final PackageManifest(:id, :manifest) = await readPackageManifest(folder);
  final files = switch (manifest?['license']) {
    {'files': final List<Object?> files} => files,
    _ => const <Object?>[],
  };
  return [
    for (final file in files)
      if (file is String && isPackageRelativePath(file))
        ...await _texts(id, [packageFilePath(folder, file)])
      else
        PackageLicenseText(package: id),
    if (files.isEmpty) PackageLicenseText(package: id),
  ];
}

/// The texts of [files], the license files of the Package [package]; one
/// unavailable text when there are none.
Future<List<PackageLicenseText>> _texts(
  String package,
  List<String> files,
) async => [
  for (final path in files)
    PackageLicenseText(package: package, text: await _read(path)),
  if (files.isEmpty) PackageLicenseText(package: package),
];

Future<String?> _read(String path) async {
  try {
    return await File(path).readAsString();
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}
