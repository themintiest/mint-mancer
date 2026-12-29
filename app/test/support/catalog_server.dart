import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:mintmancer/src/services/catalog_source.dart';
import 'package:mintmancer/src/services/package_signatures.dart';

/// A key pair for tests, made from [seed]: never one the App trusts by
/// itself.
class SigningKey {
  SigningKey._(this._pair, this.trusted);

  static Future<SigningKey> of(int seed) async {
    final pair = await DartEd25519().newKeyPairFromSeed(List.filled(32, seed));
    final public = await pair.extractPublicKey();
    return SigningKey._(
      pair,
      TrustedKey(algorithm: 'ed25519', publicKey: base64.encode(public.bytes)),
    );
  }

  final SimpleKeyPair _pair;

  /// Its public half.
  final TrustedKey trusted;

  Future<Map<String, Object?>> sign(
    SignedDocument document,
    List<int> bytes,
  ) async {
    final signature = await DartEd25519().sign([
      ...utf8.encode(document.context),
      ...bytes,
    ], keyPair: _pair);
    return {
      'key_id': trusted.id,
      'algorithm': 'ed25519',
      'signature': base64.encode(signature.bytes),
    };
  }
}

/// The license text of a [TestPackage].
const fastModelLicense = 'The license of the fast Model.\n';

/// A Model package: its entry in the Catalog and what its file holds, both as
/// they should be until a test changes them.
class TestPackage {
  TestPackage._(this.entry, this.manifest, this.files);

  /// The Model package `realesr-general-x4v3` [version], served by [server].
  factory TestPackage(CatalogServer server, {String version = '1.0.0'}) {
    final files = <String, List<int>>{
      'weights.param': utf8.encode('param $version'),
      'weights.bin': Uint8List(200000),
      'LICENSE': utf8.encode(fastModelLicense),
    };
    final manifest = {
      'format': 2,
      'id': 'realesr-general-x4v3',
      'version': version,
      'kind': 'model',
      'compatible_engine': {'min': '0.1.0'},
      'license': {
        'id': 'BSD-3-Clause',
        'files': ['LICENSE'],
      },
      'files': [
        for (final MapEntry(key: path, value: bytes) in files.entries)
          {'path': path, 'sha256': '${crypto.sha256.convert(bytes)}'},
      ],
      'models': [
        {
          'id': 'realesr-general-x4v3',
          'architecture': 'srvgg',
          'native_scale': 4,
          'content_type': 'photo',
          'license': {
            'id': 'BSD-3-Clause',
            'files': ['LICENSE'],
          },
          'weights': {
            'ncnn': ['weights.param', 'weights.bin'],
          },
        },
      ],
    };
    return TestPackage._(
      {
        'id': 'realesr-general-x4v3',
        'version': version,
        'kind': 'model',
        'min_app_version': '1.0.0',
        'compatible_engine': {'min': '0.1.0'},
        'runtimes': ['ncnn'],
        'models': ['realesr-general-x4v3'],
        'summary': {
          'en': 'A small, fast Model.',
          'vi': 'Một mô hình nhỏ và nhanh.',
        },
        'unpacked_size': 1000000,
        'license': {
          'id': 'BSD-3-Clause',
          'text': server._download(
            'license.txt',
            utf8.encode(fastModelLicense),
          ),
        },
      },
      manifest,
      files,
    );
  }

  final Map<String, Object?> entry;
  final Map<String, Object?> manifest;
  final Map<String, List<int>> files;
}

/// A server on this computer in place of GitHub Releases, over HTTPS with a
/// certificate of its own, which only [source] trusts. It serves [publish]ed
/// Catalogs, license texts and Packages, and records every request.
///
/// It redirects every download once, as GitHub does.
class CatalogServer {
  CatalogServer._(this._server, this.key);

