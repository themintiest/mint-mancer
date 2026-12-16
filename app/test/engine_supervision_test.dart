import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';

const engineStopped =
    'MintMancer’s processing engine stopped unexpectedly. MintMancer is '
    'restarting it, so you can try again once it’s ready.';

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
  late EngineSupervisor supervisor;

  Future<void> pumpEnglishApp(
    WidgetTester tester, {
    FakeEngine Function()? make,
  }) async {
    images = ImageFiles(tempFolder());
    engines = FakeEngines(make ?? () => FakeEngine(hello: helloResult()));
    await pumpApp(
      tester,
      engines.start,
      onSupervisor: (created) => supervisor = created,
    );
  }

  Finder upscaleButton() => find.widgetWithText(FilledButton, 'Upscale');

  bool upscaleEnabled(WidgetTester tester) =>
      tester.widget<FilledButton>(upscaleButton()).onPressed != null;

  bool cancelEnabled(WidgetTester tester) =>
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Cancel'))
          .onPressed !=
      null;

  Finder engineFailed() =>
      find.textContaining('could not start its processing engine');

  /// Chooses a 1200 × 800 PNG and starts upscaling it.
  Future<void> startJob(WidgetTester tester) async {
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    expect(engines.current.runningJob, isNotNull);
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
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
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
      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
    });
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
    expect(engineFailed(), findsOneWidget);
  });

  testWidgets('a cancelled Job that doesn’t stop: ends the Engine after 5 s, '
      'says the Job was cancelled, and restarts it', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(hello: helloResult(), hangsOnCancel: true),
    );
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

    await tester.tap(upscaleButton());
    await tester.pumpAndSettle();
    expect(engines.current.runningJob, isNotNull);
  });

  group('a Job the Engine didn’t finish leaves no files behind', () {
    testWidgets('the Engine stops', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      final paths = engines.current.writePartialOutput();

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(find.text(engineStopped), findsOneWidget);
      for (final path in paths) {
        expect(File(path).existsSync(), isFalse, reason: path);
      }
    });

    testWidgets('the App ends it after a cancel, and it takes a while to '
        'exit', (tester) async {
      await pumpEnglishApp(
        tester,
        make: () => FakeEngine(
          hello: helloResult(),
          hangsOnCancel: true,
          exitDelay: engines.started.isEmpty
              ? const Duration(seconds: 3)
              : Duration.zero,
        ),
      );
      await startJob(tester);
      final paths = engines.current.writePartialOutput();

      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 5100));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.text('Upscaling cancelled.'), findsOneWidget);
      for (final path in paths) {
        expect(File(path).existsSync(), isFalse, reason: path);
      }
    });

    testWidgets('the App gives up waiting for it to exit, restarts, and '
        'deletes them again once it has', (tester) async {
      await pumpEnglishApp(
        tester,
        make: () => FakeEngine(
          hello: helloResult(),
          hangsOnCancel: true,
          exitDelay: engines.started.isEmpty
              ? const Duration(seconds: 8)
              : Duration.zero,
        ),
      );
      await startJob(tester);
      final stuck = engines.current;
      final paths = stuck.writePartialOutput();

      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 5100));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(stuck.exited, isFalse);
      expect(engines.started, hasLength(2));
      expect(find.text('Upscaling cancelled.'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(stuck.exited, isTrue);
      for (final path in paths) {
        expect(File(path).existsSync(), isFalse, reason: path);
      }
    });
  });

  testWidgets('the failed screen offers Try again, which starts a fresh '
      'Engine', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => engines.started.isEmpty
          ? FakeEngine()
          : FakeEngine(hello: helloResult()),
    );
    expect(engineFailed(), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
    await tester.pumpAndSettle();

    expect(engineFailed(), findsNothing);
    expect(engines.started, hasLength(2));
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('says so when the Engine doesn’t come back after a change, and '
      'Try again starts a fresh one', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => engines.started.length == 1
          ? FakeEngine()
          : FakeEngine(hello: helloResult()),
    );

    unawaited(supervisor.withEngineStopped(() async {}));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'MintMancer’s processing engine didn’t start again after a change. '
        'Try again, or reinstall MintMancer if this keeps happening.',
      ),
      findsOneWidget,
    );
    expect(engineFailed(), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Try again'));
    await tester.pumpAndSettle();

    expect(engines.started, hasLength(3));
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('while a change waits for the running Job, the Engine shows as '
      'getting ready, and the Job finishes', (tester) async {
    await pumpEnglishApp(tester);
    await startJob(tester);

    unawaited(supervisor.withEngineStopped(() async {}));
    await tester.pump();
    await tester.pump();

    expect(find.text('Getting ready…'), findsOneWidget);
    expect(find.text('Upscaling…'), findsOneWidget);

    engines.current.succeed();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('preview')), findsOneWidget);
    expect(engines.started, hasLength(2));
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });
}
