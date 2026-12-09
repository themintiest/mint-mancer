import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

void main() {
  Future<SettingsCubit> pumpSettings(WidgetTester tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final settings = await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('Settings'),
      ),
    );
    await tester.pumpAndSettle();
    return settings;
  }

  /// Applies a change made on screen and waits for it to be saved.
  Future<void> settle(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the language and color scheme controls', (tester) async {
    await pumpSettings(tester);

    expect(find.text('Settings'), findsWidgets);
    expect(find.text('Language'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Color scheme'), findsOneWidget);
    expect(find.byType(DropdownButton<LanguagePreference>), findsOneWidget);
    expect(find.byType(SegmentedButton<ColorSchemePreference>), findsOneWidget);
    expect(find.text('System default'), findsNWidgets(2));
    expect(find.text('Light'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
  });

  testWidgets('the language dropdown switches the language at once', (
    tester,
  ) async {
    final settings = await pumpSettings(tester);

    await tester.tap(find.byType(DropdownButton<LanguagePreference>));
    await tester.pumpAndSettle();
    expect(find.text('English'), findsWidgets);
    await tester.tap(find.text('Tiếng Việt').last);
    await settle(tester);

    expect(settings.state.language, LanguagePreference.vietnamese);
    expect(find.text('Ngôn ngữ'), findsOneWidget);
    expect(find.text('Cài đặt'), findsWidgets);
  });

  testWidgets('the color scheme control switches the scheme at once', (
    tester,
  ) async {
    final settings = await pumpSettings(tester);
    Brightness brightness() =>
        Theme.of(tester.element(find.text('Color scheme'))).brightness;
    expect(brightness(), Brightness.light);

    await tester.tap(find.text('Dark'));
    await settle(tester);

    expect(settings.state.colorScheme, ColorSchemePreference.dark);
    expect(brightness(), Brightness.dark);
  });

  testWidgets('the controls show the saved choices', (tester) async {
    final settings = await pumpSettings(tester);
    await setLanguage(tester, settings, LanguagePreference.english);
    await setColorScheme(tester, settings, ColorSchemePreference.dark);

    final dropdown = tester.widget<DropdownButton<LanguagePreference>>(
      find.byType(DropdownButton<LanguagePreference>),
    );
    expect(dropdown.value, LanguagePreference.english);
    final segments = tester.widget<SegmentedButton<ColorSchemePreference>>(
      find.byType(SegmentedButton<ColorSchemePreference>),
    );
    expect(segments.selected, {ColorSchemePreference.dark});
  });
}