  static Future<CatalogServer> start() async {
    final context = SecurityContext()
      ..useCertificateChain('test/support/catalog_server.crt')
      ..usePrivateKey('test/support/catalog_server.key');
    final server = CatalogServer._(
      await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context),
      await SigningKey.of(1),
    );
    server._server.listen(server._answer);
    addTearDown(() => server._server.close(force: true));
    return server;
  }

  final HttpServer _server;

  /// The key it signs with by default.
  final SigningKey key;

  /// The files it serves, by path, after a redirect from the same path under
  /// `/get`.
  final files = <String, List<int>>{};

  /// Where the path sends the App on to, in place of the usual redirect.
  final redirects = <String, String>{};

  /// How many bytes of a path's file it sends before it breaks off or, while
  /// the completer isn't completed, waits.
  final cutOff = <String, int>{};
  final waits = <String, ({int after, Completer<void> until})>{};

  /// How many times a path is answered with 404 before its file is served.
  final missing = <String, int>{};

  final requests = <({String path, Map<String, String> headers})>[];

  /// The paths requested, without redirects' targets.
  List<String> get requested => [
    for (final (:path, headers: _) in requests)
      if (path.startsWith('/get/')) path.substring(5),
  ];

  String get address => 'https://localhost:${_server.port}';

  /// What makes the App use this server and trust [key].
  CatalogSource get source => CatalogSource(
    url: Uri.parse('$address/get/catalog.json'),
    trustedKeys: [key.trusted],
    certificate: File('test/support/catalog_server.crt').readAsStringSync(),
    redirectHosts: const {'localhost'},
  );

  Map<String, Object?> _download(String path, List<int> bytes) {
    files[path] = bytes;
    return {
      'url': '$address/get/$path',
      'size': bytes.length,
      'sha256': '${crypto.sha256.convert(bytes)}',
    };
  }

  /// Serves a Catalog that lists [packages], and their files, signed with
  /// [signedBy].
  Future<void> publish(
    List<TestPackage> packages, {
    int version = 1,
    int schemaVersion = 1,
    DateTime? expires,
    List<SigningKey>? signedBy,
    List<SigningKey>? packagesSignedBy,
    bool valid = true,
  }) async {
    final catalog = {
      'schema_version': schemaVersion,
      'version': version,
      'expires':
          '${(expires ?? DateTime.utc(2100)).toUtc().toIso8601String().substring(0, 19)}Z',
      'redirect_hosts': ['localhost'],
      'packages': [
        for (final package in packages)
          {
            ...package.entry,
            'file': _download(
              '${package.entry['id']}-${package.entry['version']}.zip',
              await _packageFile(package, packagesSignedBy ?? [key]),
            ),
          },
      ],
    };
    final contents = utf8.encode(jsonEncode(catalog));
    final signed = {
      'format': 1,
      'catalog': base64.encode(contents),
      'signatures': [
        for (final key in signedBy ?? [key])
          await key.sign(SignedDocument.catalog, contents),
      ],
    };
    if (valid) {
      expectCatalogValid(catalog, 'Catalog');
      expectCatalogValid(signed, 'SignedCatalog');
    }
    files['catalog.json'] = utf8.encode(jsonEncode(signed));
  }

  static Future<List<int>> _packageFile(
    TestPackage package,
    List<SigningKey> keys,
  ) async {
    final manifest = utf8.encode(jsonEncode(package.manifest));
    final signatures = {
      'format': 1,
      'signatures': [
        for (final key in keys)
          await key.sign(SignedDocument.package, manifest),
      ],
    };
    expectCatalogValid(signatures, 'PackageSignatures');
    final archive = Archive()
      ..add(ArchiveFile.bytes('package.json', manifest))
      ..add(
        ArchiveFile.bytes(
          'package.sig.json',
          utf8.encode(jsonEncode(signatures)),
        ),
      );
    for (final MapEntry(key: path, value: bytes) in package.files.entries) {
      archive.add(ArchiveFile.bytes(path, bytes));
    }
    return ZipEncoder().encodeBytes(archive);
  }

  Future<void> _answer(HttpRequest request) async {
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(','));
    final path = request.uri.path;
    requests.add((path: path, headers: headers));
    final response = request.response;
    if (path.startsWith('/get/')) {
      final name = path.substring(5);
      final misses = missing[name] ?? 0;
      if (misses > 0 || !files.containsKey(name)) {
        missing[name] = misses - 1;
        response.statusCode = HttpStatus.notFound;
      } else {
        response
          ..statusCode = HttpStatus.found
          ..headers.set(
            HttpHeaders.locationHeader,
            redirects[name] ?? '/files/$name',
          );
      }
      await response.close();
      return;
    }
    final name = path.replaceFirst('/files/', '');
    final bytes = files[name];
    if (bytes == null) {
      final location = redirects[name];
      response.statusCode = location == null
          ? HttpStatus.notFound
          : HttpStatus.found;
      if (location != null) {
        response.headers.set(HttpHeaders.locationHeader, location);
      }
      await response.close();
      return;
    }
    response
      ..contentLength = bytes.length
      ..bufferOutput = false;
    try {
      if (cutOff[name] case final after?) {
        final socket = await response.detachSocket();
        socket.add(bytes.sublist(0, after));
        await socket.flush();
        socket.destroy();
        return;
      }
      if (waits[name] case (:final after, :final until)) {
        response.add(bytes.sublist(0, after));
        await response.flush();
        await until.future;
        response.add(bytes.sublist(after));
      } else {
        response.add(bytes);
      }
      await response.close();
    } on Exception {
      // The App broke off.
    }
  }
}

/// The definitions of `protocol/<name>.schema.json`.
Map<String, Object?> _readDefinitions(String name) => switch (jsonDecode(
  File('../protocol/$name.schema.json').readAsStringSync(),
)) {
  {r'$defs': final Map<String, Object?> definitions} => definitions,
  _ => throw StateError('no definitions in $name.schema.json'),
};

/// Fails the test unless [json] matches `$defs/<definition>` of the Catalog
/// schema.
void expectCatalogValid(Object? json, String definition) {
  // The schema refers to the Package schema's definitions by its file name.
  final definitions = jsonDecode(
    jsonEncode(_readDefinitions('catalog'))
        .replaceAll('package.schema.json#', '#'),
  ) as Map<String, Object?>;
  final result = JsonSchema.create({
    r'$ref': '#/\$defs/$definition',
    r'$defs': {..._readDefinitions('package'), ...definitions},
  }, schemaVersion: SchemaVersion.draft2020_12).validate(json);
  expectSync(result.isValid, isTrue, reason: result.errors.join('; '));
}
