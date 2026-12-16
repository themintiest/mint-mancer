import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

const cpuName = 'Processor (CPU)';
const gpuName = 'NVIDIA GeForce RTX 5070 · 12 GB';
const chosenInSettings = 'Chosen in Settings';
const overrideUnavailable =
    'The device chosen in Settings isn’t available, so MintMancer chose '
    'automatically.';
const genericCpuWarning =
    'Your graphics card can’t be used, so MintMancer will use the processor '
    '(CPU). Upscaling will be much slower, often several minutes per image.';

/// The Engine's entry for an NVIDIA GPU that can't be used for [code].
Map<String, Object?> unusableGpu(
  String code, [
  Map<String, Object?> params = const {},
]) => {
  ...usableGpu,
  'status': 'unusable',
  'reason': {'code': code, 'params': params},
};

/// The Engine's entry for the absence of GPUs, for [code].
Map<String, Object?> noGpu(String code) => {
  'id': 'gpu',
  'kind': 'gpu',
  'status': 'unusable',
  'reason': {'code': code, 'params': <String, Object?>{}},
};

void useEnglish(WidgetTester tester) {
  tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
}

/// The Device card at the top of the Image Workspace's side panel.
Finder deviceCard() => find.byKey(const ValueKey('device-card'));

Finder inCard(String text) =>
    find.descendant(of: deviceCard(), matching: find.text(text));

Finder railEntry(String label) => find.descendant(
  of: find.byKey(const ValueKey('navigation-rail')),
  matching: find.text(label),
);

Finder deviceDropdown() => find.byKey(const ValueKey('device-override'));

Future<void> openSettings(WidgetTester tester) async {
  await tester.tap(railEntry('Settings'));
  await tester.pumpAndSettle();
}

Future<void> openImageWorkspace(WidgetTester tester) async {
  await tester.tap(railEntry('Image'));
  await tester.pumpAndSettle();
}

/// Chooses [label] in the Settings page's Processing device dropdown.
Future<void> chooseDevice(WidgetTester tester, String label) async {
  await tester.tap(deviceDropdown());
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

/// Waits until the settings file saves [device] as the Device choice (null
/// for Automatic), and fails if it never does. Saving is real I/O, outside
/// the test's fake clock.
Future<void> expectSavedDevice(
  WidgetTester tester,
  File file,
  String? device,
) async {
  Object? saved;
  for (var i = 0; i < 200; i++) {
    saved = await tester.runAsync<Object?>(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return file.existsSync() ? jsonDecode(await file.readAsString()) : null;
    });
    if (saved is Map<String, Object?> &&
        saved.containsKey('device') &&
        saved['device'] == device) {
      return;
    }
    await tester.pump();
  }
  fail('the settings file never saved the Device $device: $saved');
}

/// The Device each `job.run` named, after starting one Job on [engine].
Future<String> runJobDevice(WidgetTester tester, FakeEngine engine) async {
  final images = ImageFiles(tempFolder());
  await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
  final upscale = find.widgetWithText(FilledButton, 'Upscale');
  expect(tester.widget<FilledButton>(upscale).onPressed, isNotNull);
  await tester.tap(upscale);
  await tester.pumpAndSettle();
  return engine.jobRuns.single['device']! as String;
}

