import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

const genericError =
    'Something went wrong and upscaling stopped. MintMancer has recovered, '
    'so you can try again.';

void main() {
  late ImageFiles images;
  late Directory workingFolder;
  late FakeEngine engine;

  /// Pumps the App in English with [withEngine] (by default, an Engine with a
  /// usable GPU and the default Model) as [engine], and makes [images] and
  /// [workingFolder] in new temporary folders.
  ///
  /// The fake Engine is made inside the test, so that its messages run on the
  /// test's clock.
  Future<void> pumpEnglishApp(
    WidgetTester tester, {
    FakeEngine Function()? withEngine,
  }) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    images = ImageFiles(tempFolder());
    workingFolder = tempFolder();
    engine = withEngine?.call() ?? FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start, workingFolder: workingFolder);
  }

  Finder upscaleButton() => find.widgetWithText(FilledButton, 'Upscale');

  bool upscaleEnabled(WidgetTester tester) =>
      tester.widget<FilledButton>(upscaleButton()).onPressed != null;

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  /// Chooses a 1200 × 800 PNG and starts upscaling it.
  Future<void> startJob(WidgetTester tester) async {
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    expect(engine.runningJob, isNotNull);
  }

  /// Lets the Engine's last message reach the screen without moving the
  /// test's clock.
  Future<void> deliver(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  Finder inRail(String text) => find.descendant(
    of: find.byKey(const ValueKey('navigation-rail')),
    matching: find.text(text),
  );

  group('the side panel', () {
    testWidgets('shows the image size and the result size at 4× by default', (
      tester,
    ) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

      expect(find.text('beach.png'), findsOneWidget);
      expect(find.text('1,200 × 800 px'), findsOneWidget);
      expect(find.text('Result size'), findsOneWidget);
      expect(find.text('4,800 × 3,200 px'), findsOneWidget);
      expect(upscaleEnabled(tester), isTrue);
    });

    testWidgets('updates the result size when the Target scale changes', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

      await tapText(tester, '2×');
      expect(find.text('2,400 × 1,600 px'), findsOneWidget);

      await tapText(tester, '3×');
      expect(find.text('3,600 × 2,400 px'), findsOneWidget);
    });

    testWidgets('reads the size of JPEG and WebP images', (tester) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [images.jpeg('photo.jpg', 640, 480)]);
      expect(find.text('640 × 480 px'), findsOneWidget);

      await dropFiles(tester, [images.webp('sticker.webp', 300, 200)]);
      await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
      await tester.pumpAndSettle();
      expect(find.text('300 × 200 px'), findsOneWidget);
    });

    testWidgets('shows a turned photo the way it is displayed', (tester) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [
        images.jpeg('portrait.jpg', 3000, 2000, orientation: 6),
      ]);

      expect(find.text('2,000 × 3,000 px'), findsOneWidget);
      expect(find.text('8,000 × 12,000 px'), findsOneWidget);
    });

    testWidgets('names the original format under Same as original', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      expect(find.text('Saved in the original’s format.'), findsOneWidget);

      await dropFiles(tester, [images.jpeg('photo.jpg', 640, 480)]);

      expect(find.text('Best quality. Keeps transparency.'), findsOneWidget);
      expect(find.text('Saved as JPEG, like the original.'), findsOneWidget);
    });

    testWidgets('explains why Upscale is disabled before an image is chosen', (
      tester,
    ) async {
      await pumpEnglishApp(tester);

      expect(upscaleEnabled(tester), isFalse);
      expect(find.text('Choose an image to start.'), findsOneWidget);
    });

    testWidgets('keeps Upscale disabled while the Engine is getting ready', (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      images = ImageFiles(tempFolder());
      await pumpApp(tester, silentEngine, settle: false);

      await dropFiles(tester, [
        images.png('beach.png', 1200, 800),
      ], settle: false);

      expect(upscaleEnabled(tester), isFalse);
      expect(find.text('Getting ready, one moment…'), findsOneWidget);
    });

    testWidgets('refuses a file that is not an image before any Job', (
      tester,
    ) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [images.text('notes.png')]);

      expect(
        find.text(
          'MintMancer can’t open this file. It may be damaged, or it isn’t a '
          'PNG, JPEG or WebP image.',
        ),
        findsOneWidget,
      );
      expect(upscaleEnabled(tester), isFalse);
      expect(engine.jobRuns, isEmpty);
    });
  });

  group('the size check', () {
    testWidgets('refuses a result over 16,384 px and suggests a preset', (
      tester,
    ) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [images.png('wide.png', 5000, 3000)]);

      expect(
        find.text(
          'At 4× the result would be 20,000 × 12,000 px, larger than the '
          '16,384 px limit.',
        ),
        findsOneWidget,
      );
      expect(upscaleEnabled(tester), isFalse);

      await tapText(tester, 'Use 3×');

      expect(find.byKey(const ValueKey('size-card')), findsNothing);
      expect(find.text('15,000 × 9,000 px'), findsOneWidget);
      expect(upscaleEnabled(tester), isTrue);
    });

    testWidgets('suggests 2× when 3× is too large as well', (tester) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [images.png('big.png', 6000, 4000)]);

      expect(find.text('Use 2×'), findsOneWidget);
    });

    testWidgets('lets a result of exactly 16,384 px through', (tester) async {
      await pumpEnglishApp(tester);

      await dropFiles(tester, [images.png('square.png', 4096, 4096)]);

      expect(find.byKey(const ValueKey('size-card')), findsNothing);
      expect(upscaleEnabled(tester), isTrue);
    });

    testWidgets('offers PNG for a WebP result over 16,383 px', (tester) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.webp('square.webp', 4096, 3072)]);
      expect(find.byKey(const ValueKey('size-card')), findsNothing);

      await tapText(tester, 'Same as original');

      expect(
        find.text(
          'The result would be 16,384 × 12,288 px. A WebP image can be at '
          'most 16,383 px on each side.',
        ),
        findsOneWidget,
      );
      expect(upscaleEnabled(tester), isFalse);

      await tapText(tester, 'Save as PNG');

      expect(find.byKey(const ValueKey('size-card')), findsNothing);
      await tester.tap(upscaleButton());
      await tester.pumpAndSettle();
      expect(engine.jobRuns.single['params'], {
        'target_scale': 4,
        'output_format': 'png',
      });
    });

    testWidgets('refuses an image over 8,192 px at every scale', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      final calls = answerOpenDialog(tester, null);

      await dropFiles(tester, [images.png('huge.png', 9000, 6000)]);

      expect(
        find.text(
          'This image is too large to upscale (9,000 × 6,000 px). Only images '
          'up to 8,192 px on each side can be upscaled.',
        ),
        findsOneWidget,
      );
      expect(upscaleEnabled(tester), isFalse);
      await tapText(tester, '2×');
      expect(upscaleEnabled(tester), isFalse);

      await tapText(tester, 'Choose another image…');
      expect(calls, hasLength(1));
    });

    testWidgets('re-checks a kept scale when the image is replaced', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('small.png', 1200, 800)]);

      await dropFiles(tester, [images.png('wide.png', 5000, 3000)]);
      await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('size-card')), findsOneWidget);
      expect(find.text('Use 3×'), findsOneWidget);
    });
  });

  group('running a Job', () {
    testWidgets('uses the usable Model', (tester) async {
      await pumpEnglishApp(
        tester,
        withEngine: () => FakeEngine(
          hello: helloResult(
            models: [
              unusable({
                ...defaultModel,
                'id': 'SwinIR_x4',
                'architecture': 'swinir',
              }, 'unsupported'),
              defaultModel,
            ],
          ),
        ),
      );

      await startJob(tester);

      expect(engine.jobRuns.single['model'], 'RealESRGAN_x4plus');
    });

    testWidgets('sends the Task, its settings, a Model and a Device', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.jpeg('photo.jpg', 640, 480)]);
      await tapText(tester, '3×');

      await tester.tap(upscaleButton());
      await tester.pumpAndSettle();

      final job = engine.jobRuns.single;
      expect(job['task'], 'image_upscaling');
      expect(job['input_path'], endsWith('photo.jpg'));
      expect(job['model'], 'RealESRGAN_x4plus');
      expect(job['device'], gpuId);
      expect(job['params'], {'target_scale': 3, 'output_format': 'png'});
      final output = job['output_path']! as String;
      expect(output, startsWith(workingFolder.absolute.path));
      expect(output, endsWith('.png'));
    });

    testWidgets('names the output after the original format when asked', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.jpeg('photo.jpg', 640, 480)]);
      await tapText(tester, 'Same as original');

      await tester.tap(upscaleButton());
      await tester.pumpAndSettle();

      final job = engine.jobRuns.single;
      expect(job['params'], {
        'target_scale': 4,
        'output_format': 'same_as_input',
      });
      expect(job['output_path'], endsWith('.jpg'));
    });

    testWidgets('runs on the CPU when no GPU is usable', (tester) async {
      FakeEngine noGpu() => FakeEngine(
        hello: helloResult(
          devices: [
            {
              'id': 'gpu',
              'kind': 'gpu',
              'status': 'unusable',
              'reason': {'code': 'no_gpu', 'params': <String, Object?>{}},
            },
            cpu,
          ],
        ),
      );
      await pumpEnglishApp(tester, withEngine: noGpu);

      await startJob(tester);

      expect(engine.jobRuns.single['device'], 'cpu');
    });

    testWidgets('Enter starts upscaling', (tester) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(engine.jobRuns, hasLength(1));
    });

    testWidgets('Enter starts upscaling after a visit to Settings', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
      await tester.tap(inRail('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(inRail('Image'));
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(engine.jobRuns, hasLength(1));
    });

    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
    ]) {
      testWidgets('${key.keyLabel} on a focused control uses that control', (
        tester,
      ) async {
        await pumpEnglishApp(tester);
        await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
        Focus.of(tester.element(find.text('2×'))).requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();

        expect(engine.jobRuns, isEmpty);
        expect(find.text('2,400 × 1,600 px'), findsOneWidget);
      });
    }

    testWidgets('Enter starts upscaling after a click on text', (tester) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
      await tester.tap(find.text('beach.png'));
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(engine.jobRuns, hasLength(1));
    });

    testWidgets('Ctrl+O still opens the Open dialog', (tester) async {
      await pumpEnglishApp(tester);
      final calls = answerOpenDialog(tester, null);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(calls, hasLength(1));
    });

    testWidgets('Enter does nothing while the size check refuses', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('wide.png', 5000, 3000)]);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(engine.jobRuns, isEmpty);
    });

    testWidgets('shows progress, the time left and Cancel', (tester) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
      // Started without settling, so the test's clock reads the Job's time.
      await tester.tap(upscaleButton());
      await tester.pump();

      expect(find.text('Upscaling…'), findsOneWidget);
      expect(find.text('0%'), findsNWidgets(2)); // the panel and the rail
      expect(inRail('0%'), findsOneWidget);
      expect(find.text('Estimating time left…'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Cancel'), findsOneWidget);
      expect(upscaleButton(), findsNothing);

      await tester.pump(const Duration(seconds: 4));
      engine.progress(10, 100);
      await deliver(tester);
      expect(find.text('10%'), findsNWidgets(2)); // the panel and the rail
      expect(inRail('10%'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        closeTo(0.1, 1e-9),
      );
      // A tenth done after 4 s: 36 s more.
      expect(find.text('About 36 s left'), findsOneWidget);

      await tester.pump(const Duration(seconds: 26));
      engine.progress(25, 100);
      await deliver(tester);
      expect(find.text('About 2 min left'), findsOneWidget);
    });

    testWidgets('locks the settings and dims the image while running', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      await tapText(tester, '2×');
      await tapText(tester, 'Same as original');

      expect(find.text('4,800 × 3,200 px'), findsOneWidget);
      expect(
        tester
            .widget<AnimatedOpacity>(find.byKey(const ValueKey('chosen-image')))
            .opacity,
        lessThan(1),
      );
    });

    testWidgets('refuses a new image while running', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      await dropFiles(tester, [images.png('cat.png', 100, 100)]);

      expect(
        find.text('Cancel the current upscaling before choosing a new image.'),
        findsOneWidget,
      );
      expect(find.text('Replace the current image?'), findsNothing);
      expect(find.text('beach.png'), findsOneWidget);
    });

    testWidgets('keeps running behind Settings, with the badge on the rail', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      await tester.tap(inRail('Settings'));
      await tester.pumpAndSettle();

      engine.progress(42, 100);
      await tester.pumpAndSettle();

      expect(inRail('42%'), findsOneWidget);
    });
  });

  group('a finished Job', () {
    testWidgets('shows how long it took and the result', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      await tester.pump(const Duration(seconds: 13));
      engine.progress(100, 100);
      engine.succeed();
      await tester.pumpAndSettle();

      expect(find.text('Done in 13 s'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
      expect(find.text('Upscaling…'), findsNothing);
      expect(inRail('100%'), findsNothing);
    });

    testWidgets('locks the settings until Change settings', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      engine.succeed();
      await tester.pumpAndSettle();

      await tapText(tester, '2×');
      expect(find.text('4,800 × 3,200 px'), findsOneWidget);

      await tapText(tester, 'Change settings');
      await tapText(tester, 'Discard');
      await tapText(tester, '2×');

      expect(find.text('2,400 × 1,600 px'), findsOneWidget);
      expect(upscaleEnabled(tester), isTrue);
      expect(find.byKey(const ValueKey('chosen-image')), findsOneWidget);
    });
  });

  group('cancelling', () {
    testWidgets('stops the Job and keeps the image and settings', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
      await tapText(tester, '3×');
      await tester.tap(upscaleButton());
      await tester.pumpAndSettle();
      final jobId = engine.jobRuns.single['job_id'];

      await tapText(tester, 'Cancel');

      expect(engine.cancelledJobIds, [jobId]);
      expect(find.text('Upscaling cancelled.'), findsOneWidget);
      expect(find.text('beach.png'), findsOneWidget);
      expect(find.text('3,600 × 2,400 px'), findsOneWidget);
      expect(upscaleEnabled(tester), isTrue);
      expect(find.byKey(const ValueKey('error-card')), findsNothing);
    });

    testWidgets('disables Cancel until the Engine stops the Job', (
      tester,
    ) async {
      await pumpEnglishApp(
        tester,
        withEngine: () =>
            FakeEngine(hello: helloResult(), cancelStopsJob: false),
      );
      await startJob(tester);

      await tapText(tester, 'Cancel');

      final cancel = find.widgetWithText(OutlinedButton, 'Cancel');
      expect(tester.widget<OutlinedButton>(cancel).onPressed, isNull);

      engine.fail('cancelled');
      await tester.pumpAndSettle();
      expect(find.text('Upscaling cancelled.'), findsOneWidget);
    });

    testWidgets('shows the result when the Job finishes first', (tester) async {
      await pumpEnglishApp(
        tester,
        withEngine: () =>
            FakeEngine(hello: helloResult(), cancelStopsJob: false),
      );
      await startJob(tester);

      await tapText(tester, 'Cancel');
      engine.succeed();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
      expect(find.text('Upscaling cancelled.'), findsNothing);
    });
  });

  group('a failed Job', () {
    testWidgets('model unavailable: says the Model can’t be used', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      engine.fail('model_unavailable');
      await tester.pumpAndSettle();

      expect(
        find.text(
          'The upscaling Model can’t be used right now. Restart MintMancer '
          'and try again. If this keeps happening, reinstall MintMancer.',
        ),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('out of memory: explains it, and Try again runs it again', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      engine.fail('out_of_memory');
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Not enough memory to upscale this image. Try a smaller Target '
          'scale, or close other programs and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('beach.png'), findsOneWidget);

      await tapText(tester, '2×');
      await tapText(tester, 'Try again');

      expect(engine.jobRuns, hasLength(2));
      expect(engine.jobRuns.last['params'], {
        'target_scale': 2,
        'output_format': 'png',
      });
      expect(
        engine.jobRuns.last['job_id'],
        isNot(engine.jobRuns.first['job_id']),
      );
      expect(find.byKey(const ValueKey('error-card')), findsNothing);
      expect(find.text('Upscaling…'), findsOneWidget);
    });

    testWidgets('unsupported input: offers another image', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      final calls = answerOpenDialog(tester, null);

      engine.fail('unsupported_input');
      await tester.pumpAndSettle();

      expect(
        find.text(
          'MintMancer can’t open this file. It may be damaged, or it isn’t a '
          'PNG, JPEG or WebP image.',
        ),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsNothing);
      await tapText(tester, 'Choose another image…');
      expect(calls, hasLength(1));
    });

    testWidgets('internal: shows the generic message and Try again', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      engine.fail('internal');
      await tester.pumpAndSettle();

      expect(find.text(genericError), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('a code from a newer Engine: shows the generic message', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      engine.fail('gpu_melted', validate: false);
      await tester.pumpAndSettle();

      expect(find.text(genericError), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    group('out of memory', () {
      const useCpu = 'Use the processor (CPU)';
      const estimate =
          'On the processor (CPU), a Full HD image takes about 4 minutes with '
          'the High quality Model.';

      Finder inDeviceCard(String text) => find.descendant(
        of: find.byKey(const ValueKey('device-card')),
        matching: find.text(text),
      );

      testWidgets('on a GPU: offers to run the same Job on the CPU, once', (
        tester,
      ) async {
        await pumpEnglishApp(tester);
        await startJob(tester);
        engine.fail('out_of_memory');
        await tester.pumpAndSettle();
        expect(find.text(estimate), findsOneWidget);
        expect(find.text('Try again'), findsOneWidget);

        await tapText(tester, useCpu);

        final [first, second] = engine.jobRuns;
        expect(first['device'], gpuId);
        expect(second['device'], 'cpu');
        expect(second['input_path'], first['input_path']);
        expect(second['params'], first['params']);
        expect(inDeviceCard('Processor (CPU)'), findsOneWidget);
        expect(inDeviceCard('For this image only'), findsOneWidget);

        // The next Job is back on the graphics card.
        engine.succeed();
        await tester.pumpAndSettle();
        expect(inDeviceCard('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
        await tapText(tester, 'Change settings');
        await tester.tap(find.widgetWithText(FilledButton, 'Discard'));
        await tester.pumpAndSettle();
        await tester.tap(upscaleButton());
        await tester.pumpAndSettle();
        expect(engine.jobRuns.last['device'], gpuId);

        await tapText(tester, 'Cancel');
        await tapText(tester, 'Settings');
        expect(find.text('Automatic (recommended)'), findsOneWidget);
      });

      testWidgets('on the CPU: doesn’t offer it', (tester) async {
        await pumpEnglishApp(tester);
        await startJob(tester);
        engine.fail('out_of_memory');
        await tester.pumpAndSettle();
        await tapText(tester, useCpu);

        engine.fail('out_of_memory');
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('error-card')), findsOneWidget);
        expect(find.text(useCpu), findsNothing);
        expect(find.text(estimate), findsNothing);
      });

      testWidgets('with no usable CPU: doesn’t offer it', (tester) async {
        await pumpEnglishApp(
          tester,
          withEngine: () => FakeEngine(
            hello: helloResult(
              devices: [usableGpu, unusable(cpu, 'runtime_unavailable')],
            ),
          ),
        );
        await startJob(tester);
        engine.fail('out_of_memory');
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('error-card')), findsOneWidget);
        expect(find.text(useCpu), findsNothing);
      });

      testWidgets('another error on a GPU doesn’t offer the CPU', (
        tester,
      ) async {
        await pumpEnglishApp(tester);
        await startJob(tester);
        engine.fail('internal');
        await tester.pumpAndSettle();

        expect(find.text(useCpu), findsNothing);
      });

      testWidgets('of the PC’s own memory, on a GPU: says so without offering '
          'the CPU', (tester) async {
        await pumpEnglishApp(tester);
        await startJob(tester);
        engine.fail('out_of_ram');
        await tester.pumpAndSettle();

        expect(find.textContaining('Not enough memory'), findsOneWidget);
        expect(find.text('Try again'), findsOneWidget);
        expect(find.text(useCpu), findsNothing);
      });
    });

    testWidgets('a new image clears the error', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      engine.fail('out_of_memory');
      await tester.pumpAndSettle();

      await dropFiles(tester, [images.png('cat.png', 100, 100)]);
      await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('error-card')), findsNothing);
    });
  });

  group('no usable Model', () {
    const notice =
        'Upscaling isn’t available: MintMancer has no usable upscaling '
        'Model. Copy diagnostics and include them when you report the '
        'problem.';

    for (final MapEntry(key: name, value: hello) in {
      'none installed': () => helloResult(models: [], packages: []),
      'its Runtime is unavailable': () => helloResult(
        models: [unusable(defaultModel, 'runtime_unavailable')],
        runtimes: [
          {
            'id': 'torch',
            'status': 'unavailable',
            'reason': {'code': 'import_failed', 'params': <String, Object?>{}},
          },
        ],
      ),
      'its Package is broken': () => helloResult(
        models: [unusable(defaultModel, 'missing_files')],
        packages: [
          {
            'id': 'realesrgan-x4plus',
            'version': '1.0.0',
            'status': 'broken',
            'reason': {'code': 'missing_files', 'params': <String, Object?>{}},
          },
        ],
      ),
    }.entries) {
      testWidgets('$name: an image can be chosen, Upscale is disabled and '
          'a card says why', (tester) async {
        await pumpEnglishApp(
          tester,
          withEngine: () => FakeEngine(hello: hello()),
        );

        expect(find.byKey(const ValueKey('drop-target')), findsOneWidget);
        expect(find.text(notice), findsOneWidget);

        await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

        expect(find.byKey(const ValueKey('chosen-image')), findsOneWidget);
        expect(find.text('beach.png'), findsOneWidget);
        expect(find.text(notice), findsOneWidget);
        expect(upscaleEnabled(tester), isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(engine.jobRuns, isEmpty);
      });
    }

    testWidgets('the card sits above the size card', (tester) async {
      await pumpEnglishApp(
        tester,
        withEngine: () => FakeEngine(
          hello: helloResult(models: [], packages: []),
        ),
      );

      await dropFiles(tester, [images.png('wide.png', 5000, 3000)]);

      final card = tester.getTopLeft(
        find.byKey(const ValueKey('no-model-card')),
      );
      final sizeCard = tester.getTopLeft(
        find.byKey(const ValueKey('size-card')),
      );
      expect(card.dy, lessThan(sizeCard.dy));
    });

    testWidgets('a usable Model shows no such card', (tester) async {
      await pumpEnglishApp(tester);

      expect(find.text(notice), findsNothing);
      expect(find.byKey(const ValueKey('no-model-card')), findsNothing);
    });
  });
}
