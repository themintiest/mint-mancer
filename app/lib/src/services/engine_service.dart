import 'dart:async';

import 'package:mintmancer/src/engine_client/engine_connection.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

export 'package:mintmancer/src/engine_client/engine_process.dart'
    show EngineLaunch, EngineStartFailure;

/// The protocol version this App speaks. Must equal `x-protocol-version` in
/// protocol/protocol.schema.json.
const protocolVersion = 2;

/// The error code for a Job that stopped because the Engine stopped. The
/// Engine never sends it: the App reports it in the same way as the Engine's
/// own codes.
const engineCrashedCode = 'engine_crashed';

/// The error code for a Job stopped by `job.cancel`.
const cancelledCode = 'cancelled';

/// A Job failed. [code] is an error code from the protocol schema,
/// [engineCrashedCode], or a code from a newer Engine that this App doesn't
/// know: callers treat unknown codes as a generic failure.
class JobFailedException implements Exception {
  const JobFailedException(this.code, {this.engineExited});

  final String code;

  /// When the Engine stopped partway through the Job: completes once its
  /// process has exited, which may be after the Job failed. Null when the
  /// Engine itself reported the failure.
  final Future<void>? engineExited;

  @override
  String toString() => 'JobFailedException($code)';
}

/// The Engine speaks a different protocol version than this App.
class ProtocolMismatchException implements Exception {
  ProtocolMismatchException({required this.found, required this.expected});

  final int found;
  final int expected;

  @override
  String toString() =>
      'ProtocolMismatchException(found $found, expected $expected)';
}

/// Every deadline of the Engine's lifecycle.
class EngineTimings {
  const EngineTimings({
    required this.exitGrace,
    required this.exitWait,
    required this.stderrQuiet,
    required this.cancelTimeout,
    required this.quickStop,
  });

  /// The deadlines the App runs with.
  static const production = EngineTimings(
    exitGrace: Duration(seconds: 1),
    exitWait: Duration(seconds: 5),
    stderrQuiet: Duration(milliseconds: 200),
    cancelTimeout: Duration(seconds: 5),
    quickStop: Duration(seconds: 30),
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
}

/// The Engine stopped after its handshake other than through
/// [EngineService.stop].
class EngineStop {
  const EngineStop({required this.exited, required this.cancelTimedOut});

  /// Completes once the process has exited with why it stopped, for
  /// diagnostics; start the next Engine only then.
  final Future<EngineStartFailure> exited;

  /// Whether the App ended it because a cancelled Job didn't stop within
  /// [EngineTimings.cancelTimeout]. Otherwise it crashed or broke the
  /// protocol.
  final bool cancelTimedOut;
}

/// Starts the Engine, runs the handshake, runs Jobs and stops the Engine.
///
/// Each [connect] starts the Engine with the same starter, so a restart uses
/// the same command, packages folder and import path, read afresh.
class EngineService {
  EngineService(this._start, {this.timings = EngineTimings.production});

  final EngineStarter _start;

  /// The deadlines this service and its connections keep.
  final EngineTimings timings;

  EngineConnection? _connection;
  EngineLaunch? _launch;
  final _stopped = StreamController<EngineStop>.broadcast(sync: true);

  /// The connection the App ended because a cancelled Job didn't stop.
  EngineConnection? _endedForCancel;

  /// The connections that have closed, so that no more requests can be sent
  /// to them.
  final _closed = Expando<bool>();

  /// Why the App closed a connection that hadn't closed already.
  final _closeReasons = Expando<String>();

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

  /// The Job [runJob] is running, or null.
  String? _runningJobId;

  /// Whether the user asked to stop the running Job.
  var _cancelling = false;

  /// Ends the Engine when the cancelled Job doesn't stop in time.
  Timer? _cancelTimer;

