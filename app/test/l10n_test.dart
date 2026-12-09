// Every language has every string: app_en.arb is the template, and each other
// ARB file must translate all of its keys, with the same placeholders, and no
// keys the template doesn't have.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const arbDir = 'lib/src/l10n';
const templateFile = 'app_en.arb';

Map<String, Object?> readArb(String name) =>
    jsonDecode(File('$arbDir/$name').readAsStringSync())
        as Map<String, Object?>;

/// The message keys of an ARB file, without `@@locale` and `@key` metadata.
Set<String> messageKeys(Map<String, Object?> arb) =>
    arb.keys.where((key) => !key.startsWith('@')).toSet();

/// The `{name}` placeholders in a message, ignoring ICU plural and select
/// branches.
Set<String> placeholders(String message) =>
    RegExp(r'\{(\w+)[},]').allMatches(message).map((m) => m.group(1)!).toSet();

void main() {
  final template = readArb(templateFile);
  final translations = Directory(arbDir)
      .listSync()
      .whereType<File>()
      .map((f) => f.uri.pathSegments.last)
      .where((name) => name.endsWith('.arb') && name != templateFile)
      .toList();

  test('there is a Vietnamese translation', () {
    expect(translations, contains('app_vi.arb'));
  });

  for (final name in translations) {
    group(name, () {
      final arb = readArb(name);

      test('has every key of the template', () {
        expect(
          messageKeys(template).difference(messageKeys(arb)),
          isEmpty,
          reason: 'Translate these keys in $name',
        );
      });

      test('has no key the template lacks', () {
        expect(
          messageKeys(arb).difference(messageKeys(template)),
          isEmpty,
          reason: 'Remove these keys from $name, or add them to $templateFile',
        );
      });

      test('uses the same placeholders as the template', () {
        final mismatched = [
          for (final key in messageKeys(
            template,
          ).intersection(messageKeys(arb)))
            if (!setEquals(
              placeholders(template[key]! as String),
              placeholders(arb[key]! as String),
            ))
              key,
        ];
        expect(mismatched, isEmpty);
      });
    });
  }
}

bool setEquals(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);
