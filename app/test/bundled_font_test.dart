import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

const family = 'Be Vietnam Pro';
const fontFiles = [
  'BeVietnamPro-Regular.ttf',
  'BeVietnamPro-Medium.ttf',
  'BeVietnamPro-SemiBold.ttf',
  'BeVietnamPro-Bold.ttf',
];

/// Every Vietnamese letter, lowercase. Most vowels carry two stacked marks:
/// a circumflex, breve or horn plus a tone mark (ầ, ặ, ở, ữ, …).
const vietnameseLetters =
    'aàáảãạăằắẳẵặâầấẩẫậbcdđeèéẻẽẹêềếểễệghiìíỉĩịklmnoòóỏõọôồốổỗộơờớởỡợ'
    'pqrstuùúủũụưừứửữựvxyỳýỷỹỵ';

/// The combining marks, for text that arrives decomposed (NFD).
const combiningMarks = [
  0x0300, 0x0301, 0x0302, 0x0303, 0x0306, 0x0309, 0x031B, 0x0323, //
];

/// Precomposed letters with stacked marks, and the same letters decomposed.
const stacked = {
  'Ầ': 'Ầ',
  'Ặ': 'Ặ',
  'Ể': 'Ể',
  'Ỗ': 'Ỗ',
  'Ở': 'Ở',
  'Ự': 'Ự',
  'ẫ': 'ẫ',
  'ệ': 'ệ',
};

/// The code points a TrueType font maps to glyphs, from its `cmap` table
/// (format 4 and format 12 subtables).
Set<int> codePointsOf(ByteData font) {
  final tables = font.getUint16(4);
  var cmap = -1;
  for (var i = 0; i < tables; i++) {
    final record = 12 + 16 * i;
    if (font.getUint32(record) == 0x636D6170) {
      cmap = font.getUint32(record + 8);
    }
  }
  if (cmap < 0) throw const FormatException('no cmap table');

  final points = <int>{};
  final subtables = font.getUint16(cmap + 2);
  for (var i = 0; i < subtables; i++) {
    final at = cmap + font.getUint32(cmap + 4 + 8 * i + 4);
    switch (font.getUint16(at)) {
      case 4:
        final segments = font.getUint16(at + 6) ~/ 2;
        final ends = at + 14;
        final starts = ends + 2 * segments + 2;
        final deltas = starts + 2 * segments;
        final rangeOffsets = deltas + 2 * segments;
        for (var s = 0; s < segments; s++) {
          final end = font.getUint16(ends + 2 * s);
          final start = font.getUint16(starts + 2 * s);
          final delta = font.getUint16(deltas + 2 * s);
          final rangeAt = rangeOffsets + 2 * s;
          final rangeOffset = font.getUint16(rangeAt);
          for (var c = start; c <= end && c != 0xFFFF; c++) {
            final glyph = rangeOffset == 0
                ? (c + delta) & 0xFFFF
                : font.getUint16(rangeAt + rangeOffset + 2 * (c - start));
            if (glyph != 0) points.add(c);
          }
        }
      case 12:
        final groups = font.getUint32(at + 12);
        for (var g = 0; g < groups; g++) {
          final group = at + 16 + 12 * g;
          final start = font.getUint32(group);
          final end = font.getUint32(group + 4);
          for (var c = start; c <= end; c++) {
            points.add(c);
          }
        }
    }
  }
  return points;
}

Future<ByteData> loadFontFile(String name) =>
    rootBundle.load('assets/fonts/BeVietnamPro/$name');

/// Loads the bundled font into the test, which otherwise draws all text in
/// a placeholder font.
Future<void> loadBundledFont() async {
  final loader = FontLoader(family);
  for (final file in fontFiles) {
    loader.addFont(loadFontFile(file));
  }
  await loader.load();
}

double widthOf(String text) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: const TextStyle(fontFamily: family, fontSize: 40),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

void main() {
  setUpAll(loadBundledFont);

  for (final file in fontFiles) {
    test('$file has a glyph for every Vietnamese letter', () async {
      final points = codePointsOf(await loadFontFile(file));
      final letters = vietnameseLetters + vietnameseLetters.toUpperCase();
      final missing = [
        for (final rune in letters.runes)
          if (!points.contains(rune)) String.fromCharCode(rune),
        for (final mark in combiningMarks)
          if (!points.contains(mark)) 'U+${mark.toRadixString(16)}',
      ];
      expect(missing, isEmpty);
    });
  }

  test('decomposed stacked marks shape like the precomposed letters', () {
    for (final MapEntry(key: composed, value: decomposed) in stacked.entries) {
      expect(widthOf(decomposed), widthOf(composed), reason: composed);
    }
  });

  testWidgets('the App draws stacked diacritics in the bundled font', (
    tester,
  ) async {
    const name = 'Bộ xử lý ẦẶỂỖỞỰ ầặểỗởự';
    final engine = FakeEngine(
      hello: helloResult(
        devices: [
          {...usableGpu, 'name': name},
          cpu,
        ],
      ),
    );
    final settings = await pumpApp(tester, engine.start);
    await setColorScheme(tester, settings, ColorSchemePreference.light);

    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(name), matching: find.byType(RichText)),
    );
    expect(paragraph.text.style?.fontFamily, family);
    await expectLater(
      find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
      matchesGoldenFile('goldens/stacked_diacritics.png'),
    );
  });
}
