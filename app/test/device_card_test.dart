import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

const cpuName = 'Processor (CPU)';
const gpuName = 'NVIDIA GeForce RTX 5070 · 12 GB';
const chosenInSettings = 'Chosen in Settings';
const overrideUnavailable =
    'The device chosen in Settings isn’t available, so MintMancer chose '
    'automatically.';
const gpuOffWarning =
    'The graphics driver crashed twice during upscaling, so MintMancer '
    'turned off your graphics card until it restarts and uses the processor '
    '(CPU), which is much slower. Updating your graphics driver may help. To '
    'always use the processor, choose it in Settings.';
const settingsChoiceSetAside =
    'The graphics card chosen in Settings will be used again when MintMancer '
    'restarts.';
const noDeviceAfterGpuCrashes =
    'The graphics driver crashed twice during upscaling, so MintMancer '
    'turned off your graphics card, and the processor (CPU) can’t be used '
    'either. Update your graphics driver, then restart MintMancer. If it '
    'happens again, use Copy diagnostics in About when you report it.';

/// What the Device card adds to each reason when Jobs run on the CPU.
const cpuSlowNote =
    'MintMancer will use the processor (CPU), which is much slower: with '
    'the High quality Model, a Full HD image takes about 4 minutes.';
const integratedGpuName = 'AMD Radeon(TM) Graphics · 8 GB';
const cpuTimeEstimate =
    'On the processor (CPU), a Full HD image takes about 4 minutes with the '
    'High quality Model.';

/// The word Settings in it is a link, which stands as U+FFFC in the text.
const cpuBeforeIntegrated =
    'MintMancer uses the processor (CPU), because integrated graphics can be '
    'much slower. You can try yours in \uFFFC. $cpuTimeEstimate';
const integratedGpuNote =
    'Integrated graphics can be much slower than the processor (CPU). If '
    'upscaling feels slow, switch to Automatic or the processor in Settings.';
const genericCpuWarning = 'Your graphics card can’t be used. $cpuSlowNote';

/// How the settings file saves [usableGpu] as the Device choice.
const savedGpu = <String, Object?>{
  'id': gpuId,
  'vendor_id': 0x10DE,
  'device_id': 0x2F04,
  'name': 'NVIDIA GeForce RTX 5070',
};

