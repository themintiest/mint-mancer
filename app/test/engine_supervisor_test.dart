import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';
import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/packages.dart';

/// Short real deadlines: the supervisor runs on real time, against the fake
/// Engine process.
const timings = EngineTimings(
  exitGrace: Duration(milliseconds: 100),
  exitWait: Duration(milliseconds: 400),
  stderrQuiet: Duration(milliseconds: 100),
  cancelTimeout: Duration(milliseconds: 300),
  quickStop: Duration(seconds: 1),
  handshakeTimeout: Duration(milliseconds: 500),
  stopGrace: Duration(milliseconds: 300),
);

/// Waits on real time.
Future<void> wait(Duration duration) => Future<void>.delayed(duration);

/// Waits until [condition] holds, failing after a few seconds.
Future<void> until(bool Function() condition, [String? what]) async {
  final waited = Stopwatch()..start();
  while (!condition()) {
    if (waited.elapsed > const Duration(seconds: 5)) {
      fail('timed out waiting${what == null ? '' : ' for $what'}');
    }
    await wait(const Duration(milliseconds: 5));
  }
}

/// A supervisor of fake Engines, each made by [make] with the number of
/// Engines started before it, started at once and disposed after the test.
/// [starter] makes the supervisor's Engine starter from the fakes; by
/// default it starts each new fake directly. [eventCapacity] is how many
/// events its record keeps.
class Supervised {
  Supervised(
    FakeEngine Function(int started) make, {
    EngineStarter Function(FakeEngines engines)? starter,
    int eventCapacity = EngineEventRecord.defaultCapacity,
  }) {
    engines = FakeEngines(() => make(engines.started.length));
    supervisor = EngineSupervisor(
      starter?.call(engines) ?? engines.start,
      timings: timings,
      eventCapacity: eventCapacity,
    );
    supervisor.statuses.listen(statuses.add);
    addTearDown(supervisor.dispose);
    unawaited(supervisor.start());
  }

  /// Every Engine started with a usable GPU and the default Model.
  Supervised.healthy() : this((_) => FakeEngine(hello: helloResult()));

  late final FakeEngines engines;
  late final EngineSupervisor supervisor;

  /// Every status the supervisor reported, oldest first.
  final statuses = <EngineStatus>[];

  final _outputs = tempFolder();
  var _jobs = 0;

  /// Waits until the [count]th Engine is ready.
  Future<void> ready(int count) => until(
    () =>
        engines.started.length == count &&
        supervisor.status is EngineStatusReady,
    'Engine $count to be ready',
  );

  /// Waits until the supervisor has failed.
  Future<EngineStartFailure?> failed() async {
    await until(() => supervisor.status is EngineStatusFailed, 'a failure');
    return (supervisor.status as EngineStatusFailed).reason;
  }

  /// Whether Jobs run on the CPU only, once the Engine is ready.
  bool get cpuOnly => (supervisor.status as EngineStatusReady).cpuOnly;

  /// Runs a Job on [device], and returns its outcome once the current
  /// Engine holds it.
  Future<Future<JobOutcome>> startJob({
    String device = gpuId,
    void Function(int done, int total)? onProgress,
  }) async {
    final engine = engines.current;
    final outcome = supervisor.runJob(
      job(device: device),
      onProgress: onProgress,
    );
    await until(() => engine.runningJob != null, 'the Job to start');
    return outcome;
  }

  /// A new Job on [device].
  JobRequest job({String device = gpuId}) {
    final id = 'job-${++_jobs}';
    return JobRequest(
      jobId: id,
      task: 'image_upscaling',
      inputPath: r'C:\Users\Test\Pictures\beach.png',
      outputPath: '${_outputs.path}${Platform.pathSeparator}$id.png',
      model: 'RealESRGAN_x4plus',
      device: device,
      params: const {'target_scale': 4, 'output_format': 'png'},
    );
  }

  /// Runs a Job on a GPU and crashes the Engine during it, then waits for
  /// the next Engine.
  Future<void> crashDuringGpuJob() async {
    final count = engines.started.length;
    final outcome = await startJob();
    engines.current.crash();
    expect(await outcome, isA<JobOutcomeEngineStopped>());
    await ready(count + 1);
  }
}

Matcher stoppedBy({required bool crashed}) =>
    isA<JobOutcomeEngineStopped>().having((o) => o.crashed, 'crashed', crashed);