void main() {
  group('the Device card', () {
    testWidgets('shows a usable GPU by name and memory', (tester) async {
      useEnglish(tester);
      await pumpApp(tester, FakeEngine(hello: helloResult()).start);

      expect(inCard('Processing on'), findsOneWidget);
      expect(inCard(gpuName), findsOneWidget);
      expect(inCard(cpuName), findsNothing);
    });

    testWidgets('prefers a usable GPU of any vendor over the CPU', (
      tester,
    ) async {
      useEnglish(tester);
      const amdGpu = <String, Object?>{
        'id': '0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0',
        'kind': 'gpu',
        'name': 'AMD Radeon RX 6800',
        'memory_bytes': 17179869184,
        'vendor_id': 0x1002,
        'device_id': 0x73BF,
        'status': 'usable',
      };
      final engine = FakeEngine(hello: helloResult(devices: [cpu, amdGpu]));
      await pumpApp(tester, engine.start);

      expect(inCard('AMD Radeon RX 6800 · 16 GB'), findsOneWidget);
      expect(await runJobDevice(tester, engine), amdGpu['id']);
    });

    testWidgets('says the Engine is getting ready while it starts', (
      tester,
    ) async {
      useEnglish(tester);
      await pumpApp(tester, silentEngine, settle: false);

      expect(inCard('Getting ready…'), findsOneWidget);
    });

    for (final (code, device, message) in [
      (
        'no_gpu',
        noGpu('no_gpu'),
        'No NVIDIA graphics card was found, so MintMancer will use the '
            'processor (CPU). Upscaling will be much slower, often several '
            'minutes per image.',
      ),
      (
        'driver_too_old',
        unusableGpu('driver_too_old', {
          'found': '531.18',
          'required': '570.65',
        }),
        'Your NVIDIA driver (version 531.18) is too old. Update it to version '
            '570.65 or newer to use your graphics card. Until then, '
            'MintMancer uses the processor (CPU), which is much slower.',
      ),
      (
        'detection_failed',
        noGpu('detection_failed'),
        'MintMancer couldn’t check your NVIDIA graphics card, so it will use '
            'the processor (CPU). Upscaling will be much slower, often several '
            'minutes per image.',
      ),
    ]) {
      testWidgets('explains $code and warns that the CPU is slow', (
        tester,
      ) async {
        useEnglish(tester);
        final engine = FakeEngine(hello: helloResult(devices: [device, cpu]));
        await pumpApp(tester, engine.start);

        expect(inCard(cpuName), findsOneWidget);
        expect(inCard(message), findsOneWidget);
      });
    }

    testWidgets('explains a reason code it does not know generically', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [unusableGpu('gpu_on_fire'), cpu]),
        validateResponses: false,
      );
      await pumpApp(tester, engine.start);

      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(genericCpuWarning), findsOneWidget);
    });

    testWidgets('explains each reason code in Vietnamese', (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('vi', 'VN')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final engine = FakeEngine(
        hello: helloResult(
          devices: [
            unusableGpu('driver_too_old', {
              'found': '531.18',
              'required': '570.65',
            }),
            cpu,
          ],
        ),
      );
      await pumpApp(tester, engine.start);

      expect(inCard('Xử lý bằng'), findsOneWidget);
      expect(inCard('Bộ xử lý (CPU)'), findsOneWidget);
      expect(
        find.descendant(
          of: deviceCard(),
          matching: find.textContaining('531.18'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: deviceCard(),
          matching: find.textContaining('570.65'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('lets the Job run on the CPU despite the warning', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [noGpu('no_gpu'), cpu]),
      );
      await pumpApp(tester, engine.start);

      expect(await runJobDevice(tester, engine), 'cpu');
    });
  });

  group('the Advanced Device override', () {
    testWidgets('lists Automatic, each detected Device and the CPU', (
      tester,
    ) async {
      useEnglish(tester);
      await pumpApp(tester, FakeEngine(hello: helloResult()).start);
      await openSettings(tester);

      expect(find.text('Advanced'), findsOneWidget);
      expect(find.text('Processing device'), findsOneWidget);
      expect(
        find.text(
          'MintMancer picks the fastest device it can use. Change this only '
          'if you have a reason to.',
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: deviceDropdown(),
          matching: find.text('Automatic (recommended)'),
        ),
        findsOneWidget,
      );

      await tester.tap(deviceDropdown());
      await tester.pumpAndSettle();
      expect(find.text(gpuName), findsOneWidget);
      expect(find.text(cpuName), findsOneWidget);
    });

    testWidgets('lists an unusable GPU, disabled', (tester) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(
          devices: [
            unusableGpu('driver_too_old', {
              'found': '531.18',
              'required': '570.65',
            }),
            cpu,
          ],
        ),
      );
      await pumpApp(tester, engine.start);
      await openSettings(tester);
      await tester.tap(deviceDropdown());
      await tester.pumpAndSettle();

      final item = find.ancestor(
        of: find.text('$gpuName (can’t be used)'),
        matching: find.byType(DropdownMenuItem<String>),
      );
      expect(tester.widget<DropdownMenuItem<String>>(item).enabled, isFalse);
    });

    testWidgets('runs Jobs on the chosen Device and says so on the card', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start);
      await openSettings(tester);

      await chooseDevice(tester, cpuName);
      await openImageWorkspace(tester);

      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(await runJobDevice(tester, engine), 'cpu');
    });

    testWidgets('persists across an App restart', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await pumpApp(
        tester,
        FakeEngine(hello: helloResult()).start,
        settingsFile: file,
      );
      await openSettings(tester);
      await chooseDevice(tester, cpuName);
      await expectSavedDevice(tester, file, 'cpu');
      await closeApp(tester);

      final engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, settingsFile: file);

      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(await runJobDevice(tester, engine), 'cpu');
      await openSettings(tester);
      expect(
        find.descendant(of: deviceDropdown(), matching: find.text(cpuName)),
        findsOneWidget,
      );
    });

    testWidgets('still applies after the Engine restarts', (tester) async {
      useEnglish(tester);
      final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      await pumpApp(tester, engines.start);
      await openSettings(tester);
      await chooseDevice(tester, cpuName);
      await openImageWorkspace(tester);

      final crashed = engines.current..crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(await runJobDevice(tester, engines.current), 'cpu');
      expect(crashed.jobRuns, isEmpty);
    });

    testWidgets(
      'chooses automatically when the restarted Engine can’t use the chosen '
      'Device, keeping the saved choice',
      (tester) async {
        useEnglish(tester);
        late final FakeEngines engines;
        engines = FakeEngines(
          () => FakeEngine(
            hello: helloResult(
              devices: [
                // The first Engine has the GPU; the restarted one doesn't.
                if (engines.started.isEmpty) usableGpu else noGpu('no_gpu'),
                cpu,
              ],
            ),
          ),
        );
        final settings = await pumpApp(tester, engines.start);
        await openSettings(tester);
        await chooseDevice(tester, gpuName);
        await openImageWorkspace(tester);
        expect(inCard(gpuName), findsOneWidget);

        engines.current.crash();
        await tester.pumpAndSettle();

        expect(engines.started, hasLength(2));
        expect(inCard(cpuName), findsOneWidget);
        expect(inCard(overrideUnavailable), findsOneWidget);
        expect(await runJobDevice(tester, engines.current), 'cpu');
        expect(settings.state.device, gpuId);
      },
    );

    testWidgets('choosing Automatic again forgets the choice', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      final engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, settingsFile: file);
      await openSettings(tester);
      await chooseDevice(tester, cpuName);
      await chooseDevice(tester, 'Automatic (recommended)');
      await openImageWorkspace(tester);

      expect(inCard(gpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsNothing);
      await expectSavedDevice(tester, file, null);
    });

    for (final (situation, devices) in [
      ('missing', [noGpu('no_gpu'), cpu]),
      (
        'unusable',
        [
          unusableGpu('driver_too_old', {
            'found': '531.18',
            'required': '570.65',
          }),
          cpu,
        ],
      ),
    ]) {
      testWidgets('chooses automatically when the chosen Device is $situation, '
          'keeping the saved choice', (tester) async {
        useEnglish(tester);
        final file = tempSettingsFile();
        await tester.runAsync(() async {
          await file.parent.create(recursive: true);
          await file.writeAsString(jsonEncode({'device': gpuId}));
        });
        final engine = FakeEngine(hello: helloResult(devices: devices));
        final settings = await pumpApp(
          tester,
          engine.start,
          settingsFile: file,
        );

        expect(inCard(cpuName), findsOneWidget);
        expect(inCard(overrideUnavailable), findsOneWidget);
        expect(await runJobDevice(tester, engine), 'cpu');
        expect(settings.state.device, gpuId);
      });
    }

    testWidgets('a GPU chosen and usable needs no note', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode({'device': gpuId}));
      });
      final engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, settingsFile: file);

      expect(inCard(gpuName), findsOneWidget);
      expect(inCard(overrideUnavailable), findsNothing);
      expect(await runJobDevice(tester, engine), gpuId);
    });

    for (final (name, content) in [
      ('of the wrong type', '{"device": 7}'),
      ('empty', '{"device": ""}'),
      // Earlier versions named a GPU by its CUDA index; GPUs are now named by
      // their hardware id, so such a choice can't name any Device any more.
      ('an earlier version\'s CUDA index', '{"device": "cuda:0"}'),
    ]) {
      testWidgets('a saved choice that is $name means Automatic', (
        tester,
      ) async {
        useEnglish(tester);
        final file = tempSettingsFile();
        await tester.runAsync(() async {
          await file.parent.create(recursive: true);
          await file.writeAsString(content);
        });
        final settings = await pumpApp(
          tester,
          FakeEngine(hello: helloResult()).start,
          settingsFile: file,
        );

        expect(settings.state.device, isNull);
        expect(inCard(gpuName), findsOneWidget);
        expect(inCard(overrideUnavailable), findsNothing);
      });
    }
  });

  group('after the Engine crashes during GPU Jobs', () {
    /// What the settings file holds, or null when there is none, once any
    /// save in progress has had time to finish. Saving is real I/O, outside
    /// the test's fake clock.
    Future<String?> settingsFileContent(WidgetTester tester, File file) =>
        tester.runAsync<String?>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return file.existsSync() ? await file.readAsString() : null;
        });

    /// Runs the image's Job again (Try again after a failure, Upscale after
    /// a cancel), or starts the first one on a new image, and returns the
    /// Device its `job.run` named on the current Engine.
    Future<String> nextJobDevice(
      WidgetTester tester,
      FakeEngines engines,
    ) async {
      final tryAgain = find.text('Try again');
      if (tryAgain.evaluate().isNotEmpty) {
        await tester.tap(tryAgain);
      } else {
        final upscale = find.widgetWithText(FilledButton, 'Upscale');
        if (find.byKey(const ValueKey('error-card')).evaluate().isEmpty &&
            find.text('Upscaling cancelled.').evaluate().isEmpty) {
          final images = ImageFiles(tempFolder());
          await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
        }
        await tester.tap(upscale);
      }
      await tester.pumpAndSettle();
      expect(engines.current.runningJob, isNotNull);
      return engines.current.jobRuns.last['device']! as String;
    }

    /// Runs a Job on [gpuId] and crashes the Engine during it.
    Future<void> crashDuringGpuJob(
      WidgetTester tester,
      FakeEngines engines,
    ) async {
      expect(await nextJobDevice(tester, engines), gpuId);
      engines.current.crash();
      await tester.pumpAndSettle();
    }

    for (final (choice, saved) in [
      ('Automatic', null),
      ('the GPU chosen in Settings', gpuId),
    ]) {
      testWidgets('twice in a row: runs the next Jobs on the CPU for the '
          'session, keeping $choice in Settings', (tester) async {
        useEnglish(tester);
        final file = tempSettingsFile();
        final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
        final settings = await pumpApp(
          tester,
          engines.start,
          settingsFile: file,
        );
        if (saved != null) {
          await openSettings(tester);
          await chooseDevice(tester, gpuName);
          await expectSavedDevice(tester, file, saved);
          await openImageWorkspace(tester);
        }
        final before = await settingsFileContent(tester, file);

        await crashDuringGpuJob(tester, engines);
        await crashDuringGpuJob(tester, engines);

        expect(engines.started, hasLength(3));
        expect(inCard(cpuName), findsOneWidget);
        expect(await nextJobDevice(tester, engines), 'cpu');

        // Stays on the CPU after a further restart.
        engines.current.crash();
        await tester.pumpAndSettle();
        expect(engines.started, hasLength(4));
        expect(inCard(cpuName), findsOneWidget);
        expect(await nextJobDevice(tester, engines), 'cpu');

        expect(settings.state.device, saved);
        expect(await settingsFileContent(tester, file), before);
      });
    }

    testWidgets('keeps the GPU when a GPU Job made progress in between, '
        'even one that failed', (tester) async {
      useEnglish(tester);
      final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      await pumpApp(tester, engines.start);

      await crashDuringGpuJob(tester, engines);
      expect(await nextJobDevice(tester, engines), gpuId);
      engines.current
        ..progress(1, 4)
        ..fail('out_of_memory');
      await tester.pumpAndSettle();
      await crashDuringGpuJob(tester, engines);

      expect(inCard(gpuName), findsOneWidget);
      expect(await nextJobDevice(tester, engines), gpuId);
    });

    testWidgets('a GPU Job the Engine answered just after its process exited '
        'doesn’t count as a crash', (tester) async {
      useEnglish(tester);
      final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      await pumpApp(tester, engines.start);

      await crashDuringGpuJob(tester, engines);
      expect(await nextJobDevice(tester, engines), gpuId);
      engines.current
        ..progress(1, 4)
        ..exitLeavingPipesOpen();
      await tester.pump();
      engines.current.succeed();
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
      expect(engines.started, hasLength(3));
      expect(inCard(gpuName), findsOneWidget);
    });

    for (final code in ['out_of_memory', 'internal']) {
      testWidgets('a GPU Job that failed with $code just after its process '
          'exited counts as a crash during the Job', (tester) async {
        useEnglish(tester);
        final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
        await pumpApp(tester, engines.start);

        await crashDuringGpuJob(tester, engines);
        expect(await nextJobDevice(tester, engines), gpuId);
        engines.current
          ..progress(1, 4)
          ..exitLeavingPipesOpen();
        await tester.pump();
        engines.current.fail(code);
        await tester.pump(const Duration(seconds: 7));
        await tester.pumpAndSettle();

        expect(engines.started, hasLength(3));
        expect(inCard(cpuName), findsOneWidget);
        expect(await nextJobDevice(tester, engines), 'cpu');
      });
    }

    testWidgets('a crash while a GPU Job’s cancel is pending counts', (
      tester,
    ) async {
      useEnglish(tester);
      final engines = FakeEngines(
        () => FakeEngine(hello: helloResult(), hangsOnCancel: true),
      );
      await pumpApp(tester, engines.start);

      await crashDuringGpuJob(tester, engines);
      expect(await nextJobDevice(tester, engines), gpuId);
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(seconds: 1));
      engines.current.crash();
      await tester.pumpAndSettle();

      expect(find.text('Upscaling cancelled.'), findsOneWidget);
      expect(engines.started, hasLength(3));
      expect(inCard(cpuName), findsOneWidget);
    });

    testWidgets('a GPU Job that failed before any progress in between doesn’t '
        'reset the count', (tester) async {
      useEnglish(tester);
      final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      await pumpApp(tester, engines.start);

      await crashDuringGpuJob(tester, engines);
      expect(await nextJobDevice(tester, engines), gpuId);
      engines.current.fail('out_of_memory');
      await tester.pumpAndSettle();
      await crashDuringGpuJob(tester, engines);

      expect(inCard(cpuName), findsOneWidget);
      expect(await nextJobDevice(tester, engines), 'cpu');
    });

    testWidgets('an Engine the App ended because a cancelled GPU Job didn’t '
        'stop doesn’t count as a crash', (tester) async {
      useEnglish(tester);
      late final FakeEngines engines;
      engines = FakeEngines(
        () => FakeEngine(
          hello: helloResult(),
          hangsOnCancel: engines.started.isEmpty,
        ),
      );
      await pumpApp(tester, engines.start);

      expect(await nextJobDevice(tester, engines), gpuId);
      await tester.tap(find.text('Cancel'));
      await tester.pump(
        EngineTimings.production.cancelTimeout +
            const Duration(milliseconds: 100),
      );
      await tester.pumpAndSettle();
      expect(engines.started, hasLength(2));
      await crashDuringGpuJob(tester, engines);

      expect(inCard(gpuName), findsOneWidget);
      expect(await nextJobDevice(tester, engines), gpuId);
    });
  });
}
