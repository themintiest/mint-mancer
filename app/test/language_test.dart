import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

void main() {
  void setWindowsLanguage(WidgetTester tester, Locale locale) {
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }

  testWidgets('follows Windows when it is set to Vietnamese', (tester) async {
    setWindowsLanguage(tester, const Locale('vi', 'VN'));
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    expect(find.text('Thiết bị'), findsOneWidget);
    expect(find.text('Sẵn sàng · 12,0 GB'), findsOneWidget);
  });

  testWidgets('falls back to English for a language it does not offer', (
    tester,
  ) async {
    setWindowsLanguage(tester, const Locale('fr', 'FR'));
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    expect(find.text('Devices'), findsOneWidget);
  });

  testWidgets('switches language at once', (tester) async {
    setWindowsLanguage(tester, const Locale('en', 'US'));
    final settings = await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
    );
    expect(find.text('Devices'), findsOneWidget);

    await setLanguage(tester, settings, LanguagePreference.vietnamese);
    expect(find.text('Thiết bị'), findsOneWidget);

    await setLanguage(tester, settings, LanguagePreference.english);
    expect(find.text('Devices'), findsOneWidget);
  });

  testWidgets('a chosen language overrides Windows', (tester) async {
    setWindowsLanguage(tester, const Locale('vi', 'VN'));
    final settings = await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
    );

    await setLanguage(tester, settings, LanguagePreference.english);
    expect(find.text('Devices'), findsOneWidget);

    await setLanguage(tester, settings, LanguagePreference.system);
    expect(find.text('Thiết bị'), findsOneWidget);
  });

  testWidgets('remembers the language after a restart', (tester) async {
    setWindowsLanguage(tester, const Locale('en', 'US'));
    final file = tempSettingsFile();
    final settings = await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );
    await setLanguage(tester, settings, LanguagePreference.vietnamese);
    await closeApp(tester);

    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    expect(find.text('Thiết bị'), findsOneWidget);
  });

  for (final (name, content) in [
    ('is corrupt', '{"language": "vietnam'),
    ('is not a JSON object', '["vietnamese"]'),
    ('names an unknown language', '{"language": "klingon"}'),
    ('has a language of the wrong type', '{"language": 2}'),
  ]) {
    testWidgets('uses the default language when the settings file $name', (
      tester,
    ) async {
      setWindowsLanguage(tester, const Locale('en', 'US'));
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(content);
      });

      await pumpApp(
        tester,
        FakeEngine(hello: helloResult()).start,
        settingsFile: file,
      );

      expect(find.text('Devices'), findsOneWidget);
    });
  }

  testWidgets('replaces a corrupt settings file when the language changes', (
    tester,
  ) async {
    setWindowsLanguage(tester, const Locale('en', 'US'));
    final file = tempSettingsFile();
    await tester.runAsync(() async {
      await file.parent.create(recursive: true);
      await file.writeAsString('not json');
    });
    final settings = await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );
    await setLanguage(tester, settings, LanguagePreference.vietnamese);
    await closeApp(tester);

    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    expect(find.text('Thiết bị'), findsOneWidget);
  });
}
