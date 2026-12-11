import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/theme/app_colors.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

/// Every role in each color scheme, as (Light, Dark) ARGB values. These are
/// the approved design values: a role that drifts from them fails here.
const expectedRoles = <String, (int, int)>{
  // Material ColorScheme.
  'surface': (0xFFFFFFFF, 0xFF18201C),
  'surfaceContainer': (0xFFE8F0EC, 0xFF222B27),
  'onSurface': (0xFF16201C, 0xFFE3ECE7),
  'onSurfaceVariant': (0xFF56665F, 0xFF9CB0A7),
  'outline': (0xFF768A82, 0xFF6B7F76),
  'outlineVariant': (0xFFD6E2DC, 0xFF2C3732),
  'primary': (0xFF18795C, 0xFF5FD3A8),
  'onPrimary': (0xFFFFFFFF, 0xFF00382A),
  'primaryContainer': (0xFFC6EEDD, 0xFF0F4F3C),
  'onPrimaryContainer': (0xFF00382A, 0xFFC6EEDD),
  'secondary': (0xFF4C6359, 0xFFB3CCC1),
  'onSecondary': (0xFFFFFFFF, 0xFF1E352C),
  'secondaryContainer': (0xFFC6EEDD, 0xFF0F4F3C),
  'onSecondaryContainer': (0xFF00382A, 0xFFC6EEDD),
  'tertiary': (0xFF2F6F8A, 0xFF8FCDE6),
  'onTertiary': (0xFFFFFFFF, 0xFF003548),
  'tertiaryContainer': (0xFFC4E7F5, 0xFF0E4D63),
  'onTertiaryContainer': (0xFF001F2B, 0xFFC4E7F5),
  'error': (0xFFAE2A22, 0xFFFFB4AB),
  'onError': (0xFFFFFFFF, 0xFF690005),
  'errorContainer': (0xFFFDE2DF, 0xFF4A1410),
  'onErrorContainer': (0xFF8C1D18, 0xFFFFDAD5),
  'inverseSurface': (0xFF2C3330, 0xFFE3ECE7),
  'onInverseSurface': (0xFFEEF5F1, 0xFF1B221F),
  'scrim': (0xFF000000, 0xFF000000),
  'shadow': (0xFF000000, 0xFF000000),
  // AppColors.
  'windowBackground': (0xFFF3F7F5, 0xFF0F1412),
  'warning': (0xFF7A4F00, 0xFFFFD27A),
  'warningContainer': (0xFFFFEFCC, 0xFF3D2F0C),
  'onWarningContainer': (0xFF7A4F00, 0xFFFFD27A),
  'success': (0xFF18795C, 0xFF5FD3A8),
  'sliderDivider': (0xFFFFFFFF, 0xFFFFFFFF),
  'sliderKnob': (0xFFFFFFFF, 0xFFFFFFFF),
  'onSliderKnob': (0xFF16201C, 0xFF16201C),
  'checkerLight': (0xFFFFFFFF, 0xFF3A3A3A),
  'checkerDark': (0xFFDCDCDC, 0xFF2A2A2A),
  'previewLabel': (0x99000000, 0x99000000),
  'onPreviewLabel': (0xFFFFFFFF, 0xFFFFFFFF),
};

/// Text pairs that need 4.5:1 (WCAG 2.1 AA), as (foreground, background).
const textPairs = [
  ('onSurface', 'surface'),
  ('onSurface', 'windowBackground'),
  ('onSurface', 'surfaceContainer'),
  ('onSurfaceVariant', 'surface'),
  ('onSurfaceVariant', 'windowBackground'),
  ('onSurfaceVariant', 'surfaceContainer'),
  ('primary', 'surface'),
  ('primary', 'windowBackground'),
  ('onPrimary', 'primary'),
  ('onPrimaryContainer', 'primaryContainer'),
  ('onSecondary', 'secondary'),
  ('onSecondaryContainer', 'secondaryContainer'),
  ('onTertiary', 'tertiary'),
  ('onTertiaryContainer', 'tertiaryContainer'),
  ('onError', 'error'),
  ('onErrorContainer', 'errorContainer'),
  ('error', 'surface'),
  ('onWarningContainer', 'warningContainer'),
  ('onInverseSurface', 'inverseSurface'),
  ('success', 'surface'),
];

