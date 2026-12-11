import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';
import 'support/packages.dart';

const engineStopped =
    'MintMancer’s processing engine stopped unexpectedly. It has restarted, '
    'so you can try again.';

void main() {
  late FakeEngines engines;
  late ImageFiles images;

  setUp(() {
    // English, whatever the machine's language.
    TestWidgetsFlutterBinding.instance.platformDispatcher.localesTestValue = [
      const Locale('en', 'US'),
    ];
  });
  tearDown(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher
        .clearLocalesTestValue();
  });

  /// Pumps the App with a new Engine made by [make] each time it starts one,
  /// by default one with a usable GPU and the default Model.
  ///
  /// The fakes are made inside the test, so that their messages run on the
  /// test's clock.
  Future<void> pumpEnglishApp(
    WidgetTester tester, {
    FakeEngine Function()? make,
  }) async {
    images = ImageFiles(tempFolder());
    engines = FakeEngines(make ?? () => FakeEngine(hello: helloResult()));
    await pumpApp(tester, engines.start);
  }

  Finder upscaleButton() => find.widgetWithText(FilledButton, 'Upscale');

  bool upscaleEnabled(WidgetTester tester) =>
      tester.widget<FilledButton>(upscaleButton()).onPressed != null;

  bool cancelEnabled(WidgetTester tester) =>
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Cancel'))
          .onPressed !=
      null;

  /// Chooses a 1200 × 800 PNG and starts upscaling it.
  Future<void> startJob(WidgetTester tester) async {
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    expect(engines.current.runningJob, isNotNull);
  }

  /// Pumps until the App's Engine starter has started [count] Engines
  /// through [FakeEngines.spawn], then lets the last handshake finish. The
  /// starter reads the packages folder first, which is real I/O, outside the
  /// test's fake clock.
  Future<void> pumpUntilStarted(WidgetTester tester, int count) async {
    for (var i = 0; i < 200 && engines.started.length < count; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(engines.started, hasLength(count));
    await pumpUntilSpawned(tester, engines.current);
  }

  group('the Engine stops during a Job', () {
    testWidgets('says so, keeps the image and restarts the Engine', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(find.text(engineStopped), findsOneWidget);
      expect(find.text('Upscaling…'), findsNothing);
      expect(find.text('beach.png'), findsOneWidget);
      expect(engines.started, hasLength(2));
      expect(find.text('NVIDIA GeForce RTX 5070'), findsOneWidget);
      expect(upscaleEnabled(tester), isTrue);
    });

    testWidgets('Try again runs the Job on the restarted Engine', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      final crashed = engines.current..crash();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(crashed.jobRuns, hasLength(1));
      expect(engines.current, isNot(crashed));
      expect(engines.current.runningJob, isNotNull);
      expect(find.text('Upscaling…'), findsOneWidget);

      engines.current.succeed();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('result-image')), findsOneWidget);
    });

    testWidgets('restarts it again after another Job stops it', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      engines.current.crash();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(find.text(engineStopped), findsOneWidget);
      expect(engines.started, hasLength(3));
      expect(upscaleEnabled(tester), isTrue);
    });
  });

  group('the Engine stops between Jobs', () {
    testWidgets('restarts it, and the next Job runs on it', (tester) async {
      await pumpEnglishApp(tester);
      final crashed = engines.current..crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(find.text('NVIDIA GeForce RTX 5070'), findsOneWidget);

      await startJob(tester);
      expect(crashed.jobRuns, isEmpty);
      expect(find.byKey(const ValueKey('error-card')), findsNothing);
    });

    testWidgets('gives up when the restarted Engine stops before any Job', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      engines.current.crash();
      await tester.pumpAndSettle();

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(
        find.textContaining('could not start its processing engine'),
        findsOneWidget,
      );
    });
  });

  group('a cancelled Job that doesn’t stop', () {
    for (final MapEntry(key: name, value: make) in {
      'the cancel is never answered': () =>
          FakeEngine(hello: helloResult(), hangsOnCancel: true),
      'the cancel is answered': () =>
          FakeEngine(hello: helloResult(), cancelStopsJob: false),
    }.entries) {
      testWidgets('$name: stops the Engine after 5 s and restarts it', (
        tester,
      ) async {
        await pumpEnglishApp(tester, make: make);
        await startJob(tester);
        final stuck = engines.current;

        await tester.tap(find.text('Cancel'));
        await tester.pump(const Duration(milliseconds: 4900));

        expect(stuck.killed, isFalse);
        expect(cancelEnabled(tester), isFalse);

        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();

        expect(stuck.killed, isTrue);
        expect(find.text('Upscaling cancelled.'), findsOneWidget);
        expect(find.byKey(const ValueKey('error-card')), findsNothing);
        expect(engines.started, hasLength(2));
        expect(upscaleEnabled(tester), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(engines.current.runningJob, isNotNull);
      });
    }

    testWidgets('keeps the Engine when the Job stops within 5 s', (
      tester,
    ) async {
      await pumpEnglishApp(
        tester,
        make: () => FakeEngine(hello: helloResult(), cancelStopsJob: false),
      );
      await startJob(tester);

      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(seconds: 4));
      engines.current.fail('cancelled');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 10));

      expect(engines.current.killed, isFalse);
      expect(engines.started, hasLength(1));
      expect(find.text('Upscaling cancelled.'), findsOneWidget);
    });
  });

  testWidgets('restarts the Engine with the packages folder and import path '
      'it started it with', (tester) async {
    final packages = tempFolder();
    installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
    engines = FakeEngines(() => FakeEngine(hello: helloResult()));
    await pumpApp(
      tester,
      engineProcessStarter(
        environment: {
          enginePythonVariable:
              r'C:\Users\Test\mintmancer\engine\.venv\Scripts\python.exe',
          packagesFolderVariable: packages.path,
        },
        readRuntimePackages: readRuntimePackages,
        spawn: engines.spawn,
      ),
      settle: false,
    );
    await pumpUntilStarted(tester, 1);
    final first = engines.current;

    first.crash();
    await pumpUntilStarted(tester, 2);

    final restarted = engines.current;
    expect(restarted, isNot(first));
    expect(restarted.executable, first.executable);
    expect(restarted.arguments, [
      '-m',
      'mintmancer_engine',
      '--packages-dir',
      packages.path,
    ]);
    expect(restarted.environment, {
      'PYTHONPATH': importPath(
        packages,
        'torch-cuda',
        '2.5.1',
        'Lib/site-packages',
      ),
    });
    expect(find.text('NVIDIA GeForce RTX 5070'), findsOneWidget);
  });
}
