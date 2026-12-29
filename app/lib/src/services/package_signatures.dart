import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// A public key whose signatures the App accepts.
class TrustedKey {
  const TrustedKey({required this.algorithm, required this.publicKey});

  /// `ed25519`, the only algorithm this App knows.
  final String algorithm;

  /// The raw public key, in base64.
  final String publicKey;

  /// The id signatures name the key by: the first 16 hexadecimal digits of
  /// its SHA-256.
  String get id => crypto.sha256
      .convert(base64.decode(publicKey))
      .toString()
      .substring(0, 16);
}

/// What a signature is for. It comes before the signed bytes, so that a
/// signature of one kind of document is never valid for the other.
enum SignedDocument {
  package('mintmancer-package-v1\n'),
  catalog('mintmancer-catalog-v1\n');

  const SignedDocument(this.context);

  final String context;
}

/// Whether one of [signatures], the `signatures` of `catalog.schema.json`, is
/// a valid signature of [bytes], as a [document], by one of [keys].
///
/// Signatures by other keys, of algorithms this App doesn't know, or that
/// are malformed are skipped, so that a document can carry a new key's
/// signature beside the one older Apps accept.
Future<bool> isSignedBy(
  List<TrustedKey> keys,
  SignedDocument document,
  List<int> bytes,
  Object? signatures,
) async {
  if (signatures is! List<Object?>) return false;
  final message = [...utf8.encode(document.context), ...bytes];
  for (final entry in signatures) {
    if (entry case {
      'key_id': final String keyId,
      'algorithm': 'ed25519',
      'signature': final String encoded,
    }) {
      for (final key in keys) {
        if (key.algorithm != 'ed25519' || key.id != keyId) continue;
        final signature = _decoded(encoded);
        if (signature?.length != _signatureLength) continue;
        final valid = await DartEd25519().verify(
          message,
          signature: Signature(
            signature!,
            publicKey: SimplePublicKey(
              base64.decode(key.publicKey),
              type: KeyPairType.ed25519,
            ),
          ),
        );
        if (valid) return true;
      }
    }
  }
  return false;
}

/// The length of an Ed25519 signature, in bytes.
const _signatureLength = 64;

List<int>? _decoded(String text) {
  try {
    return base64.decode(text);
  } on FormatException {
    return null;
  }
}
