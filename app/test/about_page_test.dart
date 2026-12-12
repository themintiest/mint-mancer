import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

void main() {
  Future<void> pumpAbout(WidgetTester tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('About'),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('the version shown is the version in pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([^+\s]+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(appVersion, version);
  });

  for (final name in ['LICENSE', 'LICENSE-ADDITIONAL-PERMISSION.md']) {
    test('the bundled $name is the repository’s', () {
      expect(
        File('assets/legal/$name').readAsStringSync(),
        File('../$name').readAsStringSync(),
      );
    });
  }

  testWidgets('shows the App, its version and the legal notices', (
    tester,
  ) async {
    await pumpAbout(tester);

    expect(find.text('MintMancer'), findsOneWidget);
    expect(find.text('Version 1.0.0'), findsOneWidget);
    expect(
      find.text('AI image upscaling that runs entirely on your computer.'),
      findsOneWidget,
    );
    expect(find.text('© 2026 The MintMancer contributors'), findsOneWidget);
    expect(find.textContaining('ABSOLUTELY NO WARRANTY'), findsOneWidget);
    expect(
      find.textContaining('version 3 or (at your option) any later version'),
      findsOneWidget,
    );
    expect(find.textContaining('NVIDIA CUDA libraries'), findsOneWidget);
    expect(find.text('View license'), findsOneWidget);
    expect(find.text('Third-party licenses'), findsOneWidget);
  });

  testWidgets('View license shows the GPL with the CUDA permission', (
    tester,
  ) async {
    await pumpAbout(tester);

    await tester.tap(find.text('View license'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text('GNU General Public License v3.0'), findsOneWidget);
    final text = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.textContaining('GNU GENERAL PUBLIC LICENSE'),
    );
    final shown = tester.widget<Text>(text).data!;
    expect(shown, contains('GNU GENERAL PUBLIC LICENSE'));
    expect(shown, contains('Version 3, 29 June 2007'));
    expect(
      shown,
      contains('Additional permission under GNU GPL version 3 section 7'),
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Third-party licenses lists the bundled notices', (tester) async {
    await pumpAbout(tester);

    await tester.tap(find.text('Third-party licenses'));
    // The license page collects the licenses outside the test's fake clock.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    // Flutter adds the Dart packages' licenses in a real build only.
    expect(find.byType(LicensePage), findsOneWidget);
    for (final package in [
      'PyTorch',
      'Real-ESRGAN',
      'RealESRGAN_x4plus',
      'BasicSR',
      'SPAN',
      'Be Vietnam Pro',
      'Python',
    ]) {
      expect(find.text(package), findsWidgets, reason: package);
    }
  });
}