/// Control-boundary pairs that need 3:1.
const boundaryPairs = [
  ('outline', 'surface'),
  ('outline', 'windowBackground'),
  ('outline', 'surfaceContainer'),
];

/// Every role of the Theme the App shows, by name.
Map<String, Color> rolesOnScreen(WidgetTester tester) {
  final context = tester.element(find.byType(Scaffold).first);
  final s = Theme.of(context).colorScheme;
  final a = AppColors.of(context);
  return {
    'surface': s.surface,
    'surfaceContainer': s.surfaceContainer,
    'onSurface': s.onSurface,
    'onSurfaceVariant': s.onSurfaceVariant,
    'outline': s.outline,
    'outlineVariant': s.outlineVariant,
    'primary': s.primary,
    'onPrimary': s.onPrimary,
    'primaryContainer': s.primaryContainer,
    'onPrimaryContainer': s.onPrimaryContainer,
    'secondary': s.secondary,
    'onSecondary': s.onSecondary,
    'secondaryContainer': s.secondaryContainer,
    'onSecondaryContainer': s.onSecondaryContainer,
    'tertiary': s.tertiary,
    'onTertiary': s.onTertiary,
    'tertiaryContainer': s.tertiaryContainer,
    'onTertiaryContainer': s.onTertiaryContainer,
    'error': s.error,
    'onError': s.onError,
    'errorContainer': s.errorContainer,
    'onErrorContainer': s.onErrorContainer,
    'inverseSurface': s.inverseSurface,
    'onInverseSurface': s.onInverseSurface,
    'scrim': s.scrim,
    'shadow': s.shadow,
    'windowBackground': a.windowBackground,
    'warning': a.warning,
    'warningContainer': a.warningContainer,
    'onWarningContainer': a.onWarningContainer,
    'success': a.success,
    'sliderDivider': a.sliderDivider,
    'sliderKnob': a.sliderKnob,
    'onSliderKnob': a.onSliderKnob,
    'checkerLight': a.checkerLight,
    'checkerDark': a.checkerDark,
    'previewLabel': a.previewLabel,
    'onPreviewLabel': a.onPreviewLabel,
  };
}

Map<String, int> expected(Brightness brightness) => {
  for (final MapEntry(key: role, value: (light, dark)) in expectedRoles.entries)
    role: brightness == Brightness.light ? light : dark,
};

Map<String, int> argb(Map<String, Color> roles) => {
  for (final MapEntry(:key, :value) in roles.entries) key: value.toARGB32(),
};

/// The background color the App paints behind its pages.
Color windowColor(WidgetTester tester) => tester
    .widget<Material>(
      find
          .descendant(
            of: find.byType(Scaffold).first,
            matching: find.byType(Material),
          )
          .first,
    )
    .color!;

double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void setWindowsBrightness(WidgetTester tester, Brightness brightness) {
  tester.platformDispatcher.platformBrightnessTestValue = brightness;
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
}

/// Pumps the App with Windows in [windows] mode and the color scheme set to
/// [colorScheme].
Future<SettingsCubit> pumpAppWith(
  WidgetTester tester, {
  ColorSchemePreference colorScheme = ColorSchemePreference.system,
  Brightness windows = Brightness.light,
  File? settingsFile,
}) async {
  setWindowsBrightness(tester, windows);
  final settings = await pumpApp(
    tester,
    FakeEngine(hello: helloResult()).start,
    settingsFile: settingsFile,
  );
  await setColorScheme(tester, settings, colorScheme);
  return settings;
}

