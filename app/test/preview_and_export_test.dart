import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

const red = 0xFF0000FF;
const blue = 0x0000FFFF;

/// Red at half opacity, as 0xRRGGBBAA, not premultiplied.
const halfRed = 0x80000080;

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

  /// Waits until the canvas has read the original and the Preview copy, which
  /// it keeps open until then. Each shows an image without pixels while it is
  /// read, then its pixels, or no image when it can't be decoded.
  Future<void> pumpUntilPreviewRead(WidgetTester tester) => pumpUntil(
    tester,
    () => tester
        .widgetList<RawImage>(
          find.descendant(
            of: find.byKey(const ValueKey('preview')),
            matching: find.byType(RawImage),
          ),
        )
        .every((image) => image.image != null),
    reason: 'the canvas never read the images',
  );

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
    await pumpUntilPreviewRead(tester);
  }

  String outputPath() => engine.jobRuns.last['output_path']! as String;

  /// The files in the working folder, at any depth, except the lock a
  /// running App holds on its own part of it.
  List<String> workingFiles() => [
    for (final entity in workingFolder.listSync(recursive: true))
      if (entity is File && !entity.path.endsWith('.lock')) entity.path,
  ];

  /// The path of the file an [Image] shows.
  String? imageFile(WidgetTester tester, Key key) {
    final provider = tester.widget<Image>(find.byKey(key)).image;
    return provider is FileImage ? provider.file.path : null;
  }

  String zoomPercent(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('zoom-percent'))).data!;

  /// The top left pixel of the image shown by the [Image] in [within], as
  /// 0xRRGGBBAA, once it has been read.
  Future<int> shownPixel(WidgetTester tester, Finder within) async {
    final raw = find.descendant(of: within, matching: find.byType(RawImage));
    await pumpUntil(
      tester,
      () => tester.widget<RawImage>(raw).image != null,
      reason: 'the image was never read',
    );
    final data = await tester.runAsync(
      () => tester.widget<RawImage>(raw).image!.toByteData(),
    );
    return data!.getUint32(0);
  }

  testWidgets('an image edited since it was last chosen is read again', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    final chosen = find.byKey(const ValueKey('chosen-image'));
    final path = images.realPng('photo.png', 8, 8, (_, _) => red);
    await dropFiles(tester, [path]);
    expect(await shownPixel(tester, chosen), red);

    images.realPng('photo.png', 8, 8, (_, _) => blue);
    await dropFiles(tester, [path]);
    await tapText(tester, 'Replace');

    expect(await shownPixel(tester, chosen), blue);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    engine.succeed();
    await tester.pumpAndSettle();
    final before = find.byKey(const ValueKey('preview-before'));
    expect(await shownPixel(tester, before), blue);
  });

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

    testWidgets('1:1 works on a result smaller than the canvas', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      // A 400 × 320 result, which Fit enlarges.
      await finishJob(tester, path: images.png('small.png', 100, 80));
      final fit = zoomPercent(tester);
      expect(int.parse(fit.replaceAll('%', '')), greaterThan(100));

      await tapText(tester, '1:1');
      expect(zoomPercent(tester), '100%');

      // 1:1 is as far out as it goes.
      await tester.tap(find.byTooltip('Zoom out'));
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), '100%');

      final spot =
          tester.getCenter(find.byKey(const ValueKey('preview'))) +
          const Offset(80, 40);
      Future<void> doubleClick() async {
        await tester.tapAt(spot);
        await tester.pump(kDoubleTapMinTime);
        await tester.tapAt(spot);
        await tester.pumpAndSettle();
      }

      await doubleClick();
      expect(zoomPercent(tester), fit);
      await doubleClick();
      expect(zoomPercent(tester), '100%');
    });

    testWidgets('pans to the edges after the window grows', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pumpAndSettle();
      // In a larger window, Fit is more than the zoom chosen, and the image
      // fills the canvas's width.
      tester.view.physicalSize = const Size(1600, 1000);
      await tester.pumpAndSettle();
      final after = find.byKey(const ValueKey('preview-after'));
      final before = tester.getTopLeft(after);

      final preview = tester.getRect(find.byKey(const ValueKey('preview')));
      await tester.dragFrom(
        preview.center + const Offset(150, 0),
        const Offset(-100, 0),
      );
      await tester.pumpAndSettle();

      // As far as the margin past the canvas's edge allows.
      expect(tester.getTopLeft(after).dx, closeTo(before.dx - 16, 0.01));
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
      // A 512 × 384 image upscaled 4×: half-transparent red on the left
      // half, blue on the right. The Preview copy is smaller than the output,
      // as for a large result.
      final output = ImageFiles.encodePng(
        2048,
        1536,
        (x, _) => x < 1024 ? halfRed : blue,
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
        () => image.toByteData(format: ui.ImageByteFormat.rawStraightRgba),
      ))!;
      List<int> pixel(int x, int y) => [
        for (var i = 0; i < 4; i++)
          pixels.getUint8((y * image.width + x) * 4 + i),
      ];
      // The transparency is kept, without changing the color.
      expect(pixel(0, 0)[0], closeTo(0x80, 2));
      expect(pixel(0, 0).sublist(1), [0, 0, 0x80]);
      expect(pixel(image.width - 1, image.height - 1), [0, 0, 0xFF, 0xFF]);
    });

    testWidgets('at 100% shows the full-size output in the colors of its '
        'color profile', (tester) async {
      await pumpEnglishApp(tester);
      // Pure green, in a profile in which it is pure red.
      final output = ImageFiles.encodePng(
        2048,
        1536,
        (_, _) => 0x00FF00FF,
        iccProfile: ImageFiles.swappedRedGreenProfile(),
      );
      await finishJob(
        tester,
        path: images.png('small.png', 512, 384),
        output: output,
        preview: ImageFiles.encodePng(512, 384, (_, _) => red),
      );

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

      final image = tester
          .widget<RawImage>(find.byKey(const ValueKey('full-resolution')))
          .image!;
      final pixels = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawStraightRgba),
      ))!;
      final pixel = [for (var i = 0; i < 4; i++) pixels.getUint8(i)];
      expect(pixel[0], greaterThan(0xF0), reason: '$pixel');
      expect(pixel[1], lessThan(0x10), reason: '$pixel');
      expect(pixel[2], lessThan(0x10), reason: '$pixel');
    });

    testWidgets('reads the full-size output again after a read fails', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await finishJob(
        tester,
        path: images.png('small.png', 512, 384),
        output: ImageFiles.encodePng(2048, 1536, (_, _) => blue),
        preview: ImageFiles.encodePng(512, 384, (_, _) => red),
      );
      Future<bool> fullResolutionShown() async {
        for (var i = 0; i < 50; i++) {
          if (find
              .byKey(const ValueKey('full-resolution'))
              .evaluate()
              .isNotEmpty) {
            return true;
          }
          await settleFiles(tester);
        }
        return false;
      }

      // Held for a moment by another program, as a virus scanner may do
      // with a file just written.
      final held = File(outputPath()).openSync(mode: FileMode.append)
        ..lockSync();
      await tapText(tester, '1:1');
      // Time for the read to fail, without moving the App's clock.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('full-resolution')), findsNothing);

      // Panning meanwhile tries no faster than the held file can let go.
      final preview = tester.getRect(find.byKey(const ValueKey('preview')));
      for (var i = 0; i < 5; i++) {
        await tester.dragFrom(preview.center, const Offset(-40, 0));
        // Time for a read to fail, without moving the App's clock.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('full-resolution')), findsNothing);

      held
        ..unlockSync()
        ..closeSync();
      // Read again before long, with no need to move the view.
      var shown = false;
      for (var i = 0; i < 20 && !shown; i++) {
        await tester.pump(const Duration(seconds: 1));
        shown = await fullResolutionShown();
      }
      expect(shown, isTrue);
    });

    testWidgets('says Full resolution only while the full-size part covers '
        'the view', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(
        tester,
        path: images.png('small.png', 512, 384),
        output: ImageFiles.encodePng(2048, 1536, (_, _) => blue),
        preview: ImageFiles.encodePng(512, 384, (_, _) => red),
      );
      final chip = find.text('Full resolution');
      Future<void> waitForChip() async {
        for (var i = 0; i < 20 && chip.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(seconds: 1));
          await settleFiles(tester);
        }
      }

      await tapText(tester, '1:1');
      await waitForChip();
      expect(chip, findsOneWidget);

      // The next read fails while the file is held, so the left edge, far
      // from the part read, shows the Preview copy.
      final held = File(outputPath()).openSync(mode: FileMode.append)
        ..lockSync();
      final preview = tester.getRect(find.byKey(const ValueKey('preview')));
      await tester.dragFrom(
        preview.center + const Offset(150, 0),
        const Offset(800, 0),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(chip, findsNothing);

      held
        ..unlockSync()
        ..closeSync();
      await waitForChip();
      expect(chip, findsOneWidget);
    });

    testWidgets('a JPEG result is never shown as full resolution from its '
        'lossless Preview copy', (tester) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.jpeg('photo.jpg', 100, 75)]);
      await tapText(tester, 'Same as original');
      await tester.tap(upscaleButton());
      await tester.pumpAndSettle();
      // A Preview copy as large as the output, which the App can't read in
      // parts: only the real output may be called full resolution.
      engine.succeed(preview: ImageFiles.encodePng(400, 300, (_, _) => red));
      await tester.pumpAndSettle();
      await pumpUntilPreviewRead(tester);

      await tapText(tester, '1:1');
      await settleFiles(tester);

      expect(zoomPercent(tester), '100%');
      expect(find.text('Full resolution'), findsNothing);
    });

    testWidgets('1:1 is one output pixel per screen pixel on a scaled '
        'display', (tester) async {
      await pumpEnglishApp(tester);
      tester.view.devicePixelRatio = 1.5;
      await finishJob(tester);

      await tapText(tester, '1:1');

      expect(zoomPercent(tester), '100%');
      // The 4,800 px wide result, at 1.5 screen pixels per logical pixel.
      expect(
        tester.getSize(find.byKey(const ValueKey('preview-after'))).width,
        closeTo(3200, 0.01),
      );
      expect(find.text('Full resolution'), findsOneWidget);

      await tester.tap(find.byTooltip('Zoom out'));
      await tester.pumpAndSettle();
      expect(zoomPercent(tester), '80%');
      expect(find.text('Full resolution'), findsNothing);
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
      await pumpUntilFound(tester, find.text('Exported'));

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
      await pumpUntilFound(tester, find.text('Exported'));

      expect(File('$destination.png').existsSync(), isTrue);
    });

    for (final (chosen, written) in [
      ('IMG.2024.05.01_x4', 'IMG.2024.05.01_x4.png'),
      ('beach_x4.jpg', 'beach_x4.jpg.png'),
      ('beach_x4.PNG', 'beach_x4.PNG'),
    ]) {
      testWidgets('saves $chosen as $written', (tester) async {
        await pumpEnglishApp(tester);
        final folder = tempFolder().path;
        answerFileDialogs(
          tester,
          save: '$folder${Platform.pathSeparator}$chosen',
        );
        await finishJob(tester);

        await tapText(tester, 'Export…');
        await pumpUntilFound(tester, find.text('Exported'));

        expect(
          [
            for (final file in Directory(folder).listSync())
              file.uri.pathSegments.last,
          ],
          [written],
        );
      });
    }

    testWidgets('while the copy runs, the result can’t be left or Exported '
        'again, and closing waits for it', (tester) async {
      await pumpEnglishApp(tester);
      final destination = '${tempFolder().path}${Platform.pathSeparator}a.png';
      final calls = answerFileDialogs(tester, save: destination);
      final cat = images.png('cat.png', 100, 100);
      await finishJob(tester, output: List.filled(1 << 20, 7));

      // The copy is real file work, which waits outside the test's clock.
      await tapText(tester, 'Export…');
      bool enabled(String label) =>
          tester
              .widget<ButtonStyleButton>(
                find.ancestor(
                  of: find.text(label),
                  matching: find.bySubtype<ButtonStyleButton>(),
                ),
              )
              .onPressed !=
          null;
      expect(enabled('Export…'), isFalse);
      expect(enabled('New image…'), isFalse);
      expect(enabled('Change settings'), isFalse);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));

      await dropFiles(tester, [cat]);
      expect(find.text('Discard the result?'), findsNothing);
      expect(
        find.text(
          'MintMancer is still Exporting. Try again once it has finished.',
        ),
        findsOneWidget,
      );

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.text('Close MintMancer?'), findsNothing);

      await pumpUntilFound(tester, find.text('Exported'));
      expect(await exit, ui.AppExitResponse.exit);
      expect(File(destination).lengthSync(), 1 << 20);
    });

    testWidgets('asks before the added extension replaces a file', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      final sep = Platform.pathSeparator;
      final original = File(images.png('beach.png', 1200, 800));
      // The user types the original's name without its extension.
      answerFileDialogs(tester, save: '${images.folder.path}${sep}beach');
      await finishJob(tester, path: original.path, output: [9, 9]);
      final before = original.readAsBytesSync();

      await tapText(tester, 'Export…');
      expect(find.text('Replace beach.png?'), findsOneWidget);

      await tapText(tester, 'Cancel');
      await settleFiles(tester);
      expect(original.readAsBytesSync(), before);
      expect(find.text('Exported'), findsNothing);

      await tapText(tester, 'Export…');
      await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
      await pumpUntilFound(tester, find.text('Exported'));
      expect(original.readAsBytesSync(), [9, 9]);
      expect(find.text('Exported'), findsOneWidget);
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

    testWidgets('says so when the Save dialog fails, and still takes new '
        'images', (tester) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      const channel = MethodChannel('plugins.flutter.io/file_selector');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'dialog-failed'),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final failed = find.text(
        'MintMancer couldn’t Export to that location. Choose another '
        'folder and try again.',
      );

      await dropFiles(tester, [images.png('next.png', 600, 400)]);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Export…'),
        ),
      );
      await pumpUntilFound(tester, failed);
      expect(failed, findsOneWidget);
      expect(tester.takeException(), isNull);

      await dropFiles(tester, [images.png('next.png', 600, 400)]);
      expect(find.text('Discard the result?'), findsOneWidget);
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
      await pumpUntilFound(
        tester,
        find.text(
          'MintMancer couldn’t Export to that location. Choose another '
          'folder and try again.',
        ),
      );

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
      await pumpUntilFound(tester, find.byKey(const ValueKey('chosen-image')));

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
      await pumpUntilFound(tester, find.text('Exported'));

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
      await pumpUntilFound(tester, find.text('Exported'));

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

  /// Finishes a Job, then has the Engine crash and come back as one that
  /// doesn't match the App, so the reinstall screen shows.
  Future<void> finishJobThenNeedReinstall(WidgetTester tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    workingFolder = tempFolder();
    // The Engine that replaces a crashed one doesn't match the App.
    final engines = FakeEngines(
      () => FakeEngine(
        hello: helloResult(protocolVersion: protocolVersion + 1),
        validateResponses: false,
      ),
    );
    var started = false;
    await pumpApp(tester, ({required readAgain}) async {
      if (started) return engines.start(readAgain: readAgain);
      started = true;
      return engine = FakeEngine(hello: helloResult());
    }, workingFolder: workingFolder);
    await finishJob(tester);

    engine.crash();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('MintMancer needs to be reinstalled'), findsOneWidget);
  }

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

    testWidgets('asks while the reinstall screen is shown', (tester) async {
      await finishJobThenNeedReinstall(tester);

      // The hidden window takes no files dropped on the reinstall screen.
      await dropFiles(tester, [images.png('other.png', 600, 400)]);
      expect(find.text('Discard the result?'), findsNothing);
      expect(find.text('Replace the current image?'), findsNothing);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.text('Close MintMancer?'), findsOneWidget);
      await tapText(tester, 'Cancel');
      expect(await exit, ui.AppExitResponse.cancel);
      expect(File(outputPath()).existsSync(), isTrue);
    });

    testWidgets('Close on the reinstall screen lets the App ask first', (
      tester,
    ) async {
      await finishJobThenNeedReinstall(tester);

      // The test's Windows refuses a close that can be refused, and fails the
      // test on one that can't.
      await tapText(tester, 'Close');

      expect(tester.takeException(), isNull);
      expect(File(outputPath()).existsSync(), isTrue);
    });

    testWidgets('says so on the reinstall screen when its Export fails', (
      tester,
    ) async {
      await finishJobThenNeedReinstall(tester);
      answerFileDialogs(
        tester,
        save: [
          tempFolder().path,
          'missing folder',
          'a.png',
        ].join(Platform.pathSeparator),
      );

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      await tapText(tester, 'Export…');
      await pumpUntilFound(
        tester,
        find.text(
          'MintMancer couldn’t Export to that location. Choose another '
          'folder and try again.',
        ),
      );

      expect(await exit, ui.AppExitResponse.cancel);
      expect(
        find.text(
          'MintMancer couldn’t Export to that location. Choose another '
          'folder and try again.',
        ),
        findsOneWidget,
      );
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
      expect(workingFolder.listSync(), isEmpty);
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
      await pumpUntilFound(tester, find.text('Exported'));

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
      // An earlier session's part, with the lock file it left unlocked.
      final stray = Directory(
        '${workingFolder.path}${Platform.pathSeparator}stray',
      )..createSync();
      File('${stray.path}${Platform.pathSeparator}.lock').writeAsStringSync('');

      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);

      expect(workingFiles(), isEmpty);
      expect(
        Directory('${workingFolder.path}${Platform.pathSeparator}stray')
            .existsSync(),
        isFalse,
      );
    });

    testWidgets('another running copy of the App keeps its results', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await finishJob(tester);
      final firstCopys = outputPath();
      // The first copy goes on running; a second one starts on the same
      // working folder.
      await closeApp(tester);
      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);

      expect(File(firstCopys).existsSync(), isTrue);

      final exit = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(await exit, ui.AppExitResponse.exit);
      expect(File(firstCopys).existsSync(), isTrue);
    });

    testWidgets('a part another copy is still setting up is kept', (
      tester,
    ) async {
      workingFolder = tempFolder();
      final sep = Platform.pathSeparator;
      // Made a moment ago, not locked yet.
      final starting = Directory('${workingFolder.path}${sep}session-starting')
        ..createSync();

      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);

      expect(starting.existsSync(), isTrue);
      expect(File('${starting.path}$sep.lock').existsSync(), isFalse);
    });

    testWidgets('a part of the folder no running copy holds is deleted at '
        'startup', (tester) async {
      workingFolder = tempFolder();
      final sep = Platform.pathSeparator;
      final stale = Directory('${workingFolder.path}${sep}session-gone')
        ..createSync();
      File('${stale.path}$sep.lock').writeAsStringSync('');
      File('${stale.path}${sep}job-2-1.png').writeAsStringSync('left over');

      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);

      expect(stale.existsSync(), isFalse);
    });

    testWidgets('a part with a file still in use is deleted at the startup '
        'after that', (tester) async {
      workingFolder = tempFolder();
      final sep = Platform.pathSeparator;
      final stale = Directory('${workingFolder.path}${sep}session-gone')
        ..createSync();
      File('${stale.path}$sep.lock').writeAsStringSync('');
      File('${stale.path}${sep}a.png').writeAsStringSync('left over');
      final used = File('${stale.path}${sep}job-2-1.png')
        ..writeAsStringSync('left over');
      File('${stale.path}${sep}z.png').writeAsStringSync('left over');
      final viewer = used.openSync();
      var open = true;
      void closeViewer() {
        if (open) viewer.closeSync();
        open = false;
      }

      addTearDown(closeViewer);
      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);
      expect(used.existsSync(), isTrue);
      expect(File('${stale.path}${sep}z.png').existsSync(), isFalse);

      closeViewer();
      await closeApp(tester);
      engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, workingFolder: workingFolder);

      expect(stale.existsSync(), isFalse);
    }, skip: !Platform.isWindows);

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
