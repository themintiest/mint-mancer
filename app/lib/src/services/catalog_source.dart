import 'dart:convert';
import 'dart:io';

import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/package_signatures.dart';
import 'package:mintmancer/src/services/trusted_keys.dart' as released;

/// The environment variable that names the Catalog's address, for
/// development, such as `https://localhost:8000/catalog.json`. Only debug
/// builds read it, together with [catalogKeyVariable].
const catalogUrlVariable = 'MINTMANCER_CATALOG_URL';

/// The environment variable that holds the public key, in base64, that signs
/// the Catalog of [catalogUrlVariable].
const catalogKeyVariable = 'MINTMANCER_CATALOG_KEY';

/// The environment variable that names a PEM file with the certificate of the
/// server of [catalogUrlVariable], for one that no authority signed.
const catalogCertificateVariable = 'MINTMANCER_CATALOG_CERTIFICATE';

/// Where the Catalog is, and whose signatures the App accepts on it and on
/// the Packages it lists.
class CatalogSource {
  const CatalogSource({
    required this.url,
    required this.trustedKeys,
    this.certificate,
    this.redirectHosts = publishedRedirectHosts,
  });

  /// The source this App uses: the published Catalog, with the keys in
  /// `trusted_keys.dart`.
  ///
  /// In a debug build, [catalogUrlVariable] and [catalogKeyVariable] in
  /// [environment] (the process environment by default) replace both when
  /// both are set, with [catalogCertificateVariable] if need be.
  /// A [release] build ignores them all, so it can't be made to trust another
  /// key.
  factory CatalogSource.ofThisApp({
    Map<String, String>? environment,
    bool release = isReleaseBuild,
  }) {
    final variables = environment ?? Platform.environment;
    final url = Uri.tryParse(variables[catalogUrlVariable] ?? '');
    final key = variables[catalogKeyVariable] ?? '';
    if (!release && url != null && url.hasScheme && _isPublicKey(key)) {
      return CatalogSource(
        url: url,
        trustedKeys: [TrustedKey(algorithm: 'ed25519', publicKey: key)],
        certificate: _readCertificate(variables[catalogCertificateVariable]),
      );
    }
    return CatalogSource(
      url: Uri.parse(publishedCatalog),
      trustedKeys: released.trustedKeys,
    );
  }

  /// The fixed address of the published Catalog. The release it is an asset
  /// of keeps its tag, `catalog`, and only its files are replaced.
  static const publishedCatalog =
      'https://github.com/themintiest/mint-mancer-packages/releases/download/'
      'catalog/catalog.json';

  /// Where GitHub Releases sends a download on to.
  static const publishedRedirectHosts = {
    'github.com',
    'release-assets.githubusercontent.com',
  };

  final Uri url;
  final List<TrustedKey> trustedKeys;

  /// The certificate, in PEM, to trust in place of the usual authorities;
  /// null in every release build.
  final String? certificate;

  /// The hosts the Catalog itself may be redirected to. For the files it
  /// lists, it names the hosts.
  final Set<String> redirectHosts;

  /// Whether the App can download anything: without a key it trusts, no
  /// Catalog could be accepted.
  bool get enabled => trustedKeys.isNotEmpty;
}

String? _readCertificate(String? path) {
  if (path == null || path.isEmpty) return null;
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

bool _isPublicKey(String text) {
  try {
    return base64.decode(text).length == 32;
  } on FormatException {
    return false;
  }
}
