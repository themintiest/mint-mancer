import 'dart:async';
import 'dart:developer' as developer;

import 'package:clock/clock.dart';
import 'package:mintmancer/src/engine_client/engine_connection.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_hello.dart';
import 'package:mintmancer/src/services/engine_restart_policy.dart';
import 'package:mintmancer/src/services/engine_change.dart';
import 'package:mintmancer/src/services/engine_event_record.dart';
import 'package:mintmancer/src/services/engine_status.dart';
import 'package:mintmancer/src/services/job_outcome.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

export 'package:mintmancer/src/engine_client/engine_process.dart'
    show EngineLaunch, EngineStartFailure;
export 'package:mintmancer/src/services/engine_change.dart';
export 'package:mintmancer/src/services/engine_event_record.dart';
export 'package:mintmancer/src/services/engine_status.dart';
export 'package:mintmancer/src/services/job_outcome.dart';

/// The protocol version this App speaks. Must equal `x-protocol-version` in
/// protocol/protocol.schema.json.
const protocolVersion = 2;

/// Every deadline of the Engine's lifecycle.
class EngineTimings {
  const EngineTimings({
    required this.exitGrace,
    required this.exitWait,
    required this.stderrQuiet,
    required this.cancelTimeout,
    required this.quickStop,
    required this.handshakeTimeout,
    required this.stopGrace,
  });

  /// The deadlines the App runs with.
  static const production = EngineTimings(
    exitGrace: Duration(seconds: 1),
    exitWait: Duration(seconds: 5),
    stderrQuiet: Duration(milliseconds: 200),
    cancelTimeout: Duration(seconds: 5),
    quickStop: Duration(seconds: 30),
    handshakeTimeout: Duration(seconds: 120),
    stopGrace: Duration(seconds: 5),
  );

  /// How long after the Engine's process exits its stdout may still deliver
  /// the answers to requests already sent.
  final Duration exitGrace;

  /// How long the App waits for a stopping Engine's process to exit, and,
  /// when it had to kill it, for the kill to take effect.
  final Duration exitWait;

  /// How long the Engine's stderr may stay silent after its process exited
  /// before the App stops reading it.
  final Duration stderrQuiet;

  /// How long a cancelled Job has to stop before the App ends the Engine.
  final Duration cancelTimeout;

  /// How soon after its handshake a restarted Engine that stops before any
  /// Job counts as failing to start, rather than as stopping after it ran
  /// fine.
  final Duration quickStop;

  /// How long a starting Engine has to answer `engine.hello` before the App
  /// ends it and it counts as failing to start.
  final Duration handshakeTimeout;

  /// How long an Engine stopped for a planned change has to exit on its own
  /// once its stdin is closed, before the App kills it.
  final Duration stopGrace;
}

/// The Engine's whole lifecycle: starting it and its handshake, running and
/// cancelling Jobs, and, when it stops, restarting it, giving up, or
/// restarting it with Jobs on the CPU only, as [EngineRestartPolicy] decides.
/// It waits for a stopped Engine's process to exit before starting the next,
/// and kills any that is still exiting when it is disposed. It also stops
/// the Engine for a planned change ([withEngineStopped]) and starts it again
/// after a failure ([retry]).
///
/// The first start, a planned restart and [retry] read the command line
/// (the Python, the packages folder and its Runtime packages) afresh; a
/// restart after the Engine stopped reuses the last one.
///
/// It records the switch to the CPU, and each Engine it ended because a
/// cancelled Job didn't stop, in [events].
class EngineSupervisor {
  /// [stopwatch] times how long each Engine has run since its handshake;
  /// tests pass one that follows their own clock. [eventCapacity] is how
  /// many events [events] keeps.
  EngineSupervisor(
    this._start, {
    this.timings = EngineTimings.production,
    Stopwatch Function() stopwatch = Stopwatch.new,
    int eventCapacity = EngineEventRecord.defaultCapacity,
  }) : _policy = EngineRestartPolicy(
         quickStop: timings.quickStop,
         stopwatch: stopwatch,
       ),
       events = EngineEventRecord(capacity: eventCapacity);