void main() {
  group('runJob', () {
    test('is rejected while the Engine starts, and after it failed', () async {
      final starting = Supervised((_) => FakeEngine(hangsOnHello: true));
      await until(() => starting.engines.started.isNotEmpty);
      expect(
        () => starting.supervisor.runJob(starting.job()),
        throwsA(isA<EngineNotReadyException>()),
      );

      final failing = Supervised((_) => FakeEngine());
      await failing.failed();
      expect(
        () => failing.supervisor.runJob(failing.job()),
        throwsA(isA<EngineNotReadyException>()),
      );
    });

    test('is rejected the moment the Engine’s process exits, even while its '
        'stdout stays open, and sends it nothing', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final exited = s.engines.current..exitLeavingPipesOpen();
      await wait(Duration.zero);

      expect(s.supervisor.status, isA<EngineStatusStarting>());
      expect(
        () => s.supervisor.runJob(s.job()),
        throwsA(isA<EngineNotReadyException>()),
      );
      await s.ready(2);
      expect(exited.jobRuns, isEmpty);
    });

    test('reports progress and the Job’s output', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final progress = <(int, int)>[];
      final outcome = await s.startJob(
        onProgress: (done, total) => progress.add((done, total)),
      );

      s.engines.current
        ..progress(1, 4)
        ..succeed();

      final done = await outcome;
      expect(done, isA<JobOutcomeDone>());
      expect(done.exited, isNull);
      expect(progress, [(1, 4)]);
      expect(
        (done as JobOutcomeDone).output.outputPath,
        s.engines.current.jobRuns.single['output_path'],
      );
    });

    test('reports the Engine’s failure code, and keeps the Engine', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final outcome = await s.startJob();

      s.engines.current.fail('out_of_memory');

      expect(
        await outcome,
        isA<JobOutcomeFailed>().having((o) => o.code, 'code', 'out_of_memory'),
      );
      expect(s.engines.current.killed, isFalse);
      expect(s.supervisor.status, isA<EngineStatusReady>());
    });

    test('a Job the Engine answered just before it exited is done', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final outcome = await s.startJob();

      s.engines.current
        ..succeed()
        ..exitLeavingPipesOpen();

      expect(await outcome, isA<JobOutcomeDone>());
      await s.ready(2);
    });

    test(
      'done wins over a cancel it crosses, and the Engine is kept',
      () async {
        final s = Supervised(
          (_) => FakeEngine(hello: helloResult(), hangsOnCancel: true),
        );
        await s.ready(1);
        final outcome = await s.startJob();

        unawaited(
          s.supervisor.cancelJob(
            s.engines.current.jobRuns.single['job_id']! as String,
          ),
        );
        s.engines.current.succeed();

        expect(await outcome, isA<JobOutcomeDone>());
        await wait(timings.cancelTimeout * 2);
        expect(s.engines.current.killed, isFalse);
        expect(s.engines.started, hasLength(1));
      },
    );
  });

  group('the Engine stops during a Job', () {
    test('the Job ends as the Engine stopping; the Engine is restarted, and '
        'again after the next Job', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final outcome = await s.startJob();

      s.engines.current.crash();

      expect(await outcome, stoppedBy(crashed: true));
      await s.ready(2);

      final next = await s.startJob();
      s.engines.current.crash();
      expect(await next, stoppedBy(crashed: true));
      await s.ready(3);
    });

    test('the Job settles only once the process has exited', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          exitDelay: started == 0
              ? const Duration(milliseconds: 300)
              : Duration.zero,
        ),
      );
      await s.ready(1);
      final crashed = s.engines.current;
      var settled = false;
      final outcome = await s.startJob();
      unawaited(outcome.then((_) => settled = true));

      crashed.crash();
      await wait(const Duration(milliseconds: 150));
      expect(settled, isFalse);

      final stopped = await outcome;
      expect(crashed.exited, isTrue);
      await stopped.exited;
    });

    test('when the process outlives its kill, the Job settles all the same, '
        'and its exit is reported once it comes', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          exitDelay: started == 0 ? const Duration(seconds: 2) : Duration.zero,
        ),
      );
      await s.ready(1);
      final stuck = s.engines.current;
      final outcome = await s.startJob();

      stuck.crash();
      final stopped = await outcome;

      expect(stopped, stoppedBy(crashed: true));
      expect(stuck.killed, isTrue);
      expect(stuck.exited, isFalse);
      await stopped.exited;
      expect(stuck.exited, isTrue);
    });

    test('an Engine that exits while its stdout stays open', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final outcome = await s.startJob();

      s.engines.current.exitLeavingPipesOpen();

      expect(await outcome, stoppedBy(crashed: true));
      await s.ready(2);
    });

    test(
      'a Cancel while the crashed Engine exits ends the Job cancelled',
      () async {
        final s = Supervised(
          (started) => FakeEngine(
            hello: helloResult(),
            exitDelay: started == 0
                ? const Duration(milliseconds: 300)
                : Duration.zero,
          ),
        );
        await s.ready(1);
        final outcome = await s.startJob();
        final jobId = s.engines.current.jobRuns.single['job_id']! as String;

        s.engines.current.crash();
        await wait(Duration.zero);
        unawaited(s.supervisor.cancelJob(jobId));

        final cancelled = await outcome;
        expect(cancelled, isA<JobOutcomeCancelled>());
        expect(cancelled.exited, isNotNull);
        await s.ready(2);
      },
    );

    test('a line that isn’t JSON: ends the Engine, and the next Job runs on '
        'the restarted one', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final broken = s.engines.current;
      final outcome = await s.startJob();

      broken.sendRaw(utf8.encode('Loading weights...\n'));

      expect(await outcome, stoppedBy(crashed: true));
      expect(broken.killed, isTrue);
      await s.ready(2);
      await s.startJob();
      expect(broken.jobRuns, hasLength(1));
    });

    test('ignores what a broken stdout still delivers', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final broken = s.engines.current;
      final progress = <int>[];
      final outcome = await s.startJob(
        onProgress: (done, total) => progress.add(done),
      );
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

      expect(await outcome, stoppedBy(crashed: true));
      expect(broken.killed, isTrue);
      expect(progress, isEmpty);
    });
  });

  group('an Engine that sends what the protocol doesn’t allow', () {
    /// Sends [message] to the App as one line, unchecked.
    void sendLine(FakeEngine engine, Object? message) =>
        engine.sendRaw(utf8.encode('${jsonEncode(message)}\n'));

    test(
      'an error with a code that isn’t a number: ends the Engine, the '
      'Job ends as the Engine stopping, and the Engine is restarted',
      () async {
        final s = Supervised.healthy();
        await s.ready(1);
        final broken = s.engines.current;
        final outcome = await s.startJob();

        sendLine(broken, {
          'jsonrpc': '2.0',
          'id': broken.runningJob!['id'],
          'error': {'code': 'x', 'message': 1},
        });

        expect(await outcome, stoppedBy(crashed: true));
        expect(broken.killed, isTrue);
        await s.ready(2);
      },
    );

    test('a line that isn’t a JSON object: ends the Engine and restarts '
        'it', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final broken = s.engines.current;

      sendLine(broken, [1, 2]);

      await s.ready(2);
      expect(broken.killed, isTrue);
    });

    test('a Job’s answer with paths that aren’t strings: the Job is done, '
        'with the paths it was given', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final engine = s.engines.current;
      final outcome = await s.startJob();
      final request = engine.runningJob!;
      final outputPath =
          (request['params']! as Map<String, Object?>)['output_path'];
      engine.runningJob = null;

      sendLine(engine, {
        'jsonrpc': '2.0',
        'id': request['id'],
        'result': {'output_path': 7, 'preview_path': false},
      });

      final done = await outcome;
      expect(done, isA<JobOutcomeDone>());
      expect((done as JobOutcomeDone).output.outputPath, outputPath);
      expect(done.output.previewPath, outputPath);
    });

    test('a handshake with fields of the wrong type: the Engine is ready, '
        'without them', () async {
      final s = Supervised(
        (_) => FakeEngine(
          validateResponses: false,
          hello: {
            ...helloResult(),
            'devices': [
              {...usableGpu, 'memory_bytes': 8.0e9, 'vendor_id': '0x10DE'},
              'not a Device',
              {
                ...cpu,
                'status': 'unusable',
                'reason': {'code': 'x', 'params': 3},
              },
            ],
            'models': [
              {...defaultModel, 'runtimes': 'torch'},
            ],
            'runtimes': 'torch',
          },
        ),
      );

      await s.ready(1);
      final info = (s.supervisor.status as EngineStatusReady).info;
      expect(info.devices, hasLength(2));
      expect(info.devices.first.memoryBytes, isNull);
      expect(info.devices.first.vendorId, isNull);
      expect(info.devices.last.reason?.code, 'x');
      expect(info.models.single.runtimes, isEmpty);
      expect(info.runtimes, isEmpty);
    });
  });

  group('the Engine stops between Jobs', () {
    test('is restarted, and the next Job runs on the new one', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final crashed = s.engines.current..crash();

      await s.ready(2);
      await s.startJob();
      expect(crashed.jobRuns, isEmpty);
    });

    test('shows as starting the moment its process exits', () async {
      final s = Supervised.healthy();
      await s.ready(1);

      s.engines.current.exitLeavingPipesOpen();
      await wait(Duration.zero);

      expect(s.supervisor.status, isA<EngineStatusStarting>());
      await s.ready(2);
    });

    test('one that exits with its pipes held open is replaced soon after, '
        'and its pipes are no longer read', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final exited = s.engines.current;
      expect(exited.pipesRead, isTrue);

      exited.exitLeavingPipesOpen();
      await wait(timings.exitGrace + timings.stderrQuiet * 2);

      expect(s.engines.started, hasLength(2));
      expect(exited.pipesRead, isFalse);
      await s.ready(2);
    });

    test('bytes that aren’t UTF-8: ends it and restarts it', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final broken = s.engines.current;

      broken.sendRaw([0xff, 0xfe, 0x0a]);

      await s.ready(2);
      expect(broken.killed, isTrue);
    });
  });

  group('restarting and giving up', () {
    test('an Engine that exits right after its first handshake is '
        'restarted, and Jobs run on the new one', () async {
      final s = Supervised(
        (started) =>
            FakeEngine(hello: helloResult(), exitsAfterHello: started == 0),
      );
      await s.ready(2);
      await s.startJob();
    });

    test('gives up on a restarted Engine that stops before any Job, with its '
        'exit code and stderr', () async {
      final s = Supervised(
        (_) => FakeEngine(
          hello: helloResult(),
          stderrText: 'Fatal Python error: Segmentation fault\n',
        ),
      );
      await s.ready(1);
      s.engines.current.crash();
      await s.ready(2);

      s.engines.current.crash();

      final failure = await s.failed();
      expect(s.engines.started, hasLength(2));
      expect(failure?.exitCode, 1);
      expect(failure?.stderr, contains('Fatal Python error'));
      expect(failure?.launch, fakeEngineLaunch);
    });

    test('gives up on a restarted Engine that exits right after its '
        'handshake, never showing it ready', () async {
      final s = Supervised(
        (started) =>
            FakeEngine(hello: helloResult(), exitsAfterHello: started > 0),
      );
      await s.ready(1);
      s.statuses.clear();

      s.engines.current.crash();

      await s.failed();
      expect(s.engines.started, hasLength(2));
      expect(s.statuses.whereType<EngineStatusReady>(), isEmpty);
    });

    test('gives up on such an Engine even long after the first one '
        'started', () async {
      final s = Supervised(
        (started) =>
            FakeEngine(hello: helloResult(), exitsAfterHello: started > 0),
      );
      await s.ready(1);
      await wait(timings.quickStop * 1.2);

      s.engines.current.crash();

      await s.failed();
      expect(s.engines.started, hasLength(2));
    });

    test('gives up on a restarted Engine that stops idle within the quick '
        'stop deadline', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      s.engines.current.crash();
      await s.ready(2);
      await wait(timings.quickStop * 0.5);

      s.engines.current.crash();

      await s.failed();
      expect(s.engines.started, hasLength(2));
    });

    test('restarts a restarted Engine that stops idle after the quick stop '
        'deadline, even after the system clock was set back', () async {
      var shift = Duration.zero;
      await withClock(Clock(() => DateTime.now().add(shift)), () async {
        final s = Supervised.healthy();
        await s.ready(1);
        s.engines.current.crash();
        await s.ready(2);
        await wait(timings.quickStop * 1.2);

        shift = const Duration(hours: -1);
        s.engines.current.crash();

        await s.ready(3);
      });
    });

    test('gives up on a restarted Engine that stops before any Job, even when '
        'a Job is given to it while it stops', () async {
      final s = Supervised(
        (_) => FakeEngine(
          hello: helloResult(),
          exitDelay: const Duration(milliseconds: 300),
        ),
      );
      await s.ready(1);
      s.engines.current.crash();
      await s.ready(2);
      final restarted = s.engines.current;

      restarted.sendRaw(utf8.encode('Loading weights...\n'));
      await wait(Duration.zero);
      expect(
        () => s.supervisor.runJob(s.job()),
        throwsA(isA<EngineNotReadyException>()),
      );

      await s.failed();
      expect(restarted.jobRuns, isEmpty);
      expect(s.engines.started, hasLength(2));
    });

    test('restarts the Engine with the packages folder and import path it '
        'started it with', () async {
      final packages = tempFolder();
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult()),
        starter: (engines) => engineProcessStarter(
          environment: {
            enginePythonVariable:
                r'C:\Users\Test\mintmancer\engine\.venv\Scripts\python.exe',
            packagesFolderVariable: packages.path,
          },
          readRuntimePackages: readRuntimePackages,
          spawn: engines.spawn,
        ),
      );
      await s.ready(1);
      final first = s.engines.current;

      first.crash();
      await s.ready(2);

      final restarted = s.engines.current;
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
    });
  });

  group('why an Engine failed', () {
    test('the stderr of a restarted Engine that exited with its pipes held '
        'open', () async {
      final s = Supervised(
        (_) => FakeEngine(
          hello: helloResult(),
          stderrText: 'Fatal Python error: Segmentation fault\n',
        ),
      );
      await s.ready(1);
      s.engines.current.crash();
      await s.ready(2);

      s.engines.current.exitLeavingPipesOpen();

      final failure = await s.failed();
      expect(failure?.exitCode, 1);
      expect(failure?.stderr, contains('Fatal Python error'));
    });

    test('stderr that keeps arriving for a while after the Engine '
        'exits', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      s.engines.current.crash();
      await s.ready(2);
      final restarted = s.engines.current..exitLeavingPipesOpen();

      // The traceback arrives in chunks, each within the quiet time of the
      // last, past the grace the App gives stdout after the exit.
      await wait(timings.exitGrace + const Duration(milliseconds: 20));
      for (final line in [
        'Fatal Python error: Segmentation fault\n',
        'Current thread 0x1 (most recent call first):\n',
        '  File "upscale.py", line 1 in run\n',
      ]) {
        restarted.writeStderr(line);
        await wait(timings.stderrQuiet * 0.4);
      }

      final failure = await s.failed();
      expect(failure?.stderr, contains('Fatal Python error'));
      expect(failure?.stderr, contains('in run\n'));
      expect(restarted.pipesRead, isFalse);
    });

    test('an Engine that broke the protocol: why the App ended it, and its '
        'exit code', () async {
      final s = Supervised(
        (_) => FakeEngine(
          hello: helloResult(),
          stdoutBeforeHello: 'Loading weights...\n',
        ),
      );

      final failure = await s.failed();
      expect(
        failure?.error,
        contains('the Engine sent a line that is not JSON'),
      );
      expect(failure?.exitCode, 1);
    });

    test('an Engine that closes stdout before it exits: its exit code, and no '
        'error', () async {
      final s = Supervised(
        (_) => FakeEngine(
          exitCodeWithoutHello: 3,
          exitAfterStdoutCloses: const Duration(milliseconds: 100),
        ),
      );

      final failure = await s.failed();
      expect(failure?.exitCode, 3);
      expect(failure?.error, isNull);
    });

    test('an Engine whose stdout broke: that it broke, and its exit '
        'code', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      s.engines.current.crash();
      await s.ready(2);

      s.engines.current.sendRaw([0xff, 0xfe, 0x0a]);

      final failure = await s.failed();
      expect(failure?.error, contains('stdout broke'));
      expect(failure?.exitCode, 1);
    });
  });

  group('a cancelled Job that doesn’t stop', () {
    for (final MapEntry(key: name, value: make) in {
      'the cancel is never answered': (int _) =>
          FakeEngine(hello: helloResult(), hangsOnCancel: true),
      'the cancel is answered': (int _) =>
          FakeEngine(hello: helloResult(), cancelStopsJob: false),
    }.entries) {
      test('$name: the App ends the Engine after the cancel timeout, the Job '
          'ends cancelled, and the Engine is restarted', () async {
        final s = Supervised(make);
        await s.ready(1);
        final stuck = s.engines.current;
        final outcome = await s.startJob();

        unawaited(
          s.supervisor.cancelJob(stuck.jobRuns.single['job_id']! as String),
        );
        await wait(timings.cancelTimeout * 0.5);
        expect(stuck.killed, isFalse);

        expect(await outcome, isA<JobOutcomeCancelled>());
        expect(stuck.killed, isTrue);
        await s.ready(2);
        await s.startJob();
      });
    }

    test('keeps the Engine when the Job stops within the cancel '
        'timeout', () async {
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult(), cancelStopsJob: false),
      );
      await s.ready(1);
      final engine = s.engines.current;
      final outcome = await s.startJob();

      unawaited(
        s.supervisor.cancelJob(engine.jobRuns.single['job_id']! as String),
      );
      await wait(timings.cancelTimeout * 0.5);
      engine.fail('cancelled');

      final cancelled = await outcome;
      expect(cancelled, isA<JobOutcomeCancelled>());
      expect(cancelled.exited, isNull);
      await wait(timings.cancelTimeout * 2);
      expect(engine.killed, isFalse);
      expect(s.engines.started, hasLength(1));
    });

    test('shows the Engine as starting from the moment the App ends it, and '
        'starts the next once it has exited', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          hangsOnCancel: true,
          exitDelay: started == 0
              ? const Duration(milliseconds: 300)
              : Duration.zero,
        ),
      );
      await s.ready(1);
      final stuck = s.engines.current;
      final outcome = await s.startJob();

      unawaited(
        s.supervisor.cancelJob(stuck.jobRuns.single['job_id']! as String),
      );
      await until(() => stuck.killed);

      expect(s.supervisor.status, isA<EngineStatusStarting>());
      expect(stuck.exited, isFalse);
      expect(s.engines.started, hasLength(1));

      expect(await outcome, isA<JobOutcomeCancelled>());
      expect(stuck.exited, isTrue);
      await s.ready(2);
    });
  });

  group('waiting for a stopped Engine to exit', () {
    test('kills one that stopped on its own and hasn’t exited, and starts the '
        'next once it has', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          exitDelay: started == 0
              ? timings.exitWait + const Duration(milliseconds: 200)
              : Duration.zero,
        ),
      );
      await s.ready(1);
      final stuck = s.engines.current..crash();

      await until(() => stuck.killed);
      expect(stuck.exited, isFalse);
      expect(s.engines.started, hasLength(1));

      await s.ready(2);
      expect(stuck.exited, isTrue);
    });

    test('starts the next when even the kill hasn’t taken effect after the '
        'wait', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          exitDelay: started == 0 ? const Duration(seconds: 3) : Duration.zero,
        ),
      );
      await s.ready(1);
      final stuck = s.engines.current..crash();

      await wait(timings.exitWait * 1.5);
      expect(stuck.killed, isTrue);
      expect(s.engines.started, hasLength(1));

      await s.ready(2);
      expect(stuck.exited, isFalse);
    });
  });

  group('dispose', () {
    test('kills an Engine that is starting at once', () async {
      final s = Supervised((_) => FakeEngine(hangsOnHello: true));
      await until(() => s.engines.started.isNotEmpty);
      await wait(const Duration(milliseconds: 20));

      await s.supervisor.dispose();

      expect(s.engines.current.killed, isTrue);
    });

    test('ends an Engine that finishes starting after it', () async {
      final restart = Completer<void>();
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult()),
        starter: (engines) => ({required readAgain}) async {
          if (engines.started.isNotEmpty) await restart.future;
          return engines.start(readAgain: readAgain);
        },
      );
      await s.ready(1);
      s.engines.current.crash();
      await wait(const Duration(milliseconds: 20));

      await s.supervisor.dispose();
      restart.complete();

      await until(() => s.engines.started.length == 2);
      await until(() => s.engines.current.killed);
      expect(s.supervisor.status, isNot(isA<EngineStatusReady>()));
    });

    test('kills a stopped Engine that is still exiting', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          exitDelay: started == 0
              ? const Duration(milliseconds: 300)
              : Duration.zero,
        ),
      );
      await s.ready(1);
      final stopping = s.engines.current..crash();
      await wait(const Duration(milliseconds: 20));
      expect(stopping.killed, isFalse);

      await s.supervisor.dispose();

      expect(stopping.killed, isTrue);
    });

    test('kills again a stopped Engine that outlived its kill', () async {
      final s = Supervised(
        (started) => FakeEngine(
          hello: helloResult(),
          exitDelay: started == 0 ? const Duration(seconds: 3) : Duration.zero,
        ),
      );
      await s.ready(1);
      final hung = s.engines.current..crash();
      await s.ready(2);
      expect(hung.killCount, 1);
      expect(hung.exited, isFalse);

      await s.supervisor.dispose();

      expect(hung.killCount, 2);
    });
  });

  group('crashes during GPU Jobs', () {
    test('twice in a row: Jobs run on the CPU for the session', () async {
      final s = Supervised.healthy();
      await s.ready(1);

      await s.crashDuringGpuJob();
      expect(s.cpuOnly, isFalse);
      await s.crashDuringGpuJob();
      expect(s.cpuOnly, isTrue);

      final onCpu = await s.startJob(device: 'cpu');
      s.engines.current.crash();
      await onCpu;
      await s.ready(4);
      expect(s.cpuOnly, isTrue);
    });

    test('a GPU Job that made progress in between, even one that failed, '
        'resets the count', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      await s.crashDuringGpuJob();

      final outcome = await s.startJob();
      s.engines.current
        ..progress(1, 4)
        ..fail('out_of_memory');
      await outcome;
      await s.crashDuringGpuJob();

      expect(s.cpuOnly, isFalse);
    });

    test('a GPU Job that failed before any progress doesn’t reset the '
        'count', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      await s.crashDuringGpuJob();

      final outcome = await s.startJob();
      s.engines.current.fail('out_of_memory');
      await outcome;
      await s.crashDuringGpuJob();

      expect(s.cpuOnly, isTrue);
    });

    test('a GPU Job the Engine answered done just after its process exited '
        'doesn’t count as a crash', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      await s.crashDuringGpuJob();

      final outcome = await s.startJob();
      s.engines.current
        ..progress(1, 4)
        ..exitLeavingPipesOpen();
      await wait(Duration.zero);
      s.engines.current.succeed();

      expect(await outcome, isA<JobOutcomeDone>());
      await s.ready(3);
      expect(s.cpuOnly, isFalse);
    });

    for (final code in ['out_of_memory', 'internal']) {
      test('a GPU Job that failed with $code just after its process exited '
          'counts as a crash during the Job', () async {
        final s = Supervised.healthy();
        await s.ready(1);
        await s.crashDuringGpuJob();

        final outcome = await s.startJob();
        s.engines.current
          ..progress(1, 4)
          ..exitLeavingPipesOpen();
        await wait(Duration.zero);
        s.engines.current.fail(code);

        await outcome;
        await s.ready(3);
        expect(s.cpuOnly, isTrue);
      });
    }

    test('a crash while a GPU Job’s cancel is pending counts', () async {
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult(), hangsOnCancel: true),
      );
      await s.ready(1);
      await s.crashDuringGpuJob();

      final outcome = await s.startJob();
      unawaited(
        s.supervisor.cancelJob(
          s.engines.current.jobRuns.single['job_id']! as String,
        ),
      );
      s.engines.current.crash();

      expect(await outcome, isA<JobOutcomeCancelled>());
      await s.ready(3);
      expect(s.cpuOnly, isTrue);
    });

    test('an Engine the App ended because a cancelled GPU Job didn’t stop '
        'doesn’t count', () async {
      final s = Supervised(
        (started) =>
            FakeEngine(hello: helloResult(), hangsOnCancel: started == 0),
      );
      await s.ready(1);

      final outcome = await s.startJob();
      unawaited(
        s.supervisor.cancelJob(
          s.engines.current.jobRuns.single['job_id']! as String,
        ),
      );
      expect(await outcome, isA<JobOutcomeCancelled>());
      await s.ready(2);
      await s.crashDuringGpuJob();

      expect(s.cpuOnly, isFalse);
    });

    test('crashes during CPU Jobs don’t count', () async {
      final s = Supervised.healthy();
      await s.ready(1);

      for (var count = 2; count <= 3; count++) {
        final outcome = await s.startJob(device: 'cpu');
        s.engines.current.crash();
        await outcome;
        await s.ready(count);
      }

      expect(s.cpuOnly, isFalse);
    });
  });

  group('the record of Engine events', () {
    /// Matches an event of [kind] during the Job [jobId] on [device], taken
    /// in UTC between [after] and now.
    Matcher event(
      EngineEventKind kind, {
      required String jobId,
      required Map<String, Object?> device,
      required DateTime after,
    }) => isA<EngineEvent>()
        .having((e) => e.kind, 'kind', kind)
        .having((e) => e.jobId, 'jobId', jobId)
        .having((e) => e.deviceId, 'deviceId', device['id'])
        .having((e) => e.deviceName, 'deviceName', device['name'])
        .having((e) => e.at.isUtc, 'at.isUtc', isTrue)
        .having(
          (e) => !e.at.isBefore(after) && !e.at.isAfter(clock.now()),
          'at is during the test',
          isTrue,
        );

    /// Runs a Job on [device] on an Engine that never stops a cancelled Job,
    /// cancels it, and waits for the next Engine.
    Future<void> cancelStuckJob(Supervised s, {String device = gpuId}) async {
      final count = s.engines.started.length;
      final outcome = await s.startJob(device: device);
      unawaited(
        s.supervisor.cancelJob(
          s.engines.current.jobRuns.single['job_id']! as String,
        ),
      );
      expect(await outcome, isA<JobOutcomeCancelled>());
      await s.ready(count + 1);
    }

    test('records the switch to the CPU, with when, the Job and its Device, '
        'once', () async {
      final start = clock.now();
      final s = Supervised.healthy();
      await s.ready(1);

      await s.crashDuringGpuJob();
      expect(s.supervisor.events.events, isEmpty);
      await s.crashDuringGpuJob();
      final onCpu = await s.startJob(device: 'cpu');
      s.engines.current.crash();
      await onCpu;
      await s.ready(4);

      expect(s.supervisor.events.events, [
        event(
          EngineEventKind.switchedToCpu,
          jobId: 'job-2',
          device: usableGpu,
          after: start,
        ),
      ]);
      expect(s.supervisor.events.dropped, 0);
    });

    test('records each Engine ended because a cancelled Job didn’t stop, on '
        'a GPU or the CPU', () async {
      final start = clock.now();
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult(), hangsOnCancel: true),
      );
      await s.ready(1);

      await cancelStuckJob(s);
      await cancelStuckJob(s, device: 'cpu');

      expect(s.supervisor.events.events, [
        event(
          EngineEventKind.endedForCancel,
          jobId: 'job-1',
          device: usableGpu,
          after: start,
        ),
        event(
          EngineEventKind.endedForCancel,
          jobId: 'job-2',
          device: cpu,
          after: start,
        ),
      ]);
    });

    test('a crash after Cancel, whose process is slow to exit, is a crash: '
        'it counts toward the switch to the CPU, and isn’t recorded as ended '
        'for the cancel', () async {
      final start = clock.now();
      final s = Supervised(
        (started) => started == 1
            ? FakeEngine(
                hello: helloResult(),
                hangsOnCancel: true,
                exitDelay: timings.cancelTimeout * 2,
              )
            : FakeEngine(hello: helloResult()),
      );
      await s.ready(1);
      await s.crashDuringGpuJob();

      final outcome = await s.startJob();
      unawaited(
        s.supervisor.cancelJob(
          s.engines.current.jobRuns.single['job_id']! as String,
        ),
      );
      s.engines.current.crash();
      await outcome;
      await s.ready(3);

      expect(s.cpuOnly, isTrue);
      expect(s.supervisor.events.events, [
        event(
          EngineEventKind.switchedToCpu,
          jobId: 'job-2',
          device: usableGpu,
          after: start,
        ),
      ]);
    });

    test('records nothing for a crash that doesn’t switch to the CPU, or a '
        'planned change', () async {
      final s = Supervised.healthy();
      await s.ready(1);

      await s.crashDuringGpuJob();
      final onCpu = await s.startJob(device: 'cpu');
      s.engines.current.crash();
      await onCpu;
      await s.ready(3);
      final running = await s.startJob();
      final change = s.supervisor.withEngineStopped(
        () async {},
        cancelRunning: true,
      );
      expect(await running, isA<JobOutcomeCancelled>());
      expect(await change, isA<ChangeApplied>());
      await s.ready(4);

      expect(s.supervisor.events.events, isEmpty);
      expect(s.supervisor.events.dropped, 0);
    });

    test('keeps only the last events, and counts those it dropped', () async {
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult(), hangsOnCancel: true),
        eventCapacity: 2,
      );
      await s.ready(1);

      for (var i = 0; i < 3; i++) {
        await cancelStuckJob(s);
      }

      expect(s.supervisor.events.events.map((e) => e.jobId), [
        'job-2',
        'job-3',
      ]);
      expect(s.supervisor.events.dropped, 1);
    });
  });

  group('withEngineStopped', () {
    test('stops the Engine through its stdin, runs the change with no Engine '
        'running, and starts a new one with the command line read '
        'again', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final first = s.engines.current;
      s.statuses.clear();
      bool? stoppedDuringChange;

      final result = await s.supervisor.withEngineStopped(() async {
        stoppedDuringChange =
            first.exited && s.supervisor.status is EngineStatusStopping;
      });

      expect(result, isA<ChangeApplied>());
      expect(stoppedDuringChange, isTrue);
      expect(first.stdinClosed, isTrue);
      expect(first.killed, isFalse);
      expect(s.supervisor.status, isA<EngineStatusReady>());
      expect(s.engines.started, hasLength(2));
      expect(s.engines.readAgain, [true, true]);
      // Starting again, then, once the new Engine's process has started and
      // while its handshake runs, starting with what it was started with.
      expect(s.statuses.map((status) => status.runtimeType), [
        EngineStatusStopping,
        EngineStatusStarting,
        EngineStatusStarting,
        EngineStatusReady,
      ]);
      expect((s.statuses[1] as EngineStatusStarting).launch, isNull);
      expect(
        (s.statuses[2] as EngineStatusStarting).launch,
        s.engines.current.launch,
      );
    });

    test('lets the running Job finish first, and sends no Job '
        'meanwhile', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final engine = s.engines.current;
      final outcome = await s.startJob();
      var changed = false;

      final result = s.supervisor.withEngineStopped(() async => changed = true);
      await wait(Duration.zero);

      expect(s.supervisor.status, isA<EngineStatusStopping>());
      expect(
        () => s.supervisor.runJob(s.job()),
        throwsA(isA<EngineNotReadyException>()),
      );
      await wait(timings.stopGrace);
      expect(changed, isFalse);
      expect(engine.stdinClosed, isFalse);

      engine.succeed();

      expect(await outcome, isA<JobOutcomeDone>());
      expect(await result, isA<ChangeApplied>());
      expect(changed, isTrue);
      expect(engine.jobRuns, hasLength(1));
      await s.ready(2);
    });

    test('with cancelRunning, cancels the running Job', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final outcome = await s.startJob();

      final result = await s.supervisor.withEngineStopped(
        () async {},
        cancelRunning: true,
      );

      expect(await outcome, isA<JobOutcomeCancelled>());
      expect(result, isA<ChangeApplied>());
      await s.ready(2);
    });

    test('runs one call’s change after another’s', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final gate = Completer<void>();
      final steps = <String>[];

      final first = s.supervisor.withEngineStopped(() async {
        steps.add('first starts');
        await gate.future;
        steps.add('first ends');
      });
      final second = s.supervisor.withEngineStopped(
        () async => steps.add('second'),
      );
      await until(() => steps.isNotEmpty);
      await wait(const Duration(milliseconds: 50));
      expect(steps, ['first starts']);

      gate.complete();

      expect(await first, isA<ChangeApplied>());
      expect(await second, isA<ChangeApplied>());
      expect(steps, ['first starts', 'first ends', 'second']);
      expect(s.engines.started, hasLength(3));
      expect(s.supervisor.status, isA<EngineStatusReady>());
    });

    test('starts the Engine again when the change throws, and returns the '
        'error', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      final error = Exception('the disk is full');

      final result = await s.supervisor.withEngineStopped(
        () async => throw error,
      );

      expect(
        result,
        isA<ChangeFailed>().having((r) => r.error, 'error', error),
      );
      expect(s.supervisor.status, isA<EngineStatusReady>());
      expect(s.engines.started, hasLength(2));
      expect(s.engines.readAgain.last, isTrue);
    });

    test('an Engine that doesn’t come back is a failure of its own, and '
        'Retry starts a fresh one', () async {
      final s = Supervised(
        (started) =>
            started == 1 ? FakeEngine() : FakeEngine(hello: helloResult()),
      );
      await s.ready(1);

      final result = await s.supervisor.withEngineStopped(() async {});

      expect(result, isA<ChangeApplied>());
      final failed = s.supervisor.status as EngineStatusFailed;
      expect(failed.plannedRestart, isTrue);
      expect(failed.reason?.exitCode, 1);

      await s.supervisor.retry();
      await s.ready(3);
    });

    test('kills an Engine that doesn’t exit within the grace, without '
        'counting it as a crash', () async {
      final s = Supervised(
        (started) =>
            FakeEngine(hello: helloResult(), ignoresStdinClose: started == 0),
      );
      await s.ready(1);
      final stuck = s.engines.current;

      await s.supervisor.withEngineStopped(() async {});

      expect(stuck.stdinClosed, isTrue);
      expect(stuck.killed, isTrue);
      await s.ready(2);
      await s.crashDuringGpuJob();
      expect(s.cpuOnly, isFalse);
    });

    test('an Engine started for a change that stops idle right away is '
        'restarted, not given up on', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      await s.supervisor.withEngineStopped(() async {});

      s.engines.current.crash();

      await s.ready(3);
    });

    test('an Engine started for a change counts as a first start even when '
        'the cancelled Job ended the Engine before it', () async {
      final s = Supervised(
        (started) =>
            FakeEngine(hello: helloResult(), hangsOnCancel: started == 0),
      );
      await s.ready(1);
      final outcome = await s.startJob();

      await s.supervisor.withEngineStopped(() async {}, cancelRunning: true);
      expect(await outcome, isA<JobOutcomeCancelled>());
      expect(s.engines.started.first.killed, isTrue);

      s.engines.current.crash();

      await s.ready(3);
    });

    test('waits for an Engine that is starting', () async {
      final started = Completer<void>();
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult()),
        starter: (engines) => ({required readAgain}) async {
          if (engines.started.isEmpty) await started.future;
          return engines.start(readAgain: readAgain);
        },
      );
      var changed = false;

      final result = s.supervisor.withEngineStopped(() async => changed = true);
      await wait(const Duration(milliseconds: 50));
      expect(changed, isFalse);

      started.complete();

      expect(await result, isA<ChangeApplied>());
      expect(changed, isTrue);
      expect(s.engines.started, hasLength(2));
      expect(s.engines.started.first.stdinClosed, isTrue);
    });

    test('after a failure: runs the change, and starts a fresh '
        'Engine', () async {
      final s = Supervised(
        (started) =>
            started == 0 ? FakeEngine() : FakeEngine(hello: helloResult()),
      );
      await s.failed();

      final result = await s.supervisor.withEngineStopped(() async {});

      expect(result, isA<ChangeApplied>());
      await s.ready(2);
    });
  });

  group('the command line', () {
    test('restarts after a crash reuse it; a planned change and Retry read '
        'it again, and a read that fails falls back to nothing', () async {
      final packages = tempFolder();
      final environment = {
        enginePythonVariable:
            r'C:\Users\Test\mintmancer\engine\.venv\Scripts\python.exe',
        packagesFolderVariable: packages.path,
      };
      final s = Supervised(
        (_) => FakeEngine(hello: helloResult()),
        starter: (engines) => engineProcessStarter(
          environment: environment,
          readRuntimePackages: readRuntimePackages,
          spawn: engines.spawn,
        ),
      );
      await s.ready(1);
      List<String> importPaths() => [
        for (final (i, argument) in s.engines.current.arguments!.indexed)
          if (i > 0 && s.engines.current.arguments![i - 1] == '--import-path')
            argument,
      ];
      expect(importPaths(), isEmpty);
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));

      s.engines.current.crash();
      await s.ready(2);
      expect(importPaths(), isEmpty);

      await s.supervisor.withEngineStopped(() async {});
      expect(s.engines.started, hasLength(3));
      expect(importPaths(), [
        importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
      ]);

      // No packages folder any more: the read fails, and no Engine starts.
      environment.remove(packagesFolderVariable);
      await s.supervisor.withEngineStopped(() async {});
      final failed = s.supervisor.status as EngineStatusFailed;
      expect(failed.plannedRestart, isTrue);
      expect(failed.reason?.error, contains('LOCALAPPDATA'));
      expect(s.engines.started, hasLength(3));

      environment[packagesFolderVariable] = packages.path;
      installPackage(packages, runtimeManifest('onnxruntime', '1.20.0'));
      await s.supervisor.retry();
      await s.ready(4);
      expect(importPaths(), hasLength(2));
    });
  });

  group('retry', () {
    test('does nothing unless the Engine failed', () async {
      final s = Supervised.healthy();
      await s.ready(1);

      await s.supervisor.retry();

      expect(s.engines.started, hasLength(1));
      expect(s.engines.current.killed, isFalse);
    });

    test('keeps the switch to the CPU, and its Engine counts as a first '
        'start', () async {
      final s = Supervised.healthy();
      await s.ready(1);
      await s.crashDuringGpuJob();
      await s.crashDuringGpuJob();
      expect(s.cpuOnly, isTrue);
      s.engines.current.crash();
      await s.failed();

      await s.supervisor.retry();

      await s.ready(4);
      expect(s.cpuOnly, isTrue);
      expect(s.engines.readAgain.last, isTrue);
      s.engines.current.crash();
      await s.ready(5);
    });
  });

  group('the handshake', () {
    test('an Engine that doesn’t answer it in time is ended, and fails to '
        'start', () async {
      final s = Supervised((_) => FakeEngine(hangsOnHello: true));
      await until(() => s.engines.started.isNotEmpty);
      final silent = s.engines.current;
      await wait(timings.handshakeTimeout * 0.5);
      expect(silent.killed, isFalse);

      final failure = await s.failed();

      expect(silent.killed, isTrue);
      expect(failure?.error, contains('engine.hello'));
      expect(s.engines.started, hasLength(1));
    });
  });
}