/// A usable AMD GPU, as the Engine reports it.
const amdGpu = <String, Object?>{
  'id': '0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0',
  'kind': 'gpu',
  'name': 'AMD Radeon RX 6800',
  'memory_bytes': 17179869184,
  'vendor_id': 0x1002,
  'device_id': 0x73BF,
  'gpu_type': 'discrete',
  'status': 'usable',
};
const amdGpuName = 'AMD Radeon RX 6800 · 16 GB';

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
/// for Automatic), in its JSON shape, and fails if it never does. Saving is real I/O, outside
/// the test's fake clock.
Future<void> expectSavedDevice(
  WidgetTester tester,
  File file,
  Map<String, Object?>? device,
) async {
  Object? saved;
  for (var i = 0; i < 200; i++) {
    saved = await tester.runAsync<Object?>(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return file.existsSync() ? jsonDecode(await file.readAsString()) : null;
    });
    if (saved is Map<String, Object?> &&
        saved.containsKey('device') &&
        jsonEncode(saved['device']) == jsonEncode(device)) {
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

    testWidgets('prefers a usable discrete GPU of any vendor over the CPU', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(hello: helloResult(devices: [cpu, amdGpu]));
      await pumpApp(tester, engine.start);

      expect(inCard(amdGpuName), findsOneWidget);
      expect(await runJobDevice(tester, engine), amdGpu['id']);
    });

    testWidgets('says the Engine is getting ready while it starts', (
      tester,
    ) async {
      useEnglish(tester);
      await pumpApp(tester, silentEngine, settle: false);

      expect(inCard('Getting ready…'), findsOneWidget);
    });

    for (final (code, device, reason) in [
      ('no_gpu', noGpu('no_gpu'), 'No graphics card was found.'),
      (
        'no_vulkan_driver',
        noGpu('no_vulkan_driver'),
        'No graphics driver that MintMancer can use was found. Install or '
            'update the driver for your graphics card.',
      ),
      (
        'detection_failed',
        noGpu('detection_failed'),
        'MintMancer couldn’t check your graphics card. Updating your graphics '
            'driver may help. If it doesn’t, use Copy diagnostics in About '
            'when you report it.',
      ),
      (
        'no_fp16',
        unusableGpu('no_fp16'),
        'Your graphics card doesn’t support the half-precision (FP16) '
            'calculations MintMancer needs, and updating its driver won’t '
            'change that.',
      ),
      (
        'no_cuda',
        unusableGpu('no_cuda'),
        'The PyTorch package can’t use your graphics card. It needs an NVIDIA '
            'graphics card and a PyTorch build with CUDA.',
      ),
      (
        'driver_too_old',
        unusableGpu('driver_too_old', {
          'found': '531.18',
          'required': '570.65',
        }),
        'Your NVIDIA driver (version 531.18) is too old for the PyTorch '
            'package. Update it to version 570.65 or newer to use your '
            'graphics card.',
      ),
    ]) {
      testWidgets('explains $code and says how slow the CPU is', (
        tester,
      ) async {
        useEnglish(tester);
        final engine = FakeEngine(hello: helloResult(devices: [device, cpu]));
        await pumpApp(tester, engine.start);

        expect(inCard(cpuName), findsOneWidget);
        expect(inCard('$reason $cpuSlowNote'), findsOneWidget);
        // Only PyTorch's reasons are about NVIDIA.
        if (!{'no_cuda', 'driver_too_old'}.contains(code)) {
          expect(reason, isNot(contains('NVIDIA')));
        }
      });
    }

    testWidgets('explains runtime_unavailable: no Device can be used', (
      tester,
    ) async {
      useEnglish(tester);
      const reason = {
        'code': 'runtime_unavailable',
        'params': <String, Object?>{},
      };
      final engine = FakeEngine(
        hello: helloResult(
          devices: [
            {...usableGpu, 'status': 'unusable', 'reason': reason},
            {...cpu, 'status': 'unusable', 'reason': reason},
          ],
        ),
      );
      await pumpApp(tester, engine.start);

      expect(inCard('No device can be used for upscaling.'), findsOneWidget);
      expect(
        inCard(
          'MintMancer’s processing components are missing or damaged. '
          'Reinstall MintMancer to fix this.',
        ),
        findsOneWidget,
      );
    });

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

  group('with an integrated GPU', () {
    /// The Device card's background color.
    Color? cardColor(WidgetTester tester) =>
        (tester.widget<DecoratedBox>(deviceCard()).decoration as BoxDecoration)
            .color;

    Color neutral(WidgetTester tester) =>
        Theme.of(tester.element(deviceCard())).colorScheme.surfaceContainer;

    testWidgets('Automatic uses the CPU, says why and how long it takes, and '
        'leads to Settings', (tester) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [integratedGpu, cpu]),
      );
      await pumpApp(tester, engine.start);

      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(cpuBeforeIntegrated), findsOneWidget);
      expect(cardColor(tester), neutral(tester));
      expect(await runJobDevice(tester, engine), 'cpu');

      await tester.tap(inCard('Settings'));
      await tester.pumpAndSettle();
      expect(deviceDropdown(), findsOneWidget);
      expect(find.text('Now using: $cpuName'), findsOneWidget);
    });

    testWidgets('Automatic uses a discrete GPU listed after it', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [integratedGpu, usableGpu, cpu]),
      );
      await pumpApp(tester, engine.start);

      expect(inCard(gpuName), findsOneWidget);
      expect(inCard(cpuBeforeIntegrated), findsNothing);
      expect(await runJobDevice(tester, engine), gpuId);
      await openSettings(tester);
      expect(find.text('Now using: $gpuName'), findsOneWidget);
    });

    testWidgets('and a discrete GPU that can’t be used: gives its reason too', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(
          devices: [unusableGpu('gpu_on_fire'), integratedGpu, cpu],
        ),
        validateResponses: false,
      );
      await pumpApp(tester, engine.start);

      expect(
        inCard('Your graphics card can’t be used. $cpuBeforeIntegrated'),
        findsOneWidget,
      );
      expect(await runJobDevice(tester, engine), 'cpu');
    });

    testWidgets('the CPU chosen by the user keeps its own note', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [integratedGpu, cpu]),
      );
      await pumpApp(tester, engine.start);
      await openSettings(tester);
      await chooseDevice(tester, cpuName);
      expect(find.textContaining('Now using'), findsNothing);
      await openImageWorkspace(tester);

      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(inCard(cpuBeforeIntegrated), findsNothing);
      expect(inCard('Settings'), findsNothing);
    });

    testWidgets('chosen by the user: is used, with a neutral note', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [usableGpu, integratedGpu, cpu]),
      );
      await pumpApp(tester, engine.start);
      await openSettings(tester);
      await chooseDevice(tester, integratedGpuName);
      await openImageWorkspace(tester);

      expect(inCard(integratedGpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(inCard(integratedGpuNote), findsOneWidget);
      expect(cardColor(tester), neutral(tester));
      expect(await runJobDevice(tester, engine), integratedGpu['id']);
    });

    testWidgets('a discrete GPU chosen by the user has no such note', (
      tester,
    ) async {
      useEnglish(tester);
      final engine = FakeEngine(
        hello: helloResult(devices: [usableGpu, integratedGpu, cpu]),
      );
      await pumpApp(tester, engine.start);
      await openSettings(tester);
      await chooseDevice(tester, gpuName);
      await openImageWorkspace(tester);

      expect(inCard(chosenInSettings), findsOneWidget);
      expect(inCard(integratedGpuNote), findsNothing);
    });

    testWidgets('two crashes on the discrete GPU switch to the CPU', (
      tester,
    ) async {
      useEnglish(tester);
      final engines = FakeEngines(
        () => FakeEngine(
          hello: helloResult(devices: [usableGpu, integratedGpu, cpu]),
        ),
      );
      await pumpApp(tester, engines.start);

      expect(await runJobDevice(tester, engines.current), gpuId);
      engines.current.crash();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(engines.current.jobRuns.single['device'], gpuId);
      engines.current.crash();
      await tester.pumpAndSettle();

      expect(inCard(gpuOffWarning), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(engines.current.jobRuns.single['device'], 'cpu');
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
          'MintMancer picks the device that is usually fastest. Change this '
          'only if you have a reason to.',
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
      await expectSavedDevice(tester, file, {'id': 'cpu'});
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
        expect(settings.state.device?.id, gpuId);
      },
    );

    testWidgets('saves a chosen GPU with its vendor id, device id and name', (
      tester,
    ) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await pumpApp(
        tester,
        FakeEngine(hello: helloResult()).start,
        settingsFile: file,
      );
      await openSettings(tester);

      await chooseDevice(tester, gpuName);

      await expectSavedDevice(tester, file, savedGpu);
    });

    testWidgets('still uses a saved GPU whose id changed, by its vendor id, '
        'device id and name', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'device': {
              'id': '11111111-2222-3333-4444-555555555555',
              'vendor_id': 0x10DE,
              'device_id': 0x2F04,
              'name': 'NVIDIA GeForce RTX 5070',
            },
          }),
        );
      });
      // Automatic would choose the AMD GPU, listed first.
      final engine = FakeEngine(
        hello: helloResult(devices: [amdGpu, usableGpu, cpu]),
      );
      await pumpApp(tester, engine.start, settingsFile: file);

      expect(inCard(gpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(await runJobDevice(tester, engine), gpuId);
      await openSettings(tester);
      expect(
        find.descendant(of: deviceDropdown(), matching: find.text(gpuName)),
        findsOneWidget,
      );
    });

    testWidgets('chooses automatically, and says so, when a saved GPU matches '
        'no Device', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'device': {
              'id': '11111111-2222-3333-4444-555555555555',
              'vendor_id': 0x10DE,
              'device_id': 0x2684,
              'name': 'NVIDIA GeForce RTX 4090',
            },
          }),
        );
      });
      final engine = FakeEngine(
        hello: helloResult(devices: [amdGpu, usableGpu, cpu]),
      );
      await pumpApp(tester, engine.start, settingsFile: file);

      expect(inCard(amdGpuName), findsOneWidget);
      expect(inCard(overrideUnavailable), findsOneWidget);
      expect(await runJobDevice(tester, engine), amdGpu['id']);
    });

    testWidgets('chooses automatically, and says so, when a saved GPU whose '
        'id changed matches two identical GPUs', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          jsonEncode({
            'device': {
              ...savedGpu,
              'id': '11111111-2222-3333-4444-555555555555',
            },
          }),
        );
      });
      // The schema validator fails on a const map built with a spread.
      final twin = <String, Object?>{
        ...usableGpu,
        'id': 'ffffffff-2222-3333-4444-555555555555',
      };
      final engine = FakeEngine(
        hello: helloResult(devices: [usableGpu, twin, cpu]),
      );
      await pumpApp(tester, engine.start, settingsFile: file);

      expect(inCard(gpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsNothing);
      expect(inCard(overrideUnavailable), findsOneWidget);
    });

    testWidgets('a Device picked while the Engine restarts keeps the saved '
        'choice', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode({'device': 'cpu'}));
      });
      late final FakeEngines engines;
      engines = FakeEngines(
        () => FakeEngine(
          hello: helloResult(),
          // The restarted Engine never finishes its handshake.
          hangsOnHello: engines.started.isNotEmpty,
        ),
      );
      final settings = await pumpApp(tester, engines.start, settingsFile: file);
      await openSettings(tester);
      await tester.tap(deviceDropdown());
      await tester.pumpAndSettle();

      engines.current.crash();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(engines.started, hasLength(2));
      await tester.tap(find.text(gpuName).last, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 500));

      expect(settings.state.device?.id, 'cpu');
    });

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
        expect(settings.state.device?.id, gpuId);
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

    for (final (choice, saved) in <(String, Map<String, Object?>?)>[
      ('Automatic', null),
      ('the GPU chosen in Settings', savedGpu),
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
        expect(inCard(gpuOffWarning), findsOneWidget);
        expect(inCard(chosenInSettings), findsNothing);
        expect(
          inCard(settingsChoiceSetAside),
          saved == null ? findsNothing : findsOneWidget,
        );
        expect(await nextJobDevice(tester, engines), 'cpu');

        // Stays on the CPU after a further restart.
        engines.current.crash();
        await tester.pumpAndSettle();
        expect(engines.started, hasLength(4));
        expect(inCard(cpuName), findsOneWidget);
        expect(await nextJobDevice(tester, engines), 'cpu');

        expect(settings.state.device?.id, saved?['id']);
        expect(await settingsFileContent(tester, file), before);
      });
    }

    testWidgets('the CPU chosen in Settings afterwards shows as chosen, with '
        'no warning', (tester) async {
      useEnglish(tester);
      final file = tempSettingsFile();
      final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      await pumpApp(tester, engines.start, settingsFile: file);

      await crashDuringGpuJob(tester, engines);
      await crashDuringGpuJob(tester, engines);
      await openSettings(tester);
      await chooseDevice(tester, cpuName);
      await expectSavedDevice(tester, file, {'id': 'cpu'});
      await openImageWorkspace(tester);

      expect(inCard(cpuName), findsOneWidget);
      expect(inCard(chosenInSettings), findsOneWidget);
      expect(inCard(gpuOffWarning), findsNothing);
    });

    testWidgets('with no usable CPU: says why no Device is left', (
      tester,
    ) async {
      useEnglish(tester);
      final engines = FakeEngines(
        () => FakeEngine(
          hello: helloResult(
            devices: [
              usableGpu,
              {
                ...cpu,
                'status': 'unusable',
                'reason': {
                  'code': 'runtime_unavailable',
                  'params': <String, Object?>{},
                },
              },
            ],
          ),
        ),
      );
      await pumpApp(tester, engines.start);

      await crashDuringGpuJob(tester, engines);
      await crashDuringGpuJob(tester, engines);

      expect(inCard('No device can be used for upscaling.'), findsOneWidget);
      expect(inCard(noDeviceAfterGpuCrashes), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Upscale'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Upscale'))
            .onPressed,
        isNull,
      );
    });
  });
}