  final EngineStarter _start;
  final EngineRestartPolicy _policy;

  /// The deadlines this supervisor and its connections keep.
  final EngineTimings timings;

  /// This session's switch to the CPU and the Engines ended because a
  /// cancelled Job didn't stop, for diagnostics.
  final EngineEventRecord events;

  final _statuses = StreamController<EngineStatus>.broadcast(sync: true);
  EngineStatus _status = const EngineStatusStarting();

  /// The Engine's status now.
  EngineStatus get status => _status;

  /// Each change of [status], the moment it happens.
  Stream<EngineStatus> get statuses => _statuses.stream;

  void _emit(EngineStatus status) {
    if (_disposed) return;
    _status = status;
    _statuses.add(status);
  }

  /// Whether [dispose] has been called. Set before it waits on anything, so
  /// that a start that finishes meanwhile sees it.
  var _disposed = false;

  /// The connection to the Engine that is running or starting, or null.
  EngineConnection? _connection;

  /// The connection the App ended because a cancelled Job didn't stop.
  EngineConnection? _endedForCancel;

  /// The connections that have closed, so that no more requests can be sent
  /// to them.
  final _closed = Expando<bool>();

  /// Why the App closed a connection that hadn't closed already.
  final _closeReasons = Expando<String>();

  /// Engines that stopped on their own and whose process may still be
  /// exiting: [dispose] kills them too, so that none outlives the App.
  final _stopping = <EngineConnection>{};

  /// Counts the Engine's stops, so that a start whose Engine stopped before
  /// the handshake's answer was handled doesn't report it ready.
  var _stopCount = 0;

  /// The Job [runJob] is running, or null.
  String? _runningJobId;

  /// The Job the policy was told started and not yet that it finished, and
  /// its Device as the Engine reported it: the Job running when the Engine
  /// ends, for [events].
  _UnfinishedJob? _unfinishedJob;

  /// Whether the user asked to stop the running Job.
  var _cancelling = false;

  /// Ends the Engine when the cancelled Job doesn't stop in time.
  Timer? _cancelTimer;

  /// Settles once the Job [runJob] is running has ended and the policy has
  /// heard about it; null when no Job is running.
  Future<void>? _jobEnded;

  /// Whether [withEngineStopped] has stopped the Engine, or is stopping it:
  /// an Engine that stops meanwhile isn't restarted, since the change starts
  /// the next one.
  var _planned = false;

  /// The handling of each Engine stop that [_onStopped] hasn't finished.
  final _stopsHandled = <Future<void>>{};

  /// The last [withEngineStopped] call, which the next one waits for.
  Future<void> _changes = Future.value();

  /// Starts the Engine and runs the handshake. [status] follows: ready,
  /// incompatible, or failed, possibly after restarts.
  Future<void> start() => _startEngine(readAgain: true);

  /// Starts a fresh Engine after [status] became [EngineStatusFailed],
  /// reading the command line again. The session's switch to the CPU holds;
  /// the new Engine counts as a first start, not a restart. Does nothing in
  /// any other status.
  Future<void> retry() async {
    if (_disposed || _status is! EngineStatusFailed) return;
    _emit(const EngineStatusStarting());
    await _startEngine(readAgain: true);
  }

  /// Starts an Engine, reading the command line again when [readAgain]. A
  /// [planned] start that fails is reported as such, and counts toward none
  /// of the policy's rules.
  Future<void> _startEngine({
    required bool readAgain,
    bool planned = false,
  }) async {
    final stopCount = _stopCount;
    _policy.started();
    try {
      final (connection, info) = await _connect(readAgain: readAgain);
      if (_disposed) {
        // Disposed while the Engine was starting.
        _stopAll();
        return;
      }
      // When the Engine stopped meanwhile, [_onStopped] handles it, or is
      // about to: an Engine that exits right after its handshake is never
      // shown ready.
      if (stopCount == _stopCount && _closed[connection] != true) {
        _policy.ready();
        _emit(
          EngineStatusReady(
            info,
            launch: connection.launch,
            cpuOnly: _policy.cpuOnly,
          ),
        );
      }
    } on _ProtocolMismatch catch (e) {
      _emit(
        EngineStatusIncompatible(
          found: e.found,
          expected: protocolVersion,
          launch: e.launch,
        ),
      );
    } on EngineStartFailure catch (e) {
      await _startFailed(e, planned: planned);
    } on Exception {
      await _startFailed(null, planned: planned);
    }
  }

