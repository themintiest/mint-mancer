// The App's check of signatures, on a Catalog that the publishing script
// (engine/scripts/publish_packages.py) signed with a throwaway key.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/package_signatures.dart';

const key = TrustedKey(
  algorithm: 'ed25519',
  publicKey: 'BB6+drqs+ao2IvXejjBq2wDtMEYse/+4yDUArDa6Xkw=',
);
const otherKey = TrustedKey(
  algorithm: 'ed25519',
  publicKey: 'rYKKqsqjF4diI6VYuVqXKHSiLXjeJIqlf2UVucEVjdw=',
);

final contents = base64.decode(
  'ewogICJzY2hlbWFfdmVyc2lvbiI6IDEsCiAgInZlcnNpb24iOiAxNzk4NTM1NTA2LAogICJleHBpcmVzIjogIjIwMjctMTItMjlUMDk6MTE6NDZaIiwKICAicmVkaXJlY3RfaG9zdHMiOiBbCiAgICAiZ2l0aHViLmNvbSIsCiAgICAicmVsZWFzZS1hc3NldHMuZ2l0aHVidXNlcmNvbnRlbnQuY29tIgogIF0sCiAgInBhY2thZ2VzIjogW10KfQ==',
);
const signature = {
  'key_id': '13b025e468e0e772',
  'algorithm': 'ed25519',
  'signature': 'Q8w5PnqkBGHJt2xTSrff8fvuX0+zxYgFQPmOErN/nLGfdy0Kc1pJ1atrN4jIdSL2yeJ+ectm7jRED+lMr1PMCg==',
};

void main() {
  const catalog = SignedDocument.catalog;
  for (final (situation, keys, document, bytes, signatures, valid)
      in <(String, List<TrustedKey>, SignedDocument, List<int>, Object?, bool)>[
        ('the script', [key], catalog, contents, [signature], true),
        (
          'one of two keys',
          [otherKey, key],
          catalog,
          contents,
          [signature],
          true,
        ),
        (
          'a key beside an unknown one',
          [key],
          catalog,
          contents,
          [
            {'key_id': '0' * 16, 'algorithm': 'ml-dsa-65', 'signature': 'AAAA'},
            signature,
          ],
          true,
        ),
        ('another key', [otherKey], catalog, contents, [signature], false),
        ('no trusted key', [], catalog, contents, [signature], false),
        ('nobody', [key], catalog, contents, <Object?>[], false),
        (
          'a key that signed other bytes',
          [key],
          catalog,
          [...contents, 32],
          [signature],
          false,
        ),
        (
          'a key that signed another kind of document',
          [key],
          SignedDocument.package,
          contents,
          [signature],
          false,
        ),
        for (final broken in ['AAAA', 'not base64', ''])
          (
            'a broken signature "$broken"',
            [key],
            catalog,
            contents,
            [
              {...signature, 'signature': broken},
            ],
            false,
          ),
        ('something else than a list', [key], catalog, contents, 'x', false),
      ]) {
    test('signed by $situation: ${valid ? 'accepted' : 'refused'}', () async {
      expect(await isSignedBy(keys, document, bytes, signatures), valid);
    });
  }
}