  /// An event the moment the Engine stops after its handshake other than
  /// through [stop]: it crashed, broke the protocol, or the App ended it
  /// because a cancelled Job didn't stop within
  /// [EngineTimings.cancelTimeout]. It comes before the running Job's
  /// [runJob] fails. Start the next Engine with [connect] only once its
  /// [EngineStop.exited] has completed.
  Stream<EngineStop> get stopped => _stopped.stream;

  /// What the Engine was started with by the last [connect], once that has
  /// started it; null before. It stays after the Engine stops.
  EngineLaunch? get launch => _launch;

  /// Starts the Engine and runs `engine.hello`.
  ///
  /// Throws [ProtocolMismatchException] if the Engine speaks another protocol
  /// version, and [EngineStartFailure] if it can't be started, or stops or
  /// misbehaves before answering.
  Future<EngineInfo> connect() async {
    _launch = null;
    final connection = await EngineConnection.start(
      _start,
      exitGrace: timings.exitGrace,
      exitWait: timings.exitWait,
      stderrQuiet: timings.stderrQuiet,
    );
    _connection = connection;
    _launch = connection.launch;
    unawaited(connection.closed.then((_) => _closed[connection] = true));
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
    }
    final found = result['protocol_version'];
    if (found is! int || found != protocolVersion) {
      await stop();
      throw ProtocolMismatchException(
        found: found is int ? found : 0,
        expected: protocolVersion,
      );
    }
    unawaited(
      connection.closed.then((_) {
        if (_connection != connection) return; // [stop] ended it.
        _connection = null;
        _stopping.add(connection);
        final ended = connection.ended;
        // Until the process has exited, however long that takes: the kill
        // when [ended] gave up waiting may not have taken effect.
        unawaited(
          ended.then(
            (end) => end.exited.then((_) => _stopping.remove(connection)),
          ),
        );
        _stopped.add(
          EngineStop(
            exited: ended.then(
              (end) => _failure(
                connection,
                end,
                'the Engine stopped, and its process had not exited '
                '${timings.exitWait.inSeconds} s later',
              ),
            ),
            cancelTimedOut: identical(connection, _endedForCancel),
          ),
        );
      }),
    );
    return EngineInfo(
      engineVersion: result['engine_version'] as String? ?? '',
      devices: [
        for (final device in result['devices'] as List<Object?>? ?? const [])
          if (device is Map<String, Object?>) _device(device),
      ],
      models: [
        for (final model in _objects(result['models']))
          Model(
            id: model['id'] as String? ?? '',
            architecture: model['architecture'] as String? ?? '',
            runtimes: [
              for (final runtime in model['runtimes'] as List<Object?>? ?? [])
                if (runtime is String) runtime,
            ],
            package: model['package'] as String? ?? '',
            reason: _unavailability(model, ok: 'usable'),
          ),
      ],
      runtimes: [
        for (final runtime in _objects(result['runtimes']))
          Runtime(
            id: runtime['id'] as String? ?? '',
            reason: _unavailability(runtime, ok: 'available'),
          ),
      ],
      packages: [
        for (final package in _objects(result['packages']))
          InstalledPackage(
            id: package['id'] as String? ?? '',
            version: package['version'] as String? ?? '',
            kind: package['kind'] as String?,
            reason: _unavailability(package, ok: 'ok'),
          ),
      ],
    );
  }

  /// The objects in a list from the handshake; anything else is skipped.
  static Iterable<Map<String, Object?>> _objects(Object? list) =>
      (list is List<Object?> ? list : const <Object?>[])
          .whereType<Map<String, Object?>>();

  /// Null when [json]'s `status` is [ok]; otherwise its `reason`. A status
  /// this App doesn't know counts as unusable, with an empty code.
  static Unavailability? _unavailability(
    Map<String, Object?> json, {
    required String ok,
  }) {
    if (json['status'] == ok) return null;
    final reason = json['reason'];
    if (reason is! Map<String, Object?>) return const Unavailability('');
    return Unavailability(reason['code'] as String? ?? '', {
      for (final MapEntry(:key, :value)
          in (reason['params'] as Map<String, Object?>? ?? const {}).entries)
        key: '$value',
    });
  }