  /// Starts an Engine and runs `engine.hello`.
  ///
  /// Throws [_ProtocolMismatch] if the Engine speaks another protocol
  /// version, and [EngineStartFailure] if it can't be started, or stops or
  /// misbehaves before answering.
  Future<(EngineConnection, EngineInfo)> _connect({
    required bool readAgain,
  }) async {
    final connection = await EngineConnection.start(
      () => _start(readAgain: readAgain),
      exitGrace: timings.exitGrace,
      exitWait: timings.exitWait,
      stderrQuiet: timings.stderrQuiet,
    );
    _connection = connection;
    unawaited(connection.closed.then((_) => _closed[connection] = true));
    // Say what the Engine was started with while its handshake runs, which
    // can take a while (its GPU check). A planned restart stays stopping.
    if (_status is EngineStatusStarting) {
      _emit(EngineStatusStarting(launch: connection.launch));
    }
    final handshakeTimeout = Timer(
      timings.handshakeTimeout,
      () => _close(
        connection,
        'the Engine had not answered engine.hello '
        '${timings.handshakeTimeout.inSeconds} s after it started',
      ),
    );
    final Map<String, Object?> result;
    try {
      result = await connection.call('engine.hello');
    } on EngineConnectionException catch (e) {
      throw _failure(connection, await connection.ended, '$e');
    } on Exception catch (e) {
      // The Engine answered with an error. It can't be used, so it is ended,
      // and the failure is the error rather than how it ended.
      _close(connection);
      final end = await connection.ended;
      throw EngineStartFailure(
        launch: connection.launch,
        error: '$e',
        stderr: end.stderr,
      );
    } finally {
      handshakeTimeout.cancel();
    }
    final found = result['protocol_version'];
    if (found is! int || found != protocolVersion) {
      _stopAll();
      throw _ProtocolMismatch(found is int ? found : 0, connection.launch);
    }
    unawaited(
      connection.closed.then((_) {
        final handled = _onStopped(connection);
        _stopsHandled.add(handled);
        unawaited(handled.whenComplete(() => _stopsHandled.remove(handled)));
      }),
    );
    return (connection, readEngineHello(result));
  }

  /// The Engine couldn't be started: stops what remains of it, then does
  /// what the policy decided. A [planned] start that failed is reported as
  /// such.
  Future<void> _startFailed(
    EngineStartFailure? failure, {
    required bool planned,
  }) async {
    if (planned) {
      _policy.plannedRestartFailed();
      _unfinishedJob = null;
      _stopAll();
      _emit(EngineStatusFailed(failure, plannedRestart: true));
      return;
    }
    final decision = _policy.ended(EngineEndCause.startFailure);
    _stopAll();
    if (_disposed) return;
    switch (decision) {
      case RestartDecision.giveUp:
        _emit(EngineStatusFailed(failure));
      case RestartDecision.restart || RestartDecision.restartCpuOnly:
        await _startEngine(readAgain: false);
      case RestartDecision.none:
        return;
    }
  }

