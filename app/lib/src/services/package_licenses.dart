import 'dart:io';

import 'package:mintmancer/src/services/protocol_types.dart';

/// The text of one license file of an installed Package.
class PackageLicenseText {
  const PackageLicenseText({required this.package, required this.text});

  /// The Package's id.
  final String package;
  final String text;
}

/// The license texts of [packages], from the files the Engine named, in
/// order. A file that can't be read is left out.
Future<List<PackageLicenseText>> readPackageLicenses(
  Iterable<InstalledPackage> packages,
) async => [
  for (final package in packages)
    for (final path in package.license?.files ?? const <String>[])
      if (await _read(path) case final text?)
        PackageLicenseText(package: package.id, text: text),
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