void main() {
  for (final brightness in Brightness.values) {
    final name = brightness == Brightness.light ? 'Light' : 'Dark';
    final colorScheme = brightness == Brightness.light
        ? ColorSchemePreference.light
        : ColorSchemePreference.dark;

    testWidgets('the $name color scheme has the approved roles', (
      tester,
    ) async {
      await pumpAppWith(tester, colorScheme: colorScheme);

      expect(argb(rolesOnScreen(tester)), expected(brightness));
      expect(
        windowColor(tester).toARGB32(),
        expected(brightness)['windowBackground'],
      );
    });

    testWidgets('the $name color scheme meets WCAG AA contrast', (
      tester,
    ) async {
      await pumpAppWith(tester, colorScheme: colorScheme);
      final roles = rolesOnScreen(tester);

      for (final (pairs, minimum) in [(textPairs, 4.5), (boundaryPairs, 3.0)]) {
        for (final (fg, bg) in pairs) {
          expect(
            contrast(roles[fg]!, roles[bg]!),
            greaterThanOrEqualTo(minimum),
            reason: '$fg on $bg',
          );
        }
      }
    });
  }

  testWidgets('System default follows Windows', (tester) async {
    await pumpAppWith(tester, windows: Brightness.dark);
    expect(argb(rolesOnScreen(tester)), expected(Brightness.dark));

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(argb(rolesOnScreen(tester)), expected(Brightness.light));
  });

  testWidgets('Light and Dark override Windows', (tester) async {
    await pumpAppWith(
      tester,
      colorScheme: ColorSchemePreference.light,
      windows: Brightness.dark,
    );
    expect(argb(rolesOnScreen(tester)), expected(Brightness.light));
  });

  testWidgets('switching the color scheme restyles the App at once', (
    tester,
  ) async {
    final settings = await pumpAppWith(tester);
    expect(windowColor(tester).toARGB32(), 0xFFF3F7F5);

    await setColorScheme(tester, settings, ColorSchemePreference.dark);
    expect(argb(rolesOnScreen(tester)), expected(Brightness.dark));
    expect(windowColor(tester).toARGB32(), 0xFF0F1412);

    await setColorScheme(tester, settings, ColorSchemePreference.system);
    expect(argb(rolesOnScreen(tester)), expected(Brightness.light));
  });

  testWidgets('remembers the color scheme after a restart', (tester) async {
    final file = tempSettingsFile();
    await pumpAppWith(
      tester,
      colorScheme: ColorSchemePreference.dark,
      settingsFile: file,
    );
    await closeApp(tester);

    setWindowsBrightness(tester, Brightness.light);
    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    expect(argb(rolesOnScreen(tester)), expected(Brightness.dark));
  });

  testWidgets('keeps the language when the color scheme changes', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final file = tempSettingsFile();
    final settings = await pumpAppWith(tester, settingsFile: file);
    await setLanguage(tester, settings, LanguagePreference.vietnamese);
    await setColorScheme(tester, settings, ColorSchemePreference.dark);
    await closeApp(tester);

    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    expect(find.text('Xử lý bằng'), findsOneWidget);
    expect(argb(rolesOnScreen(tester)), expected(Brightness.dark));
  });

  for (final (name, value) in [
    ('unknown', '"sepia"'),
    ('of the wrong type', '1'),
  ]) {
    testWidgets('follows Windows when the saved color scheme is $name', (
      tester,
    ) async {
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          '{"language": "vietnamese", "color_scheme": $value}',
        );
      });
      setWindowsBrightness(tester, Brightness.dark);

      await pumpApp(
        tester,
        FakeEngine(hello: helloResult()).start,
        settingsFile: file,
      );

      expect(argb(rolesOnScreen(tester)), expected(Brightness.dark));
      expect(find.text('Xử lý bằng'), findsOneWidget);
    });
  }
}
