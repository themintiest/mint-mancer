import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

const red = 0xFF0000FF;
const blue = 0x0000FFFF;

void main() {
  late ImageFiles images;
  late Directory workingFolder;
  late FakeEngine engine;

  /// Pumps the App in English with a usable GPU and the default Model, with
  /// [images] and [workingFolder] in new temporary folders.
  Future<void> pumpEnglishApp(WidgetTester tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    workingFolder = tempFolder();
    engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start, workingFolder: workingFolder);
  }

  Finder upscaleButton() => find.widgetWithText(FilledButton, 'Upscale');

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  /// Upscales [path] (by default a 1200 × 800 PNG, `beach.png`) and lets the
  /// Engine finish, writing [output] and [preview].
  Future<void> finishJob(
    WidgetTester tester, {
    String? path,
    List<int>? output,
    List<int>? preview,
  }) async {
    await dropFiles(tester, [path ?? images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    engine.succeed(output: output, preview: preview);
    await tester.pumpAndSettle();
    // The canvas reads the images, keeping them open until it is done.
    await settleFiles(tester);
  }

  /// Waits until the toast has gone: it sits over the footer.
  Future<void> waitOutToast(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  String outputPath() => engine.jobRuns.last['output_path']! as String;

  List<String> workingFiles() => [
    for (final entity in workingFolder.listSync()) entity.path,
  ];

  /// The path of the file an [Image] shows.
  String? imageFile(WidgetTester tester, Key key) {
    final provider = tester.widget<Image>(find.byKey(key)).image;
    return provider is FileImage ? provider.file.path : null;
  }

  String zoomPercent(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('zoom-percent'))).data!;

  group('the Preview', () {
    testWidgets('compares the original with the Preview copy', (tester) async {
      await pumpEnglishApp(tester);
      final original = images.png('beach.png', 1200, 800);

      await finishJob(tester, path: original);

      expect(find.text('Before'), findsOneWidget);
      expect(find.text('After'), findsOneWidget);
      expect(imageFile(tester, const ValueKey('preview-before')), original);
      expect(
        imageFile(tester, const ValueKey('preview-after')),
        '${outputPath()}.preview.png',
      );
      expect(find.text('Fit'), findsOneWidget);
      expect(find.text('1:1'), findsOneWidget);
    });

    testWidgets('opens at Fit with the split in the middle', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      // The 4,800 px wide result, fitted into the canvas.
      expect(zoomPercent(tester), isNot('100%'));
      expect(find.text('Full resolution'), findsNothing);
      final preview = tester.getRect(find.byKey(const ValueKey('preview')));
      final split = tester.getCenter(find.byKey(const ValueKey('split-knob')));
      expect(split.dx, closeTo(preview.center.dx, 1));
    });

    testWidgets('dragging the knob moves the split', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      final preview = tester.getRect(find.byKey(const ValueKey('preview')));

      await tester.drag(
        find.byKey(const ValueKey('split-knob')),
        const Offset(-100, 0),
      );
      await tester.pumpAndSettle();

      final split = tester.getCenter(find.byKey(const ValueKey('split-knob')));
      expect(split.dx, closeTo(preview.center.dx - 100, 1));
    });

    testWidgets('zooms with the toolbar, and back to Fit', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      final fit = zoomPercent(tester);

      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), isNot(fit));

      await tapText(tester, '1:1');
      expect(zoomPercent(tester), '100%');
      expect(find.text('Full resolution'), findsOneWidget);

      await tapText(tester, 'Fit');
      expect(zoomPercent(tester), fit);
      expect(find.text('Full resolution'), findsNothing);
    });

    testWidgets('zooms with the keyboard', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      final fit = zoomPercent(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), '100%');

      await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), '125%');

      await tester.sendKeyEvent(LogicalKeyboardKey.numpadSubtract);
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), '100%');

      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), fit);
    });

    testWidgets('zooms no further than 800%', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      for (var i = 0; i < 30; i++) {
        await tester.tap(find.byTooltip('Zoom in'));
      }
      await tester.pumpAndSettle();

      expect(zoomPercent(tester), '800%');
    });

    testWidgets('a double-click switches between Fit and 1:1', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      final fit = zoomPercent(tester);
      final preview = find.byKey(const ValueKey('preview'));
      final spot = tester.getCenter(preview) + const Offset(80, 40);

      await tester.tapAt(spot);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), '100%');

      await tester.tapAt(spot);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(spot);
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), fit);
    });

    testWidgets('at 100% shows the part of the full-size output in view, '
        'not the Preview copy', (tester) async {
      await pumpEnglishApp(tester);
      // A 512 × 384 image upscaled 4×: red on the left half, blue on the
      // right. The Preview copy is smaller than the output, as for a large
      // result.
      final output = ImageFiles.encodePng(
        2048,
        1536,
        (x, _) => x < 1024 ? red : blue,
      );
      final preview = ImageFiles.encodePng(512, 384, (_, _) => red);

      await finishJob(
        tester,
        path: images.png('small.png', 512, 384),
        output: output,
        preview: preview,
      );
      expect(find.byKey(const ValueKey('full-resolution')), findsNothing);

      await tapText(tester, '1:1');
      for (var i = 0; i < 50; i++) {
        if (find
            .byKey(const ValueKey('full-resolution'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await settleFiles(tester);
      }

      expect(find.text('Full resolution'), findsOneWidget);
      final image = tester
          .widget<RawImage>(find.byKey(const ValueKey('full-resolution')))
          .image!;
      // Only the middle of the output, around the view, is read.
      expect(image.width, lessThan(2048));
      expect(image.height, lessThanOrEqualTo(1536));
      final pixels = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      int pixel(int x, int y) => pixels.getUint32((y * image.width + x) * 4);
      expect(pixel(0, 0), red);
      expect(pixel(image.width - 1, image.height - 1), blue);
    });
  });

  group('Export', () {
    testWidgets('suggests a name in the original’s folder and copies the '
        'output there', (tester) async {
      await pumpEnglishApp(tester);
      final destination = '${tempFolder().path}${Platform.pathSeparator}a.png';
      final calls = answerFileDialogs(tester, save: destination);
      await finishJob(tester, output: [1, 2, 3, 4]);

      await tapText(tester, 'Export…');
      await settleFiles(tester);

      final call = calls.single;
      expect(call.method, 'getSavePath');
      expect(
        (call.arguments as Map<Object?, Object?>)['initialDirectory'],
        images.folder.path,
      );
      expect(
        (call.arguments as Map<Object?, Object?>)['suggestedName'],
        'beach_x4.png',
      );
      expect(File(destination).readAsBytesSync(), [1, 2, 3, 4]);
      expect(find.text('Exported'), findsOneWidget);
      expect(find.text('Exported to $destination'), findsOneWidget);
      // The result stays on screen.
      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
    });

    testWidgets('names the result after the original’s format and the '
        'Target scale', (tester) async {
      await pumpEnglishApp(tester);
      final calls = answerFileDialogs(tester);
      await dropFiles(tester, [images.jpeg('photo.jpg', 640, 480)]);
      await tapText(tester, '3×');
      await tapText(tester, 'Same as original');
      await tester.tap(upscaleButton());
      await tester.pumpAndSettle();
      engine.succeed();
      await tester.pumpAndSettle();

      await tapText(tester, 'Export…');

      expect(
        (calls.single.arguments as Map<Object?, Object?>)['suggestedName'],
        'photo_x3.jpg',
      );
    });

    testWidgets('adds the extension when the name has none', (tester) async {
      await pumpEnglishApp(tester);
      final destination = '${tempFolder().path}${Platform.pathSeparator}mine';
      answerFileDialogs(tester, save: destination);
      await finishJob(tester);

      await tapText(tester, 'Export…');
      await settleFiles(tester);

      expect(File('$destination.png').existsSync(), isTrue);
    });

    testWidgets('Ctrl+S Exports', (tester) async {
      await pumpEnglishApp(tester);
      final calls = answerFileDialogs(tester);
      await finishJob(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(calls.single.method, 'getSavePath');
    });

    testWidgets('Ctrl+S does nothing before a result', (tester) async {
      await pumpEnglishApp(tester);
      final calls = answerFileDialogs(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
    });

    testWidgets('cancelling the Save dialog changes nothing', (tester) async {
      await pumpEnglishApp(tester);
      answerFileDialogs(tester);
      await finishJob(tester);

      await tapText(tester, 'Export…');
      await settleFiles(tester);

      expect(find.text('Exported'), findsNothing);
      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
    });

    testWidgets('says so when the copy fails', (tester) async {
      await pumpEnglishApp(tester);
      final destination = [
        tempFolder().path,
        'missing folder',
        'a.png',
      ].join(Platform.pathSeparator);
      answerFileDialogs(tester, save: destination);
      await finishJob(tester);

      await tapText(tester, 'Export…');
      await settleFiles(tester);

      expect(
        find.text(
          'MintMancer couldn’t Export to that location. Choose another '
          'folder and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Exported'), findsNothing);
    });
  });

  group('discarding a result', () {
    const title = 'Discard the result?';

    testWidgets('Change settings asks first; Cancel keeps the result', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      await tapText(tester, 'Change settings');
      expect(find.text(title), findsOneWidget);
      expect(
        find.text(
          'The upscaled image hasn’t been Exported yet. If you continue, it '
          'will be deleted.',
        ),
        findsOneWidget,
      );

      await tapText(tester, 'Cancel');
      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
      expect(File(outputPath()).existsSync(), isTrue);
    });

    testWidgets('Discard deletes the result and goes back to the image', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      await tapText(tester, 'Change settings');
      await tapText(tester, 'Discard');

      expect(find.byKey(const ValueKey('preview')), findsNothing);
      expect(find.byKey(const ValueKey('chosen-image')), findsOneWidget);
      expect(workingFiles(), isEmpty);
      expect(find.widgetWithText(FilledButton, 'Upscale'), findsOneWidget);
    });

    testWidgets('Export… in the dialog Exports, then goes on', (tester) async {
      await pumpEnglishApp(tester);
      final destination = '${tempFolder().path}${Platform.pathSeparator}a.png';
      answerFileDialogs(tester, save: destination);
      await finishJob(tester, output: [7, 7]);

      await tapText(tester, 'Change settings');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Export…'),
        ),
      );
      await settleFiles(tester);

      expect(File(destination).readAsBytesSync(), [7, 7]);
      expect(find.byKey(const ValueKey('chosen-image')), findsOneWidget);
      expect(workingFiles(), isEmpty);
    });

    testWidgets('Export… in the dialog, then cancelled, keeps the result', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      answerFileDialogs(tester);
      await finishJob(tester);

      await tapText(tester, 'Change settings');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Export…'),
        ),
      );
      await settleFiles(tester);

      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
      expect(File(outputPath()).existsSync(), isTrue);
    });

    testWidgets('once Exported, Change settings doesn’t ask, and the '
        'working copy is deleted', (tester) async {
      await pumpEnglishApp(tester);
      final destination = '${tempFolder().path}${Platform.pathSeparator}a.png';
      answerFileDialogs(tester, save: destination);
      await finishJob(tester);
      await tapText(tester, 'Export…');
      await settleFiles(tester);
      await waitOutToast(tester);

      await tapText(tester, 'Change settings');

      expect(find.text(title), findsNothing);
      expect(find.byKey(const ValueKey('chosen-image')), findsOneWidget);
      expect(workingFiles(), isEmpty);
      expect(File(destination).existsSync(), isTrue);
    });

    testWidgets('a new image dropped on an unExported result asks to discard '
        'it', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      await dropFiles(tester, [images.png('cat.png', 100, 100)]);
      expect(find.text(title), findsOneWidget);
      expect(find.text('Replace the current image?'), findsNothing);

      await tapText(tester, 'Discard');
      expect(find.text('cat.png'), findsOneWidget);
      expect(find.text('100 × 100 px'), findsOneWidget);
      expect(workingFiles(), isEmpty);
    });

    testWidgets('a new image dropped on an Exported result asks to replace', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      answerFileDialogs(
        tester,
        save: '${tempFolder().path}${Platform.pathSeparator}a.png',
      );
      await finishJob(tester);
      await tapText(tester, 'Export…');
      await settleFiles(tester);

      await dropFiles(tester, [images.png('cat.png', 100, 100)]);
      expect(find.text(title), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
      await tester.pumpAndSettle();
      expect(find.text('cat.png'), findsOneWidget);
      expect(workingFiles(), isEmpty);
    });

    testWidgets('New image… opens the Open dialog, then asks', (tester) async {
      await pumpEnglishApp(tester);
      final cat = images.png('cat.png', 100, 100);
      final calls = answerFileDialogs(tester, open: cat);
      await finishJob(tester);

      await tapText(tester, 'New image…');

      expect(calls.single.method, isNot('getSavePath'));
      expect(find.text(title), findsOneWidget);
    });
  });

  group('closing the window', () {
    testWidgets('asks before discarding a result; Cancel keeps the window', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.text('Close MintMancer?'), findsOneWidget);

      await tapText(tester, 'Cancel');
      expect(await exit, ui.AppExitResponse.cancel);
      expect(engine.killed, isFalse);
      expect(File(outputPath()).existsSync(), isTrue);
    });

    testWidgets('asks from Settings too, showing the result', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('navigation-rail')),
          matching: find.text('Settings'),
        ),
      );
      await tester.pumpAndSettle();

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      await tapText(tester, 'Cancel');
      await exit;

      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
    });

    testWidgets('Discard and close closes and empties the working folder', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      await tapText(tester, 'Discard and close');

      expect(await exit, ui.AppExitResponse.exit);
      expect(workingFiles(), isEmpty);
    });

    testWidgets('closes without asking once the result is Exported', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      answerFileDialogs(
        tester,
        save: '${tempFolder().path}${Platform.pathSeparator}a.png',
      );
      await finishJob(tester);
      await tapText(tester, 'Export…');
      await settleFiles(tester);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();

      expect(find.text('Close MintMancer?'), findsNothing);
      expect(await exit, ui.AppExitResponse.exit);
      expect(workingFiles(), isEmpty);
    });

    testWidgets('closes without asking with no result', (tester) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();

      expect(find.text('Close MintMancer?'), findsNothing);
      expect(await exit, ui.AppExitResponse.exit);
    });
  });

  group('the working folder', () {
    testWidgets('leftovers from an earlier session are deleted at startup', (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      workingFolder = tempFolder();
      for (final name in ['job-1-1.png', 'job-1-1.png.preview.png', 'x.tmp']) {
        File('${workingFolder.path}${Platform.pathSeparator}$name')
            .writeAsStringSync('left over');
      }
      Directory('${workingFolder.path}${Platform.pathSeparator}stray')
          .createSync();

      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);

      expect(workingFiles(), isEmpty);
    });

    testWidgets('a missing working folder is fine at startup', (tester) async {
      engine = FakeEngine(hello: helloResult());
      await pumpApp(
        tester,
        engine.start,
        workingFolder: Directory(
          '${tempFolder().path}${Platform.pathSeparator}missing',
        ),
      );

      expect(tester.takeException(), isNull);
    });
  });
}
