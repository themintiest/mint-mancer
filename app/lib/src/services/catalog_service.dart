import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:mintmancer/src/package_downloads/package_downloader.dart';
import 'package:mintmancer/src/services/app_data_folder.dart';
import 'package:mintmancer/src/services/catalog.dart';
import 'package:mintmancer/src/services/catalog_source.dart';
import 'package:mintmancer/src/services/package_failure.dart';
import 'package:mintmancer/src/services/package_signatures.dart';

/// Fetches the Catalog, and accepts it only when it is signed by a key the
/// App trusts, hasn't expired and isn't older than the last one accepted.
class CatalogService {
  CatalogService(this.source, {required this.acceptedFile})
    : downloader = PackageDownloader(certificate: source.certificate);

  /// The file that remembers the version of the last Catalog accepted from
  /// each address, so that one tried out in development never makes the App
  /// refuse the published one:
  /// `%LOCALAPPDATA%\MintMancer\catalog-accepted.json`.
  /// See [appDataFolder] for when it is elsewhere.
  static File defaultAcceptedFile() => File(
    '${appDataFolder().path}${Platform.pathSeparator}catalog-accepted.json',
  );

  final CatalogSource source;
  final File acceptedFile;
  final PackageDownloader downloader;

  /// The Catalog's `schema_version` this App knows.
  static const schemaVersion = 1;

  /// Far more than a Catalog, or the license texts of a Package, takes.
  static const _maxCatalogBytes = 4 << 20;
  static const _maxLicenseBytes = 16 << 20;

  /// Fetches the Catalog. Throws [PackageException].
  Future<Catalog> fetch() async {
    final bytes = await fetching(_fetchCatalog);
    final (contents, signatures) = _open(bytes);
    if (!await isSignedBy(
      source.trustedKeys,
      SignedDocument.catalog,
      contents,
      signatures,
    )) {
      throw const PackageException(
        PackageFailure.untrusted,
        'the Catalog has no signature by a trusted key',
      );
    }
    final catalog = _read(contents);
    checkNotExpired(catalog);
    final accepted = await _acceptedVersion();
    if (accepted != null && catalog.version < accepted) {
      throw PackageException(
        PackageFailure.outdated,
        'Catalog version ${catalog.version}, after $accepted',
      );
    }
    if (catalog.version != accepted) await _accept(catalog.version);
    return catalog;
  }

  /// Throws [PackageException] when [catalog] has expired. One the App still
  /// holds can expire after it was accepted.
  static void checkNotExpired(Catalog catalog) {
    if (clock.now().isBefore(catalog.expires)) return;
    throw PackageException(
      PackageFailure.expired,
      'the Catalog expired at ${catalog.expires}',
    );
  }

  /// The license texts of [entry], checked against the checksum the Catalog
  /// gives. Throws [PackageException].
  Future<String> fetchLicense(Catalog catalog, CatalogEntry entry) async {
    final file = entry.licenseText;
    final bytes = await fetching(
      () => downloader.fetchBytes(
        file.url,
        maxBytes: file.size < _maxLicenseBytes ? file.size : _maxLicenseBytes,
        redirectHosts: catalog.redirectHosts,
      ),
    );
    if (sha256.convert(bytes).toString() != file.sha256) {
      throw const PackageException(
        PackageFailure.damaged,
        "the license's checksum differs",
      );
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Fetches the Catalog's file, a second time when the server doesn't have
  /// it: while a new Catalog replaces the old, there is none for a moment.
  Future<Uint8List> _fetchCatalog() async {
    Future<Uint8List> once() => downloader.fetchBytes(
      source.url,
      maxBytes: _maxCatalogBytes,
      redirectHosts: source.redirectHosts,
    );
    try {
      return await once();
    } on DownloadException catch (e) {
      if (e.failure != DownloadFailure.notFound) rethrow;
      await Future<void>.delayed(const Duration(seconds: 2));
      return once();
    }
  }

  /// The signed bytes in the published file, and their signatures.
  static (Uint8List, Object?) _open(Uint8List bytes) {
    try {
      if (jsonDecode(utf8.decode(bytes)) case {
        'format': 1,
        'catalog': final String contents,
        'signatures': final Object signatures,
      }) {
        return (base64.decode(contents), signatures);
      }
    } on FormatException {
      // Not JSON, or not base64: see below.
    }
    throw const PackageException(
      PackageFailure.untrusted,
      "the file isn't a signed Catalog",
    );
  }

  static Catalog _read(Uint8List contents) {
    try {
      final json = jsonDecode(utf8.decode(contents));
      if (json case {'schema_version': final int found}
          when found > schemaVersion) {
        throw PackageException(
          PackageFailure.needsNewerApp,
          'Catalog schema version $found',
        );
      }
      if (json case final Map<String, Object?> json) {
        return Catalog.fromJson(json);
      }
      throw const FormatException('not an object');
    } on FormatException catch (e) {
      throw PackageException(PackageFailure.untrusted, '$e');
    }
  }

  Future<int?> _acceptedVersion() async =>
      switch ((await _acceptedVersions())['${source.url}']) {
        final int version => version,
        _ => null,
      };

  /// The version last accepted from each address.
  Future<Map<String, Object?>> _acceptedVersions() async {
    try {
      return switch (jsonDecode(await acceptedFile.readAsString())) {
        {'versions': final Map<String, Object?> versions} => versions,
        _ => const {},
      };
    } on FileSystemException {
      return const {};
    } on FormatException {
      return const {};
    }
  }

  Future<void> _accept(int version) async {
    final versions = {...await _acceptedVersions(), '${source.url}': version};
    final temp = File('${acceptedFile.path}.tmp');
    try {
      await acceptedFile.parent.create(recursive: true);
      await temp.writeAsString(jsonEncode({'versions': versions}), flush: true);
      await temp.rename(acceptedFile.path);
    } on FileSystemException {
      // The Catalog is still good; only an older one would be accepted next
      // time.
    }
  }
}

/// Runs [fetch], with a [DownloadException] turned into the
/// [PackageException] it means. A cancelled download stays as it is.
Future<T> fetching<T>(Future<T> Function() fetch) async {
  try {
    return await fetch();
  } on DownloadException catch (e) {
    throw switch (e.failure) {
      DownloadFailure.unreachable => PackageException(
        PackageFailure.noConnection,
        e.detail,
      ),
      DownloadFailure.notFound || DownloadFailure.refused => PackageException(
        PackageFailure.serverRefused,
        e.detail,
      ),
      DownloadFailure.wrongSize => PackageException(
        PackageFailure.damaged,
        e.detail,
      ),
      DownloadFailure.cancelled => e,
    };
  }
}
