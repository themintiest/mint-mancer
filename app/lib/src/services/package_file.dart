import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:mintmancer/src/services/compatible_engine.dart';
import 'package:mintmancer/src/services/package_failure.dart';
import 'package:mintmancer/src/services/package_manifests.dart';
import 'package:mintmancer/src/services/package_signatures.dart';

/// What a Package file must be to be unpacked: the Package the user chose.
class ExpectedPackage {
  const ExpectedPackage({
    required this.id,
    required this.version,
    required this.unpackedSize,
    required this.licenseSha256,
    required this.engineVersion,
    required this.trustedKeys,
  });

  final String id;
  final String version;

  /// The most it may take once unpacked, in bytes.
  final int unpackedSize;

  /// The SHA-256 of its license files, in the order of its manifest, one
  /// after another: the text the user could read before downloading it.
  final String licenseSha256;

  /// The Engine it must work with.
  final String engineVersion;
  final List<TrustedKey> trustedKeys;
}

const _manifestName = 'package.json';
const _signaturesName = 'package.sig.json';

/// The largest manifest or signature file read into memory.
const _maxManifestBytes = 16 << 20;

/// Unpacks the Package [file] into the new [folder], once its manifest is
/// signed by a trusted key and names the [expected] Package. Every file the
/// manifest lists is checked against its checksum, and nothing else in the
/// file is unpacked.
///
/// Throws [PackageException], or [FileSystemException] when [folder] can't be
/// written. What was unpacked by then is left for the caller to delete.
Future<void> unpackPackage(
  File file,
  Directory folder,
  ExpectedPackage expected,
) async {
  final input = InputFileStream(file.path);
  try {
    final archive = ZipDecoder().decodeStream(input);
    final bytes = _smallFile(archive, _manifestName);
    await _checkSignature(bytes, archive, expected.trustedKeys);
    final manifest = _checkedManifest(bytes, expected);
    folder.createSync(recursive: true);
    var unpacked = bytes.length;
    for (final (path, checksum) in _files(manifest)) {
      final entry = _entry(archive, path);
      unpacked += entry.size;
      if (unpacked > expected.unpackedSize) {
        throw const PackageException(
          PackageFailure.damaged,
          'larger than the Catalog says',
        );
      }
      final target = File(packageFilePath(folder, path))
        ..parent.createSync(recursive: true);
      final output = OutputFileStream(target.path);
      try {
        entry.writeContent(output);
      } finally {
        output.closeSync();
      }
      _flush(target);
      if (await sha256OfFile(target) != checksum) {
        throw PackageException(
          PackageFailure.damaged,
          "$path doesn't match its checksum",
        );
      }
    }
    await _checkLicense(manifest, folder, expected.licenseSha256);
    File(packageFilePath(folder, _manifestName))
        .writeAsBytesSync(bytes, flush: true);
  } on FormatException catch (e) {
    // Compressed data that can't be read.
    throw PackageException(PackageFailure.damaged, '$e');
  } finally {
    input.closeSync();
  }
}

/// Has Windows write [file] to the drive now, so that a power cut after the
/// install can't leave a Package whose manifest is there but whose files
/// aren't.
void _flush(File file) {
  final open = file.openSync(mode: FileMode.append);
  try {
    open.flushSync();
  } finally {
    open.closeSync();
  }
}

/// The SHA-256 of [file], in hexadecimal.
Future<String> sha256OfFile(File file) async =>
    '${await sha256.bind(file.openRead()).first}';

Future<void> _checkSignature(
  Uint8List manifest,
  Archive archive,
  List<TrustedKey> keys,
) async {
  final signed = _json(_smallFile(archive, _signaturesName));
  if (signed['format'] != 1 ||
      !await isSignedBy(
        keys,
        SignedDocument.package,
        manifest,
        signed['signatures'],
      )) {
    throw const PackageException(
      PackageFailure.untrusted,
      'the Package has no signature by a trusted key',
    );
  }
}

/// The manifest in [bytes], when it is the [expected] Package's and works
/// with this App's Engine.
Map<String, Object?> _checkedManifest(
  Uint8List bytes,
  ExpectedPackage expected,
) {
  final manifest = _json(bytes);
  if (manifest['format'] case final int format when format > 2) {
    throw PackageException(
      PackageFailure.needsNewerApp,
      'a manifest of format $format',
    );
  }
  if (manifest['format'] != 2 ||
      manifest['kind'] != 'model' ||
      manifest['id'] != expected.id ||
      manifest['version'] != expected.version) {
    throw const PackageException(
      PackageFailure.untrusted,
      "the manifest isn't the chosen Package's",
    );
  }
  final engines = CompatibleEngine.fromJson(manifest['compatible_engine']);
  final failure = switch (engines) {
    null => PackageFailure.untrusted,
    _ when engines.needsNewer(expected.engineVersion) =>
      PackageFailure.needsNewerApp,
    _ when engines.needsOlder(expected.engineVersion) =>
      PackageFailure.forOlderApp,
    _ => null,
  };
  if (failure != null) {
    throw PackageException(
      failure,
      'made for Engine ${engines?.min} up to ${engines?.below}, not '
      '${expected.engineVersion}',
    );
  }
  return manifest;
}

/// The files [manifest] lists, with their checksums.
List<(String, String)> _files(Map<String, Object?> manifest) => [
  if (manifest['files'] case final List<Object?> files)
    for (final file in files)
      if (file case {'path': final String path, 'sha256': final String checksum}
          when isPackageRelativePath(path) && !_namesManifest(path))
        (path, checksum)
      else
        throw const PackageException(
          PackageFailure.untrusted,
          'the manifest lists a file outside its Package',
        ),
];

/// Windows takes file names without regard to case.
bool _namesManifest(String path) => path.toLowerCase() == _manifestName;

Future<void> _checkLicense(
  Map<String, Object?> manifest,
  Directory folder,
  String expected,
) async {
  final listed = {for (final (path, _) in _files(manifest)) path};
  final paths = switch (manifest['license']) {
    {'files': final List<Object?> paths} => paths.whereType<String>(),
    _ => const <String>[],
  };
  final texts = BytesBuilder();
  for (final path in paths.where(listed.contains)) {
    texts.add(File(packageFilePath(folder, path)).readAsBytesSync());
  }
  if ('${sha256.convert(texts.takeBytes())}' != expected) {
    throw const PackageException(
      PackageFailure.untrusted,
      "the license files aren't the ones the Catalog shows",
    );
  }
}

ArchiveFile _entry(Archive archive, String name) {
  final entry = archive.find(name);
  if (entry == null || !entry.isFile || entry.isSymbolicLink) {
    throw PackageException(PackageFailure.damaged, 'no $name in the file');
  }
  return entry;
}

Uint8List _smallFile(Archive archive, String name) {
  final entry = _entry(archive, name);
  final bytes = entry.size > _maxManifestBytes ? null : entry.readBytes();
  if (bytes == null) {
    throw PackageException(PackageFailure.damaged, "$name can't be read");
  }
  return bytes;
}

Map<String, Object?> _json(Uint8List bytes) {
  try {
    if (jsonDecode(utf8.decode(bytes)) case final Map<String, Object?> json) {
      return json;
    }
  } on FormatException {
    // See below.
  }
  throw const PackageException(PackageFailure.damaged, 'not a JSON object');
}
