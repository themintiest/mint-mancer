import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

/// In the Image Workspace, toasts show on the canvas and never cover the side
/// panel's buttons.
void main() {
  late ImageFiles images;
  late FakeEngine engine;

  setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);

  Future<void> pumpEnglishApp(WidgetTester tester, Size windowSize) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start, windowSize: windowSize);
  }

  Finder upscaleButton() => find.widgetWithText(FilledButton, 'Upscale');

  Rect toastRect(WidgetTester tester) => tester.getRect(find.byType(SnackBar));

  /// Upscales `beach.png` and Exports the result; the "Exported to" toast is
  /// then shown.
  Future<void> finishAndExport(WidgetTester tester) async {
    answerFileDialogs(
      tester,
      open: images.png('next.png', 600, 400),
      save: '${tempFolder().path}${Platform.pathSeparator}beach.png',
    );
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    engine.succeed();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export…'));
    await pumpUntilFound(tester, find.textContaining('Exported to'));
    expect(find.textContaining('Exported to'), findsOneWidget);
  }

  testWidgets('a toast the Workspace shows while Settings is open shows on '
      'Settings, and is gone once the Workspace is back', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    final engines = FakeEngines(
      () => FakeEngine(hello: helloResult(), hangsOnCancel: true),
    );
    await pumpApp(tester, engines.start);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();

    // The Engine doesn't answer the cancel; the App ends it after 5 s.
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('Language'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 4600));
    await tester.pumpAndSettle();

    expect(find.text('Upscaling cancelled.'), findsOneWidget);

    await tester.tap(find.text('Image'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('Upscaling cancelled.'), findsNothing);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();

    expect(engines.current.jobRuns, hasLength(1));
  });

  testWidgets('a busy drop on Settings shows its toast on the canvas, clear '
      'of Cancel', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    await dropFiles(tester, [images.png('next.png', 600, 400)]);

    expect(
      find.text('Cancel the current upscaling before choosing a new image.'),
      findsOneWidget,
    );
    expect(
      toastRect(tester).right,
      lessThan(tester.getRect(find.text('Cancel')).left),
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(engine.cancelledJobIds, hasLength(1));
  });

  testWidgets('Copy diagnostics pressed in the Workspace says so on Settings '
      'when the copy ends there', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final clipboard = mockClipboard(tester);
    engine = FakeEngine(
      hello: helloResult(models: [], packages: []),
    );
    await pumpApp(tester, engine.start);

    await tester.tap(find.text('Copy diagnostics'));
    await tester.pump();
    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('Language'), findsOneWidget);
    for (var i = 0; i < 100 && clipboard.text == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
  });

  testWidgets('no queued content-area toast shows once the Workspace is '
      'back', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final clipboard = mockClipboard(tester);
    images = ImageFiles(tempFolder());
    engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();

    // The second toast waits in the queue while the first one hides.
    Future<void> copy() async {
      clipboard.text = null;
      await tester.tap(find.text('Copy diagnostics'));
      for (var i = 0; i < 100 && clipboard.text == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
    }

    await copy();
    await tester.pumpAndSettle();
    await copy();
    await tester.tap(find.text('Image'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.text('Diagnostics copied to the clipboard.'), findsNothing);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    expect(engine.jobRuns, hasLength(1));
  });

  testWidgets('Enter starts upscaling while the cancel toast shows, after a '
      'stuck cancel restarted the Engine', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    final engines = FakeEngines(
      () => FakeEngine(hello: helloResult(), hangsOnCancel: true),
    );
    await pumpApp(tester, engines.start);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 5100));
    await tester.pumpAndSettle();
    expect(engines.started, hasLength(2));
    expect(find.text('Upscaling cancelled.'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(engines.current.jobRuns, hasLength(1));
  });

  testWidgets('a toast from About that ends after the Workspace is back '
      'shows on the canvas', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final clipboard = mockClipboard(tester);
    images = ImageFiles(tempFolder());
    engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Copy diagnostics'));
    await tester.pump();
    await tester.tap(find.text('Image'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    for (var i = 0; i < 100 && clipboard.text == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
    expect(
      toastRect(tester).right,
      lessThan(tester.getRect(upscaleButton()).left),
    );
  });

  for (final (name, size) in [
    ('default', defaultWindowSize),
    ('minimum', minimumWindowSize),
  ]) {
    group('at the $name window size', () {
      testWidgets('Upscale can be pressed while the cancel toast shows', (
        tester,
      ) async {
        await pumpEnglishApp(tester, size);
        await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
        await tester.tap(upscaleButton());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Upscaling cancelled.'), findsOneWidget);

        await tester.tap(upscaleButton());
        await tester.pumpAndSettle();

        expect(engine.jobRuns, hasLength(2));
      });

      testWidgets('the toast stays on the canvas, left of the side panel', (
        tester,
      ) async {
        await pumpEnglishApp(tester, size);
        await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
        await tester.tap(upscaleButton());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        final toast = toastRect(tester);
        final upscale = tester.getRect(upscaleButton());
        expect(toast.right, lessThan(upscale.left));
        expect(toast.bottom, lessThanOrEqualTo(size.height));
      });

      testWidgets('Export… can be pressed while the Export toast shows', (
        tester,
      ) async {
        await pumpEnglishApp(tester, size);
        await finishAndExport(tester);

        await tester.tap(find.text('Export…'));
        await tester.pump();
        // The first Export's toast still shows, so the second one's end is
        // told by its button, which is off while the copy runs.
        await pumpUntil(
          tester,
          () => tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Export…'),
              )
              .enabled,
          reason: 'the second Export never finished',
        );

        expect(find.textContaining('Exported to'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('New image… can be pressed while the Export toast shows', (
        tester,
      ) async {
        await pumpEnglishApp(tester, size);
        await finishAndExport(tester);

        await tester.tap(find.text('New image…'));
        await tester.pumpAndSettle();

        expect(find.text('Replace the current image?'), findsOneWidget);
      });

      testWidgets('Change settings can be pressed while the Export toast '
          'shows', (tester) async {
        await pumpEnglishApp(tester, size);
        await finishAndExport(tester);

        await tester.tap(find.text('Change settings'));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('chosen-image')), findsOneWidget);
      });
    });
  }
}
