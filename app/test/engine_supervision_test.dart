import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';

import 'support/app.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';
import 'support/packages.dart';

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

  Finder engineFailed() =>
      find.textContaining('could not start its processing engine');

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

  testWidgets('notices an Engine that exits while its stdout stays open', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await startJob(tester);
    final exited = engines.current;

    exited.exitLeavingPipesOpen();
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();

    expect(find.text(engineStopped), findsOneWidget);
    expect(find.text('Upscaling…'), findsNothing);
    expect(engines.started, hasLength(2));
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('replaces an Engine that exits with its pipes held open '
      'within about a second, and stops reading them', (tester) async {
    await pumpEnglishApp(tester);
    final exited = engines.current;
    expect(exited.pipesRead, isTrue);

    exited.exitLeavingPipesOpen();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pump();

    expect(engines.started, hasLength(2));
    expect(exited.pipesRead, isFalse);
    await tester.pumpAndSettle();
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('copies the stderr of a restarted Engine that exited with its '
      'pipes held open', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        stderrText: 'Fatal Python error: Segmentation fault\n',
      ),
    );
    engines.current.crash();
    await tester.pumpAndSettle();
    engines.current.exitLeavingPipesOpen();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(engineFailed(), findsOneWidget);

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('  Exit code: 1\n'));
    expect(copied, contains('    Fatal Python error: Segmentation fault\n'));
  });

  testWidgets('copies stderr that keeps arriving for a while after the '
      'Engine exits', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpEnglishApp(tester);
    engines.current.crash();
    await tester.pumpAndSettle();
    final restarted = engines.current..exitLeavingPipesOpen();

    // The traceback reaches the App in chunks, each within 150 ms of the
    // last, past the 1 s the App gives stdout after the exit.
    await tester.pump(const Duration(milliseconds: 1100));
    for (final line in [
      'Fatal Python error: Segmentation fault\n',
      'Current thread 0x1 (most recent call first):\n',
      '  File "upscale.py", line 1 in run\n',
    ]) {
      restarted.writeStderr(line);
      await tester.pump(const Duration(milliseconds: 150));
    }
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(engineFailed(), findsOneWidget);
    expect(restarted.pipesRead, isFalse);

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('    Fatal Python error: Segmentation fault\n'));
    expect(copied, contains('in run\n'));
  });

  testWidgets('sends nothing to an Engine that has exited, even while its '
      'stdout stays open', (tester) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
    final exited = engines.current..exitLeavingPipesOpen();
    await tester.pump();

    await tester.tap(upscaleButton(), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(exited.jobRuns, isEmpty);
    expect(find.byKey(const ValueKey('error-card')), findsNothing);
    expect(engines.started, hasLength(2));
  });

  testWidgets('shows the Engine as starting the moment its process exits', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

    engines.current.exitLeavingPipesOpen();
    await tester.pump();
    await tester.pump();

    expect(find.text('Getting ready…'), findsOneWidget);
    expect(upscaleEnabled(tester), isFalse);

    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(engines.started, hasLength(2));
    expect(upscaleEnabled(tester), isTrue);
  });

  testWidgets('a Job the Engine answered just before it exited succeeds', (
    tester,
  ) async {
    await pumpEnglishApp(tester);
    await startJob(tester);

    engines.current
      ..succeed()
      ..exitLeavingPipesOpen();
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('preview')), findsOneWidget);
    expect(find.text(engineStopped), findsNothing);
    expect(engines.started, hasLength(2));
  });

  testWidgets('a Cancel pressed while a crashed Engine exits reports the Job '
      'cancelled', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        exitDelay: engines.started.isEmpty
            ? const Duration(seconds: 3)
            : Duration.zero,
      ),
    );
    await startJob(tester);

    engines.current.crash();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('Upscaling cancelled.'), findsOneWidget);
    expect(find.text(engineStopped), findsNothing);
    expect(engines.started, hasLength(2));
  });

  group('the Engine stops between Jobs', () {
    testWidgets('restarts it, and the next Job runs on it', (tester) async {
      await pumpEnglishApp(tester);
      final crashed = engines.current..crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);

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

        await tester.tap(upscaleButton());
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

  group('an Engine that exits right after its handshake', () {
    testWidgets('at the first start: is restarted, and Jobs run on the new '
        'one', (tester) async {
      var first = true;
      await pumpEnglishApp(
        tester,
        make: () {
          final engine = FakeEngine(
            hello: helloResult(),
            exitsAfterHello: first,
          );
          first = false;
          return engine;
        },
      );

      expect(engines.started, hasLength(2));
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
      await startJob(tester);
    });

    testWidgets('after a restart: the App gives up and doesn’t show it as '
        'ready', (tester) async {
      var count = 0;
      await pumpEnglishApp(
        tester,
        make: () =>
            FakeEngine(hello: helloResult(), exitsAfterHello: count++ > 0),
      );
      engines.current.crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(engineFailed(), findsOneWidget);
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsNothing);
    });
  });

  group('an Engine that breaks the protocol', () {
    testWidgets('bytes that aren’t UTF-8: ends it and restarts it', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      final broken = engines.current;

      broken.sendRaw([0xff, 0xfe, 0x0a]);
      await tester.pumpAndSettle();

      expect(broken.killed, isTrue);
      expect(engines.started, hasLength(2));
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
    });

    testWidgets('a line that isn’t JSON during a Job: ends it, says so and '
        'runs Try again on the restarted Engine', (tester) async {
      await pumpEnglishApp(tester);
      await startJob(tester);
      final broken = engines.current;

      broken.sendRaw(utf8.encode('Loading weights...\n'));
      await tester.pumpAndSettle();

      expect(broken.killed, isTrue);
      expect(find.text(engineStopped), findsOneWidget);
      expect(engines.started, hasLength(2));

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(broken.jobRuns, hasLength(1));
      expect(engines.current.runningJob, isNotNull);
    });
  });

  testWidgets('waits for a killed Engine to exit before starting the next', (
    tester,
  ) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        hangsOnCancel: true,
        // Only the first: the second ends with the test.
        exitDelay: engines.started.isEmpty
            ? const Duration(seconds: 3)
            : Duration.zero,
      ),
    );
    await startJob(tester);
    final stuck = engines.current;

    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 5100));

    expect(stuck.killed, isTrue);
    expect(stuck.exited, isFalse);
    expect(engines.started, hasLength(1));

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(stuck.exited, isTrue);
    expect(engines.started, hasLength(2));
    expect(find.text('Upscaling cancelled.'), findsOneWidget);
  });

  testWidgets('waits for an Engine that stopped on its own and was killed '
      'to exit before starting the next', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        // Only the first: it exits 2 s after the App kills it at 5 s.
        exitDelay: engines.started.isEmpty
            ? const Duration(seconds: 7)
            : Duration.zero,
      ),
    );
    final stuck = engines.current;

    stuck.crash();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 5100));
    await tester.pump();

    expect(stuck.killed, isTrue);
    expect(stuck.exited, isFalse);
    expect(engines.started, hasLength(1));

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(stuck.exited, isTrue);
    expect(engines.started, hasLength(2));
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('starts the next Engine 10 s after a crash whose process '
      'won’t exit even when killed', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        exitDelay: engines.started.isEmpty
            ? const Duration(seconds: 20)
            : Duration.zero,
      ),
    );
    final stuck = engines.current;

    stuck.crash();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 9900));
    await tester.pump();

    expect(stuck.killed, isTrue);
    expect(engines.started, hasLength(1));

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    expect(stuck.exited, isFalse);
    expect(engines.started, hasLength(2));

    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('shows the Engine as starting from the moment it stops', (
    tester,
  ) async {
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

    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 5100));
    await tester.pump();

    expect(engines.current.killed, isTrue);
    expect(engines.current.exited, isFalse);
    expect(find.text('Getting ready…'), findsOneWidget);
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsNothing);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(engines.started, hasLength(2));
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });

  testWidgets('gives up on a restarted Engine that stops before any Job, '
      'even when Upscale is pressed while it stops', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        exitDelay: const Duration(seconds: 3),
      ),
    );
    engines.current.crash();
    await tester.pumpAndSettle();
    final restarted = engines.current;
    await dropFiles(tester, [images.png('beach.png', 1200, 800)]);

    restarted.sendRaw(utf8.encode('Loading weights...\n'));
    await tester.pump();
    await tester.tap(upscaleButton(), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(restarted.jobRuns, isEmpty);
    expect(engines.started, hasLength(2));
    expect(engineFailed(), findsOneWidget);
  });

  testWidgets('ends an Engine that finishes starting after the App closed', (
    tester,
  ) async {
    images = ImageFiles(tempFolder());
    engines = FakeEngines(() => FakeEngine(hello: helloResult()));
    final restart = Completer<void>();
    await pumpApp(tester, () async {
      if (engines.started.isNotEmpty) await restart.future;
      return engines.start();
    });
    engines.current.crash();
    await tester.pump();

    await closeApp(tester);
    restart.complete();
    await tester.pumpAndSettle();

    expect(engines.started, hasLength(2));
    expect(engines.current.killed, isTrue);
  });

  testWidgets('kills a stopped Engine that is still exiting when the App '
      'closes', (tester) async {
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        exitDelay: engines.started.isEmpty
            ? const Duration(seconds: 3)
            : Duration.zero,
      ),
    );
    final stopping = engines.current..crash();
    await tester.pump();
    await tester.pump();
    expect(stopping.killed, isFalse);

    await closeApp(tester);

    expect(stopping.killed, isTrue);
    // Lets the fake's delayed exit and the App's exit wait run out.
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets(
    'kills a stopped Engine that outlived its kill again when the App '
    'closes',
    (tester) async {
      await pumpEnglishApp(
        tester,
        make: () => FakeEngine(
          hello: helloResult(),
          exitDelay: engines.started.isEmpty
              ? const Duration(seconds: 20)
              : Duration.zero,
        ),
      );
      final hung = engines.current..crash();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10100));
      await tester.pumpAndSettle();
      expect(hung.killCount, 1);
      expect(hung.exited, isFalse);
      expect(engines.started, hasLength(2));

      await closeApp(tester);

      expect(hung.killCount, 2);
      // Lets the fake's delayed exit run out.
      await tester.pump(const Duration(seconds: 15));
    },
  );

  testWidgets('copies the exit code and stderr of a restarted Engine that '
      'stopped before any Job', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        stderrText: 'Fatal Python error: Segmentation fault\n',
      ),
    );
    engines.current.crash();
    await tester.pumpAndSettle();
    engines.current.crash();
    await tester.pumpAndSettle();
    expect(engineFailed(), findsOneWidget);

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('Engine: failed to start\n'));
    expect(copied, contains(r'  Python: ~\mintmancer\engine'));
    expect(copied, contains('  Exit code: 1\n'));
    expect(copied, contains('    Fatal Python error: Segmentation fault\n'));
  });

  testWidgets('copies why the App ended an Engine that broke the protocol, '
      'with its exit code', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        hello: helloResult(),
        stdoutBeforeHello: 'Loading weights...\n',
      ),
    );
    expect(engineFailed(), findsOneWidget);

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('the Engine sent a line that is not JSON'));
    expect(copied, contains('  Exit code: 1\n'));
  });

  testWidgets('copies the exit code of an Engine that closes stdout before it '
      'exits', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpEnglishApp(
      tester,
      make: () => FakeEngine(
        exitCodeWithoutHello: 3,
        exitAfterStdoutCloses: const Duration(seconds: 1),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(engineFailed(), findsOneWidget);

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('  Exit code: 3\n'));
    expect(copied, isNot(contains('  Error:')));
  });

  testWidgets('copies that stdout broke when the App ended the Engine for it', (
    tester,
  ) async {
    final clipboard = mockClipboard(tester);
    await pumpEnglishApp(tester);
    engines.current.crash();
    await tester.pumpAndSettle();

    engines.current.sendRaw([0xff, 0xfe, 0x0a]);
    await tester.pumpAndSettle();
    expect(engineFailed(), findsOneWidget);

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('stdout broke'));
    expect(copied, contains('  Exit code: 1\n'));
  });

  testWidgets('ignores what a broken stdout still delivers', (tester) async {
    await pumpEnglishApp(tester);
    await startJob(tester);
    final broken = engines.current;
    final jobId = broken.jobRuns.single['job_id'];

    broken
      ..sendRaw([0xff, 0xfe, 0x0a])
      ..sendRaw(
        utf8.encode(
          '${jsonEncode({
            'jsonrpc': '2.0',
            'method': 'job.progress',
            'params': {'job_id': jobId, 'done': 1, 'total': 4},
          })}\n',
        ),
      );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(broken.killed, isTrue);
    expect(find.text(engineStopped), findsOneWidget);
  });

  group('restarting after an Engine that ran fine stops', () {
    testWidgets('restarts a restarted Engine that stops idle after 30 s', (
      tester,
    ) async {
      await pumpEnglishApp(tester);
      engines.current.crash();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 31));

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(3));
      expect(engineFailed(), findsNothing);
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
    });

    testWidgets('gives up on a restarted Engine that exits right after its '
        'handshake, long after the first one started', (tester) async {
      await pumpEnglishApp(
        tester,
        make: () => FakeEngine(
          hello: helloResult(),
          exitsAfterHello: engines.started.isNotEmpty,
        ),
      );
      await tester.pump(const Duration(minutes: 10));

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(engineFailed(), findsOneWidget);
    });

    testWidgets('restarts one that ran 10 min, even after the system clock '
        'was set back an hour', (tester) async {
      final fakeTime = clock;
      var shift = Duration.zero;
      images = ImageFiles(tempFolder());
      engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      // The App reads the shifted clock; its stopwatch, like a real one,
      // doesn't follow clock changes.
      await withClock(
        Clock(() => fakeTime.now().add(shift)),
        () =>
            pumpApp(tester, engines.start, engineStopwatch: fakeTime.stopwatch),
      );
      engines.current.crash();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 10));

      shift = const Duration(hours: -1);
      engines.current.crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(3));
      expect(engineFailed(), findsNothing);
    });

    testWidgets('gives up on one that stops idle within 30 s', (tester) async {
      await pumpEnglishApp(tester);
      engines.current.crash();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 29));

      engines.current.crash();
      await tester.pumpAndSettle();

      expect(engines.started, hasLength(2));
      expect(engineFailed(), findsOneWidget);
    });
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
      '-I',
      '-m',
      'mintmancer_engine',
      '--packages-dir',
      packages.path,
      '--import-path',
      importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
    ]);
    expect(restarted.workingDirectory, first.workingDirectory);
    expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
  });
}