  /// The Engine of [connection] stopped after its handshake: it crashed,
  /// broke the protocol, or the App ended it because a cancelled Job didn't
  /// stop. Shows it as starting at once, so that no Job is sent to it, then,
  /// once its process has exited, does what the policy decided. While a
  /// planned change has the Engine stopped, the policy hears of the end, but
  /// the change starts the next Engine.
  Future<void> _onStopped(EngineConnection connection) async {
    // [dispose] or a planned change ended it.
    if (_connection != connection) return;
    _connection = null;
    final ended = _track(connection);
    _stopCount++;
    if (_disposed) return;
    final planned = _planned;
    if (!planned) _emit(const EngineStatusStarting());
    // The Engine's answer to a running Job can still arrive after its
    // process exited, so the policy hears how the Job ended first. A Job
    // started on this Engine, so the wait can't change a quickStop decision.
    final jobEnded = _jobEnded;
    if (jobEnded != null) await jobEnded;
    if (_disposed) return;
    final cause = identical(connection, _endedForCancel)
        ? EngineEndCause.cancelTimedOut
        : EngineEndCause.crash;
    final decision = _policy.ended(cause);
    final job = _unfinishedJob;
    _unfinishedJob = null;
    if (cause == EngineEndCause.cancelTimedOut) {
      _record(EngineEventKind.endedForCancel, job);
    }
    if (decision == RestartDecision.restartCpuOnly) {
      _record(EngineEventKind.switchedToCpu, job);
    }
    if (planned) return;
    final stopped = _failure(
      connection,
      await ended,
      'the Engine stopped, and its process had not exited '
      '${timings.exitWait.inSeconds} s later',
    );
    if (_disposed) return;
    switch (decision) {
      case RestartDecision.restart || RestartDecision.restartCpuOnly:
        await _startEngine(readAgain: false);
      case RestartDecision.giveUp:
        _emit(EngineStatusFailed(stopped));
      case RestartDecision.none:
        return;
    }
  }

  /// Runs one Job, reporting the Engine's `job.progress` to [onProgress] as
  /// unit-free `done` and `total`.
  ///
  /// Throws [EngineNotReadyException] unless [status] is [EngineStatusReady]:
  /// the supervisor never holds a Job back for a later Engine. The caller
  /// decides what becomes of it; the Job queue keeps it queued.
  Future<JobOutcome> runJob(
    JobRequest job, {
    void Function(int done, int total)? onProgress,
  }) async {
    final ready = _status;
    final connection = _connection;
    if (ready is! EngineStatusReady ||
        connection == null ||
        _closed[connection] == true) {
      throw const EngineNotReadyException();
    }
    final device = ready.info.devices
        .where((d) => d.id == job.device)
        .firstOrNull;
    final deviceKind = device?.kind ?? DeviceKind.other;
    _policy.jobStarted(deviceKind);
    _unfinishedJob = (id: job.jobId, deviceId: job.device, device: device);
    final jobEnded = Completer<void>();
    _jobEnded = jobEnded.future;
    _runningJobId = job.jobId;
    _cancelling = false;
    var progressed = false;
    var succeeded = false;
    final progress = connection.notifications.listen((message) {
      final params = message['params'];
      if (message['method'] != 'job.progress' ||
          params is! Map<String, Object?> ||
          params['job_id'] != job.jobId) {
        return;
      }
      final done = params['done'];
      final total = params['total'];
      if (done is int && total is int) {
        if (done > 0) progressed = true;
        onProgress?.call(done, total);
      }
    });
    try {
      final result = await connection.call('job.run', {
        'job_id': job.jobId,
        'task': job.task,
        'input_path': job.inputPath,
        'output_path': job.outputPath,
        'model': job.model,
        'device': job.device,
        'params': job.params,
      });
      succeeded = true;
      // A path that isn't a string is read as missing.
      final outputPath = switch (result['output_path']) {
        final String path => path,
        _ => job.outputPath,
      };
      return JobOutcomeDone(
        JobOutput(
          outputPath: outputPath,
          previewPath: switch (result['preview_path']) {
            final String path => path,
            _ => outputPath,
          },
        ),
      );
    } on EngineRpcException catch (e) {
      // A Job failure carries its reason in `data`; any other JSON-RPC error
      // is a fault, reported like `internal`.
      return switch (e.data?['code']) {
        cancelledCode => const JobOutcomeCancelled(),
        final String code => JobOutcomeFailed(code),
        _ => const JobOutcomeFailed('internal'),
      };
    } on EngineConnectionException {
      // The Job ends once the process has exited, or [connection.ended] has
      // given up waiting for it. A Cancel pressed meanwhile counts.
      final end = await connection.ended;
      return _cancelling
          ? JobOutcomeCancelled(exited: end.exited)
          : JobOutcomeEngineStopped(crashed: !_disposed, exited: end.exited);
    } finally {
      unawaited(progress.cancel());
      _runningJobId = null;
      _cancelling = false;
      _cancelTimer?.cancel();
      _cancelTimer = null;
      // The Job finished, unless the Engine stopped during it: then only a
      // Job that succeeded finished before the end. A failure the Engine
      // answered after its process exited counts as ending with it.
      if (succeeded || _closed[connection] != true) {
        _policy.jobFinished(deviceKind, progressed: progressed);
        _unfinishedJob = null;
      }
      if (identical(_jobEnded, jobEnded.future)) _jobEnded = null;
      jobEnded.complete();
    }
  }

