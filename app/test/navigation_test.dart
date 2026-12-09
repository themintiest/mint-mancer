import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

/// The navigation rail.
Finder get rail => find.byKey(const ValueKey('navigation-rail'));

Finder railEntry(String label) =>
    find.descendant(of: rail, matching: find.text(label));

/// Whether the rail shows [label] as the selected entry.
bool isSelected(WidgetTester tester, String label) =>
    isSemantics(isSelected: true)
        .matches(tester.getSemantics(railEntry(label)), {});

void main() {
  void useEnglish(WidgetTester tester) {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }

  testWidgets('the rail has the Image Workspace, then Settings and About', (
    tester,
  ) async {
    useEnglish(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    expect(railEntry('Image'), findsOneWidget);
    expect(railEntry('Settings'), findsOneWidget);
    expect(railEntry('About'), findsOneWidget);
    final top = tester.getTopLeft(railEntry('Image')).dy;
    final settings = tester.getTopLeft(railEntry('Settings')).dy;
    final about = tester.getTopLeft(railEntry('About')).dy;
    expect(top, lessThan(settings));
    expect(settings, lessThan(about));
    // Settings and About sit at the bottom of the window.
    expect(about, greaterThan(defaultWindowSize.height - 150));
  });

  testWidgets('the rail is 88 px wide', (tester) async {
    useEnglish(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    expect(tester.getSize(rail).width, 88);
  });

  testWidgets('opens in the Image Workspace', (tester) async {
    useEnglish(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    expect(find.text('Drop an image here'), findsOneWidget);
    expect(isSelected(tester, 'Image'), isTrue);
    expect(isSelected(tester, 'Settings'), isFalse);
  });

  testWidgets('moves between the Workspace, Settings and About', (
    tester,
  ) async {
    useEnglish(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    await tester.tap(railEntry('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Color scheme'), findsOneWidget);
    expect(find.text('Drop an image here'), findsNothing);
    expect(isSelected(tester, 'Settings'), isTrue);

    await tester.tap(railEntry('About'));
    await tester.pumpAndSettle();
    expect(find.text('Version 1.0.0'), findsOneWidget);
    expect(find.text('Color scheme'), findsNothing);
    expect(isSelected(tester, 'About'), isTrue);

    await tester.tap(railEntry('Image'));
    await tester.pumpAndSettle();
    expect(find.text('Drop an image here'), findsOneWidget);
    expect(isSelected(tester, 'Image'), isTrue);
  });

  testWidgets('keeps the chosen image while Settings is open', (tester) async {
    useEnglish(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
    await dropFiles(tester, [r'C:\Pictures\beach_sunset.jpg']);

    await tester.tap(railEntry('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(railEntry('Image'));
    await tester.pumpAndSettle();

    expect(find.text('beach_sunset.jpg'), findsOneWidget);
  });

  testWidgets('the settings file records the last-used Workspace', (
    tester,
  ) async {
    useEnglish(tester);
    final file = tempSettingsFile();
    final settings = await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    await tester.tap(railEntry('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(railEntry('Image'));
    await tester.pumpAndSettle();
    await setColorScheme(tester, settings, ColorSchemePreference.dark);
    await closeApp(tester);

    final saved = (await tester.runAsync(file.readAsString))!;
    expect(jsonDecode(saved), containsPair('last_workspace', 'image'));
  });

  testWidgets('opens in the last-used Workspace, never Settings or About', (
    tester,
  ) async {
    useEnglish(tester);
    final file = tempSettingsFile();
    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );
    await tester.tap(railEntry('About'));
    await tester.pumpAndSettle();
    await closeApp(tester);

    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    expect(find.text('Drop an image here'), findsOneWidget);
    expect(isSelected(tester, 'Image'), isTrue);
  });

  testWidgets('opens in the Image Workspace when the saved one is unknown', (
    tester,
  ) async {
    useEnglish(tester);
    final file = tempSettingsFile();
    await tester.runAsync(() async {
      await file.parent.create(recursive: true);
      await file.writeAsString(
        '{"language": "english", "last_workspace": "video"}',
      );
    });

    await pumpApp(
      tester,
      FakeEngine(hello: helloResult()).start,
      settingsFile: file,
    );

    expect(find.text('Drop an image here'), findsOneWidget);
  });
}
