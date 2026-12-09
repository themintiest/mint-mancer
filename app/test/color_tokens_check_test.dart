// Static check that every App color comes from the design tokens
// (see "Colors" in .claude/rules/architecture.md).
//
// This test reads source files as text; it does not run App code.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The folder that holds the palette and the roles, relative to lib/.
const themeFolder = 'src/theme/';

/// Ways of writing a color value. `Colors.transparent` is allowed.
final _rawColorPatterns = [
  RegExp(r'\bColor\s*\('),
  RegExp(r'\bColor\s*\.\s*(fromARGB|fromRGBO|from)\b'),
  RegExp(r'\bColors\s*\.\s*(?!transparent\b)\w+'),
  RegExp(r'\bCupertinoColors\s*\.'),
];

/// Ways of reaching the palette: its class, or the file that defines it.
final _palettePatterns = [
  RegExp(r'\bPalette\b'),
  RegExp(r'''['"]package:mintmancer/src/theme/design_tokens\.dart['"]'''),
];

final _comments = RegExp(r'//[^\n]*|/\*.*?\*/', dotAll: true);

/// Each color the code in [sourcesByPath] (keyed by path relative to lib/)
/// writes outside [themeFolder], as `path:line: match`.
List<String> colorViolations(Map<String, String> sourcesByPath) => [
  for (final MapEntry(key: path, value: source) in sourcesByPath.entries)
    if (!path.startsWith(themeFolder))
      for (final (number, line) in _codeLines(source))
        for (final pattern in [..._rawColorPatterns, ..._palettePatterns])
          for (final match in pattern.allMatches(line))
            '$path:$number: ${match.group(0)}',
];

/// The source's lines with comments blanked out, numbered from 1.
Iterable<(int, String)> _codeLines(String source) => source
    .replaceAllMapped(
      _comments,
      (m) => m.group(0)!.replaceAll(RegExp(r'.'), ' '),
    )
    .split('\n')
    .indexed
    .map((e) => (e.$1 + 1, e.$2));

void main() {
  test('App code takes every color from the design tokens', () {
    final lib = Directory('lib');
    final sources = {
      for (final file in lib.listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart'))
          file.path.replaceAll(r'\', '/').substring(lib.path.length + 1): file
              .readAsStringSync(),
    };
    expect(sources, isNotEmpty);
    expect(colorViolations(sources), isEmpty);
  });

  group('the color check', () {
    const widget = 'src/ui/shell/some_widget.dart';

    test('fails a hardcoded color in a widget', () {
      expect(
        colorViolations({
          widget: '''
            final a = Color(0xFF18795C);
            final b = const Color.fromARGB(255, 0, 0, 0);
            final c = Color.fromRGBO(0, 0, 0, 1);
            final d = Colors.red;
            final e = Colors.grey.shade200;
          ''',
        }),
        hasLength(5),
      );
    });

    test('fails a palette reference in a widget', () {
      expect(
        colorViolations({
          widget: '''
            import 'package:mintmancer/src/theme/design_tokens.dart';
            final a = Palette.mint40;
          ''',
        }),
        hasLength(2),
      );
    });

    test('passes roles, Colors.transparent and comments', () {
      expect(
        colorViolations({
          widget: '''
            import 'package:mintmancer/src/theme/app_theme.dart';
            // Not Colors.red or Palette.mint40: a role.
            final a = Theme.of(context).colorScheme.primary;
            final b = AppColors.of(context).warning;
            final c = Colors.transparent;
            final d = ColorScheme.of(context).surface;
          ''',
        }),
        isEmpty,
      );
    });

    test('passes colors in the theme folder', () {
      expect(
        colorViolations({
          '${themeFolder}design_tokens.dart':
              'abstract final class Palette { static const white = '
              'Color(0xFFFFFFFF); }',
        }),
        isEmpty,
      );
    });
  });
}
