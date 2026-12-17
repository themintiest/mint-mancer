import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mintmancer/src/theme/app_colors.dart';
import 'package:mintmancer/src/theme/design_tokens.dart';

export 'package:mintmancer/src/theme/app_colors.dart';

/// The bundled font. It covers Vietnamese, including stacked diacritics.
const appFontFamily = 'Be Vietnam Pro';

/// The App's theme for the Light color scheme.
final ThemeData lightTheme = _theme(lightColorScheme, lightAppColors);

/// The App's theme for the Dark color scheme.
final ThemeData darkTheme = _theme(darkColorScheme, darkAppColors);

ThemeData _theme(ColorScheme colorScheme, AppColors appColors) => ThemeData(
  colorScheme: colorScheme,
  scaffoldBackgroundColor: appColors.windowBackground,
  fontFamily: appFontFamily,
  extensions: [appColors],
  filledButtonTheme: const FilledButtonThemeData(style: _controlStyle),
  textButtonTheme: const TextButtonThemeData(style: _controlStyle),
  elevatedButtonTheme: const ElevatedButtonThemeData(style: _controlStyle),
  outlinedButtonTheme: const OutlinedButtonThemeData(style: _controlStyle),
  iconButtonTheme: const IconButtonThemeData(style: _controlStyle),
  menuButtonTheme: const MenuButtonThemeData(style: _controlStyle),
);

/// Keeps every button's label out of text selection, so dragging on a button
/// selects nothing even inside a selectable area.
const _controlStyle = ButtonStyle(foregroundBuilder: _unselectable);

Widget _unselectable(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => SelectionContainer.disabled(child: child ?? const SizedBox.shrink());

/// Adds the bundled font's license to the App's license page.
void registerFontLicense() {
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString(
      'assets/fonts/BeVietnamPro/OFL.txt',
      // Read only when the license page opens: no need to keep it.
      cache: false,
    );
    yield LicenseEntryWithLineBreaks([appFontFamily], text);
  });
}
