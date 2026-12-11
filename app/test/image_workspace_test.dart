import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

const beach = r'C:\Users\Test\Pictures\beach_sunset.jpg';
const cat = r'C:\Users\Test\Pictures\cat.png';
const multipleFilesToast =
    'MintMancer works on one image at a time. Drop a single image.';

void main() {
  Future<void> pumpEnglishApp(WidgetTester tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
  }

  Future<void> openRailEntry(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the empty state offers a drop target and a file picker', (
    tester,
  ) async {
    await pumpEnglishApp(tester);

    expect(find.text('Drop an image here'), findsOneWidget);
    expect(find.text('or'), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, 'Choose an image…'),
      findsOneWidget,
    );
    expect(
      find.text('PNG, JPEG or WebP · one image at a time'),
      findsOneWidget,
    );
    expect(find.text('No image chosen yet'), findsOneWidget);
  });

  testWidgets('the Engine status stays visible beside the empty state', (
    tester,
  ) async {
    await pumpEnglishApp(tester);

    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
    expect(find.text('Drop an image here'), findsOneWidget);
  });

  testWidgets('dropping one file chooses it', (tester) async {
    await pumpEnglishApp(tester);

    await dropFiles(tester, [beach]);

    expect(find.text('beach_sunset.jpg'), findsOneWidget);
    expect(find.text('Drop an image here'), findsNothing);
    expect(find.text('No image chosen yet'), findsNothing);
  });

  testWidgets('dropping several files refuses them all with a message', (
    tester,
  ) async {
    await pumpEnglishApp(tester);

    await dropFiles(tester, [beach, cat]);

    expect(find.text(multipleFilesToast), findsOneWidget);
    expect(find.text('Drop an image here'), findsOneWidget);
    expect(find.text('beach_sunset.jpg'), findsNothing);
    expect(find.text('cat.png'), findsNothing);
  });

  testWidgets('dropping several files keeps the chosen image', (tester) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [beach]);

    await dropFiles(tester, [cat, beach]);

    expect(find.text(multipleFilesToast), findsOneWidget);
    expect(find.text('beach_sunset.jpg'), findsOneWidget);
    expect(find.text('Replace the current image?'), findsNothing);
  });

  testWidgets('the message about several files goes away by itself', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [beach, cat]);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    expect(find.text(multipleFilesToast), findsNothing);
  });

  testWidgets('dropping onto a chosen image asks before replacing it', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [beach]);

    await dropFiles(tester, [cat]);
    expect(find.text('Replace the current image?'), findsOneWidget);
    expect(
      find.text(
        'cat.png will replace beach_sunset.jpg. Your settings are kept.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Replace the current image?'), findsNothing);
    expect(find.text('beach_sunset.jpg'), findsOneWidget);

    await dropFiles(tester, [cat]);
    await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
    await tester.pumpAndSettle();
    expect(find.text('cat.png'), findsOneWidget);
    expect(find.text('beach_sunset.jpg'), findsNothing);
  });

  testWidgets('Esc closes the Replace dialog and keeps the image', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [beach]);
    await dropFiles(tester, [cat]);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('Replace the current image?'), findsNothing);
    expect(find.text('beach_sunset.jpg'), findsOneWidget);
  });

  for (final page in ['Settings', 'About']) {
    testWidgets('a drop on $page opens the Image Workspace with the image', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await openRailEntry(tester, page);

      await dropFiles(tester, [beach]);

      expect(find.text('beach_sunset.jpg'), findsOneWidget);
      expect(find.text('Color scheme'), findsNothing);
      expect(find.text('Version 1.0.0'), findsNothing);
    });
  }

  testWidgets('dragging files over the window highlights the drop target', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    final target = find.byKey(const ValueKey('drop-target'));
    Color fill() =>
        (tester.widget<AnimatedContainer>(target).decoration! as BoxDecoration)
            .color!;
    final idle = fill();

    await dragFilesOver(tester);
    await tester.pumpAndSettle();
    expect(fill(), isNot(idle));

    await dragFilesAway(tester);
    await tester.pumpAndSettle();
    expect(fill(), idle);
  });

  testWidgets('Choose an image… opens the Windows Open dialog for images', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    final calls = answerOpenDialog(tester, beach);

    await tester.tap(find.text('Choose an image…'));
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    final arguments = calls.single.arguments as Map<Object?, Object?>;
    expect(arguments['multiple'], isFalse);
    final groups = arguments['acceptedTypeGroups']! as List<Object?>;
    final extensions = {
      for (final group in groups)
        ...((group! as Map<Object?, Object?>)['extensions']! as List<Object?>),
    };
    expect(extensions, containsAll(['png', 'jpg', 'jpeg', 'webp']));
    expect(find.text('beach_sunset.jpg'), findsOneWidget);
  });

  testWidgets('cancelling the Open dialog changes nothing', (tester) async {
    await pumpEnglishApp(tester);
    answerOpenDialog(tester, null);

    await tester.tap(find.text('Choose an image…'));
    await tester.pumpAndSettle();

    expect(find.text('Drop an image here'), findsOneWidget);
  });

  testWidgets('Ctrl+O opens the Open dialog', (tester) async {
    await pumpEnglishApp(tester);
    final calls = answerOpenDialog(tester, beach);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    expect(find.text('beach_sunset.jpg'), findsOneWidget);
  });

  testWidgets('choosing another image with Ctrl+O asks before replacing', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [beach]);
    answerOpenDialog(tester, cat);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text('Replace the current image?'), findsOneWidget);
  });
}
