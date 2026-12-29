import 'package:mintmancer/src/services/compatible_engine.dart';
import 'package:mintmancer/src/services/package_manifests.dart';

/// The Packages the App can download, as `catalog.schema.json` describes
/// them.
class Catalog {
  const Catalog({
    required this.version,
    required this.expires,
    required this.redirectHosts,
    required this.entries,
  });

  /// The Catalog in [json], which has already been found to be signed and of
  /// a `schema_version` this App knows. Entries of a kind this App can't
  /// install are left out, and properties it doesn't know are ignored.
  ///
  /// Throws [FormatException] when it isn't a Catalog.
  factory Catalog.fromJson(Map<String, Object?> json) {
    if (json case {
      'version': final int version,
      'expires': final String expires,
      'redirect_hosts': final List<Object?> hosts,
      'packages': final List<Object?> packages,
    }) {
      return Catalog(
        version: version,
        expires: DateTime.parse(expires),
        redirectHosts: hosts.whereType<String>().toSet(),
        entries: [
          for (final package in packages)
            if (package case {'kind': 'model'})
              CatalogEntry._fromJson(package as Map<String, Object?>),
        ],
      );
    }
    throw const FormatException('not a Catalog');
  }

  final int version;
  final DateTime expires;

  /// The hosts a download may be redirected to.
  final Set<String> redirectHosts;
  final List<CatalogEntry> entries;
}

/// One version of a Model package that the App can download.
class CatalogEntry {
  const CatalogEntry({
    required this.id,
    required this.version,
    required this.minAppVersion,
    required this.compatibleEngine,
    required this.runtimes,
    required this.models,
    required this.summary,
    required this.file,
    required this.unpackedSize,
    required this.licenseId,
    required this.licenseText,
  });

  factory CatalogEntry._fromJson(Map<String, Object?> json) {
    final engines = CompatibleEngine.fromJson(json['compatible_engine']);
    if (json
        case {
          'id': final String id,
          'version': final String version,
          'min_app_version': final String minAppVersion,
          'runtimes': final List<Object?> runtimes,
          'models': final List<Object?> models,
          'summary': final Map<String, Object?> summary,
          'file': final Map<String, Object?> file,
          'unpacked_size': final int unpackedSize,
          'license': {
            'id': final String licenseId,
            'text': final Map<String, Object?> licenseText,
          },
        }
        when engines != null && isPackageId(id) && isPackageVersion(version)) {
      return CatalogEntry(
        id: id,
        version: version,
        minAppVersion: minAppVersion,
        compatibleEngine: engines,
        runtimes: runtimes.whereType<String>().toList(),
        models: models.whereType<String>().toList(),
        summary: {
          for (final MapEntry(:key, :value) in summary.entries)
            if (value is String) key: value,
        },
        file: CatalogFile._fromJson(file),
        unpackedSize: unpackedSize,
        licenseId: licenseId,
        licenseText: CatalogFile._fromJson(licenseText),
      );
    }
    throw const FormatException('not an entry of the Catalog');
  }

  /// The Package's id and version.
  final String id;
  final String version;

  /// The oldest App version that can use it.
  final String minAppVersion;

  /// The Engine versions it works with, as its manifest says.
  final CompatibleEngine compatibleEngine;

  /// The Runtimes it has weights for: one of them must be available.
  final List<String> runtimes;

  /// The ids of the Models it adds.
  final List<String> models;

  /// What it is for, by language code; `en` is always there.
  final Map<String, String> summary;

  /// The Package file, a zip.
  final CatalogFile file;

  /// Its size once installed, in bytes.
  final int unpackedSize;

  /// Its license, as an SPDX expression, and where its text is.
  final String licenseId;
  final CatalogFile licenseText;

  /// [summary] in the language [languageCode], or else in English.
  String summaryIn(String languageCode) =>
      summary[languageCode] ?? summary['en'] ?? '';
}

/// A file named by the Catalog.
class CatalogFile {
  const CatalogFile({
    required this.url,
    required this.size,
    required this.sha256,
  });

  factory CatalogFile._fromJson(Map<String, Object?> json) {
    if (json case {
      'url': final String url,
      'size': final int size,
      'sha256': final String sha256,
    }) {
      return CatalogFile(url: Uri.parse(url), size: size, sha256: sha256);
    }
    throw const FormatException('not a file of the Catalog');
  }

  final Uri url;

  /// In bytes.
  final int size;
  final String sha256;
}