  /// Runs one Job with `job.run`, reporting the Engine's `job.progress` to
  /// [onProgress] as unit-free `done` and `total`.
  ///
  /// Throws [JobFailedException] when the Job fails, is cancelled, or the
  /// Engine stops ([engineCrashedCode]; [cancelledCode] when the Job was
  /// being cancelled).
  Future<JobOutput> runJob(
    JobRequest job, {
    void Function(int done, int total)? onProgress,
  }) async {
    final connection = _connection;
    if (connection == null || _closed[connection] == true) {
      throw const JobFailedException(engineCrashedCode);
    }
    _runningJobId = job.jobId;
    _cancelling = false;
    final progress = connection.notifications.listen((message) {
      final params = message['params'];
      if (message['method'] != 'job.progress' ||
          params is! Map<String, Object?> ||
          params['job_id'] != job.jobId) {
        return;
      }
      final done = params['done'];
      final total = params['total'];
      if (done is int && total is int) onProgress?.call(done, total);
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
      return JobOutput(
        outputPath: result['output_path'] as String? ?? job.outputPath,
        previewPath:
            result['preview_path'] as String? ??
            result['output_path'] as String? ??
            job.outputPath,
      );
    } on EngineRpcException catch (e) {
      // A Job failure carries its reason in `data`; any other JSON-RPC error
      // is a fault, reported like `internal`.
      throw JobFailedException(switch (e.data?['code']) {
        final String code => code,
        _ => 'internal',
      });
    } on EngineConnectionException {
      // The Job ends once the process has exited, or [connection.ended] has
      // given up waiting for it. A Cancel pressed meanwhile counts.
      final end = await connection.ended;
      throw JobFailedException(
        _cancelling ? cancelledCode : engineCrashedCode,
        engineExited: end.exited,
      );
    } finally {
      unawaited(progress.cancel());
      _runningJobId = null;
      _cancelling = false;
      _cancelTimer?.cancel();
      _cancelTimer = null;
    }
  }

  /// Asks the Engine to stop the Job [jobId]. The Job's [runJob] then fails
  /// with [cancelledCode], unless it finished first. When it hasn't stopped
  /// within [EngineTimings.cancelTimeout], the App ends the Engine, and
  /// [stopped] reports it.
  Future<void> cancelJob(String jobId) async {
    final connection = _connection;
    if (_runningJobId == jobId && !_cancelling) {
      // Even when the Engine has already stopped and its process is still
      // exiting: the Job then ends as cancelled, as the user asked.
      _cancelling = true;
      if (connection != null) {
        _cancelTimer = Timer(timings.cancelTimeout, () {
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

  /// Engines that stopped on their own and whose process may still be
  /// exiting: [stop] kills them too, so that none outlives the App.
  final _stopping = <EngineConnection>{};

  /// Stops the Engine, and kills any stopped Engine still exiting.
  Future<void> stop() async {
    final connection = _connection;
    _connection = null;
    for (final stopping in _stopping.toList()) {
      _close(stopping);
    }
    if (connection != null) _close(connection);
  }

  static Device _device(Map<String, Object?> json) {
    final reason = json['reason'];
    return Device(
      id: json['id'] as String? ?? '',
      kind: switch (json['kind']) {
        'gpu' => DeviceKind.gpu,
        'cpu' => DeviceKind.cpu,
        _ => DeviceKind.other,
      },
      name: json['name'] as String?,
      memoryBytes: json['memory_bytes'] as int?,
      vendorId: json['vendor_id'] as int?,
      deviceId: json['device_id'] as int?,
      driverVersion: json['driver_version'] as String?,
      reason: json['status'] == 'usable'
          ? null
          : reason is Map<String, Object?>
          ? DeviceReason(reason['code'] as String? ?? '', {
              for (final MapEntry(:key, :value)
                  in (reason['params'] as Map<String, Object?>? ?? const {})
                      .entries)
                key: '$value',
            })
          : const DeviceReason(''),
    );
  }
}
