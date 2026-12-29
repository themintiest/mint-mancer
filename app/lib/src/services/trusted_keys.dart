import 'package:mintmancer/src/services/package_signatures.dart';

/// The public keys whose signatures this App accepts on the Catalog and on
/// Packages. Downloading Models is turned off while there are none.
///
/// Add the public key that `publish_packages.py new-key` prints:
///
/// ```dart
/// TrustedKey(algorithm: 'ed25519', publicKey: '<public key>'),
/// ```
///
/// One valid signature by any of them is enough, so a second key, kept
/// offline, can take over when the first is lost. To replace a key, release
/// an App with both, sign with both, new versions of every Package included,
/// and take the old one out of a later release. A key that leaked is taken
/// out at once.
const trustedKeys = <TrustedKey>[];