  /// Asks the Engine to stop the Job [jobId]. Its [runJob] then settles as
  /// cancelled, unless it finished first. When it hasn't stopped within
  /// [EngineTimings.cancelTimeout], the App ends the Engine and starts the
  /// next.
  Future<void> cancelJob(String jobId) async {
    final connection = _connection;
    if (_runningJobId == jobId && !_cancelling) {
      // Even when the Engine has already stopped and its process is still
      // exiting: the Job then ends as cancelled, as the user asked.
      _cancelling = true;
      if (connection != null) {
        _cancelTimer = Timer(timings.cancelTimeout, () {
          // An Engine that stopped meanwhile crashed, even while its
          // process is still exiting: the App didn't end it.
          if (_closed[connection] == true) return;
          _endedForCancel = connection;
          _close(
            connection,
            'a cancelled Job had not stopped '
            '${timings.cancelTimeout.inSeconds} s later',
          );
        });
      }
    }
    if (connection == null) return;
    try {
      await connection.call('job.cancel', {'job_id': jobId});
    } on Exception {
      // The Engine stopped: the Job's own [runJob] reports that.
    }
  }

  /// Stops the Engine for [change] and starts it again afterwards, reading
  /// the command line again, so that the new Engine sees what [change] did,
  /// such as installing or removing a Package.
  ///
  /// [status] becomes [EngineStatusStopping] at once, so that no Job is sent
  /// meanwhile, then, in order: the running Job finishes (with
  /// [cancelRunning], it is cancelled); the Engine is stopped, given
  /// [EngineTimings.stopGrace] to exit on its own before it is killed;
  /// [change] runs with no Engine running; and a new Engine starts. While an
  /// Engine is starting, the call first waits for that start to settle.
  ///
  /// The Engine is started again even when [change] throws: the result is
  /// then [ChangeFailed], and undoing what [change] did is its own job. An
  /// Engine that doesn't come back is reported as
  /// [EngineStatusFailed.plannedRestart]. Calls run one after another, never
  /// at once.
  Future<ChangeResult> withEngineStopped(
    Future<void> Function() change, {
    bool cancelRunning = false,
  }) {
    final result = _changes.then(
      (_) => _withEngineStopped(change, cancelRunning: cancelRunning),
    );
    _changes = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<ChangeResult> _withEngineStopped(
    Future<void> Function() change, {
    required bool cancelRunning,
  }) async {
    // A start in flight settles first: ready, failed or incompatible.
    while (_status is EngineStatusStarting && !_disposed) {
      await statuses.first.catchError((Object _) => _status);
      // The status stream is synchronous: let the emit that woke this call
      // finish before acting on it.
      await Future<void>.delayed(Duration.zero);
    }
    if (_disposed) return ChangeFailed(StateError('disposed'));
    _planned = true;
    try {
      _emit(const EngineStatusStopping());
      final jobId = _runningJobId;
      if (cancelRunning && jobId != null) unawaited(cancelJob(jobId));
      final jobEnded = _jobEnded;
      if (jobEnded != null) await jobEnded;
      // An Engine that stopped while the change waited for its Job has been
      // told to the policy, which then hears the change's deliberate end:
      // the change starts the next Engine as a first start.
      await Future.wait(_stopsHandled.toList());
      _policy.ended(EngineEndCause.deliberate);
      _unfinishedJob = null;
      final connection = _connection;
      if (connection != null) {
        _connection = null;
        final ended = _track(connection);
        _closeReasons[connection] ??= 'the App stopped the Engine for a change';
        connection.close(grace: timings.stopGrace);
        final end = await ended;
        if (end.killed) {
          developer.log(
            'The Engine had not exited ${timings.stopGrace.inSeconds} s '
            'after the App closed its stdin for a change, so it was killed',
            name: 'mintmancer.engine',
            level: 900,
          );
        }
      }
      // Every Engine that stopped is gone, or given up on.
      await Future.wait([for (final stopping in _stopping) stopping.ended]);
      if (_disposed) return ChangeFailed(StateError('disposed'));
      ChangeResult result = const ChangeApplied();
      try {
        await change();
      } on Object catch (error, stackTrace) {
        result = ChangeFailed(error, stackTrace);
      }
      if (_disposed) return result;
      _planned = false;
      _emit(const EngineStatusStarting());
      await _startEngine(readAgain: true, planned: true);
      return result;
    } finally {
      _planned = false;
    }
  }

  void _record(EngineEventKind kind, _UnfinishedJob? job) => events.add(
    EngineEvent(
      at: clock.now().toUtc(),
      kind: kind,
      jobId: job?.id,
      deviceId: job?.deviceId,
      deviceName: job?.device?.name,
    ),
  );

  /// Keeps [connection], whose Engine has stopped or is stopping, until its
  /// process has exited, however long that takes: the kill when its
  /// [EngineConnection.ended] gave up waiting may not have taken effect.
  /// Returns its end.
  Future<EngineEnd> _track(EngineConnection connection) {
    _stopping.add(connection);
    final ended = connection.ended;
    unawaited(
      ended.then((end) => end.exited.then((_) => _stopping.remove(connection))),
    );
    return ended;
  }

  /// Stops the Engine, even while it starts, and kills any stopped Engine
  /// still exiting. Nothing is started after it.
  Future<void> dispose() async {
    _disposed = true;
    _stopAll();
    await _statuses.close();
  }

  /// Stops the Engine, and kills any stopped Engine still exiting.
  void _stopAll() {
    final connection = _connection;
    _connection = null;
    for (final stopping in _stopping.toList()) {
      _close(stopping);
    }
    if (connection != null) _close(connection);
  }

  /// Ends [connection]'s Engine, for [reason] when it hasn't stopped yet.
  void _close(
    EngineConnection connection, [
    String reason = 'the App stopped the Engine',
  ]) {
    if (_closed[connection] != true) _closeReasons[connection] ??= reason;
    connection.close();
  }

  /// Why the Engine of [connection] failed, from how it [end]ed. [error]
  /// says it when neither the App nor the exit code does.
  EngineStartFailure _failure(
    EngineConnection connection,
    EngineEnd end,
    String error,
  ) {
    final reason = end.fault ?? _closeReasons[connection];
    return EngineStartFailure(
      launch: connection.launch,
      error: switch ((reason, end.exitCode)) {
        (final String reason, null) =>
          '$reason; the process had not exited ${timings.exitWait.inSeconds} '
              's after it was killed',
        (final String reason, _) => reason,
        (null, null) => error,
        (null, _) => null,
      },
      exitCode: end.exitCode,
      stderr: end.stderr,
    );
  }
}

/// A Job the policy was told started: its id, and the id of its Device and
/// the Device as the Engine reported it, if it did.
typedef _UnfinishedJob = ({String id, String deviceId, Device? device});

/// The Engine speaks protocol version [found], not this App's.
class _ProtocolMismatch implements Exception {
  const _ProtocolMismatch(this.found, this.launch);

  final int found;
  final EngineLaunch launch;
}
