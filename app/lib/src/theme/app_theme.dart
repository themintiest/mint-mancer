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
);

/// Adds the bundled font's license to the App's license page.
void registerFontLicense() {
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString(
      'assets/fonts/BeVietnamPro/OFL.txt',
    );
    yield LicenseEntryWithLineBreaks([appFontFamily], text);
  });
}
