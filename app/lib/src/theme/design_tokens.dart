// The App's colors, in two layers:
//
// 1. [Palette]: named raw colors. This is the only place in the App where a
//    color value appears. A name is a hue plus a tone, where 0 is black and
//    100 is white.
// 2. Roles: for each color scheme, every role points at one palette entry.
//    Roles that Material has go into a [ColorScheme]; the others go into
//    [AppColors].
//
// To rebrand the App, change the `mint` entries. Roles and widgets stay as
// they are. Widgets never use the palette: they read roles through
// `Theme.of(context).colorScheme` and `AppColors.of(context)`.
import 'package:flutter/material.dart';
import 'package:mintmancer/src/theme/app_colors.dart';

/// Named raw colors. Only the roles below use them.
abstract final class Palette {
  static const white = Color(0xFFFFFFFF);
  static const black = Color(0xFF000000);

  static const mint10 = Color(0xFF00382A);
  static const mint30 = Color(0xFF0F4F3C);
  static const mint40 = Color(0xFF18795C);
  static const mint80 = Color(0xFF5FD3A8);
  static const mint90 = Color(0xFFC6EEDD);

  static const sage20 = Color(0xFF1E352C);
  static const sage40 = Color(0xFF4C6359);
  static const sage80 = Color(0xFFB3CCC1);

  static const teal10 = Color(0xFF001F2B);
  static const teal20 = Color(0xFF003548);
  static const teal30 = Color(0xFF0E4D63);
  static const teal40 = Color(0xFF2F6F8A);
  static const teal80 = Color(0xFF8FCDE6);
  static const teal90 = Color(0xFFC4E7F5);

  static const red10 = Color(0xFF690005);
  static const red20 = Color(0xFF4A1410);
  static const red30 = Color(0xFF8C1D18);
  static const red40 = Color(0xFFAE2A22);
  static const red80 = Color(0xFFFFB4AB);
  static const red90 = Color(0xFFFFDAD5);
  static const red95 = Color(0xFFFDE2DF);

  static const amber20 = Color(0xFF3D2F0C);
  static const amber30 = Color(0xFF7A4F00);
  static const amber80 = Color(0xFFFFD27A);
  static const amber95 = Color(0xFFFFEFCC);

  static const neutral4 = Color(0xFF0F1412);
  static const neutral6 = Color(0xFF16201C);
  static const neutral8 = Color(0xFF18201C);
  static const neutral10 = Color(0xFF1B221F);
  static const neutral12 = Color(0xFF222B27);
  static const neutral18 = Color(0xFF2C3330);
  static const neutral20 = Color(0xFF2C3732);
  static const neutral40 = Color(0xFF56665F);
  static const neutral45 = Color(0xFF6B7F76);
  static const neutral50 = Color(0xFF768A82);
  static const neutral65 = Color(0xFF9CB0A7);
  static const neutral86 = Color(0xFFD6E2DC);
  static const neutral90 = Color(0xFFE3ECE7);
  static const neutral93 = Color(0xFFE8F0EC);
  static const neutral95 = Color(0xFFEEF5F1);
  static const neutral96 = Color(0xFFF3F7F5);

  static const checker20 = Color(0xFF2A2A2A);
  static const checker25 = Color(0xFF3A3A3A);
  static const checker86 = Color(0xFFDCDCDC);

  /// Black at 60% opacity.
  static const black60 = Color(0x99000000);
}

/// The Material roles of the Light color scheme.
const lightColorScheme = ColorScheme(
  brightness: Brightness.light,
  surface: Palette.white,
  surfaceContainer: Palette.neutral93,
  onSurface: Palette.neutral6,
  onSurfaceVariant: Palette.neutral40,
  outline: Palette.neutral50,
  outlineVariant: Palette.neutral86,
  primary: Palette.mint40,
  onPrimary: Palette.white,
  primaryContainer: Palette.mint90,
  onPrimaryContainer: Palette.mint10,
  secondary: Palette.sage40,
  onSecondary: Palette.white,
  secondaryContainer: Palette.mint90,
  onSecondaryContainer: Palette.mint10,
  tertiary: Palette.teal40,
  onTertiary: Palette.white,
  tertiaryContainer: Palette.teal90,
  onTertiaryContainer: Palette.teal10,
  error: Palette.red40,
  onError: Palette.white,
  errorContainer: Palette.red95,
  onErrorContainer: Palette.red30,
  inverseSurface: Palette.neutral18,
  onInverseSurface: Palette.neutral95,
  scrim: Palette.black,
  shadow: Palette.black,
);

/// The Material roles of the Dark color scheme.
const darkColorScheme = ColorScheme(
  brightness: Brightness.dark,
  surface: Palette.neutral8,
  surfaceContainer: Palette.neutral12,
  onSurface: Palette.neutral90,
  onSurfaceVariant: Palette.neutral65,
  outline: Palette.neutral45,
  outlineVariant: Palette.neutral20,
  primary: Palette.mint80,
  onPrimary: Palette.mint10,
  primaryContainer: Palette.mint30,
  onPrimaryContainer: Palette.mint90,
  secondary: Palette.sage80,
  onSecondary: Palette.sage20,
  secondaryContainer: Palette.mint30,
  onSecondaryContainer: Palette.mint90,
  tertiary: Palette.teal80,
  onTertiary: Palette.teal20,
  tertiaryContainer: Palette.teal30,
  onTertiaryContainer: Palette.teal90,
  error: Palette.red80,
  onError: Palette.red10,
  errorContainer: Palette.red20,
  onErrorContainer: Palette.red90,
  inverseSurface: Palette.neutral90,
  onInverseSurface: Palette.neutral10,
  scrim: Palette.black,
  shadow: Palette.black,
);

/// The App's own roles in the Light color scheme.
const lightAppColors = AppColors(
  windowBackground: Palette.neutral96,
  warning: Palette.amber30,
  warningContainer: Palette.amber95,
  onWarningContainer: Palette.amber30,
  success: Palette.mint40,
  sliderDivider: Palette.white,
  sliderKnob: Palette.white,
  onSliderKnob: Palette.neutral6,
  checkerLight: Palette.white,
  checkerDark: Palette.checker86,
  previewLabel: Palette.black60,
  onPreviewLabel: Palette.white,
);

/// The App's own roles in the Dark color scheme.
///
/// The split slider and the Preview labels sit on the user's image, so they
/// are the same as in Light.
const darkAppColors = AppColors(
  windowBackground: Palette.neutral4,
  warning: Palette.amber80,
  warningContainer: Palette.amber20,
  onWarningContainer: Palette.amber80,
  success: Palette.mint80,
  sliderDivider: Palette.white,
  sliderKnob: Palette.white,
  onSliderKnob: Palette.neutral6,
  checkerLight: Palette.checker25,
  checkerDark: Palette.checker20,
  previewLabel: Palette.black60,
  onPreviewLabel: Palette.white,
);
