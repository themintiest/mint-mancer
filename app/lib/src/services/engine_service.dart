import 'dart:async';

import 'package:mintmancer/src/engine_client/engine_connection.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';

/// The protocol version this App speaks. Must equal `x-protocol-version` in
/// protocol/protocol.schema.json.
const protocolVersion = 1;

/// The kind of a [Device].
enum DeviceKind { cuda, cpu, other }

/// Why a [Device] can't be used: a code from the protocol schema, and its
/// parameters. Codes this App doesn't know are kept as they are.
class DeviceReason {
  const DeviceReason(this.code, [this.params = const {}]);

  final String code;
  final Map<String, String> params;
}

/// A Device the Engine detected.
///
/// [id] is opaque: pass it back to the Engine unchanged.
class Device {
  const Device({
    required this.id,
    required this.kind,
    this.name,
    this.memoryBytes,
    this.driverVersion,
    this.reason,
  });

  final String id;
  final DeviceKind kind;
  final String? name;
  final int? memoryBytes;
  final String? driverVersion;

  /// Why the Device can't be used, or null when it can.
  final DeviceReason? reason;

  bool get usable => reason == null;
}

/// The Device a Job runs on when the user hasn't chosen one: the first usable
/// CUDA GPU, otherwise the first usable Device (the CPU). Null when no Device
/// is usable.
Device? preferredDevice(List<Device> devices) =>
    devices.where((d) => d.usable && d.kind == DeviceKind.cuda).firstOrNull ??
    devices.where((d) => d.usable).firstOrNull;

/// An installed Model, as the Engine reports it.
class Model {
  const Model({
    required this.id,
    required this.architecture,
    required this.runtime,
  });

  final String id;
  final String architecture;
  final String runtime;
}

/// What the Engine reported in its handshake.
class EngineInfo {
  const EngineInfo({
    required this.engineVersion,
    required this.devices,
    this.models = const [],
  });

  final String engineVersion;
  final List<Device> devices;
  final List<Model> models;
}

/// The error code for a Job that stopped because the Engine stopped. The
/// Engine never sends it: the App reports it in the same way as the Engine's
/// own codes.
const engineCrashedCode = 'engine_crashed';

/// The error code for a Job stopped by `job.cancel`.
const cancelledCode = 'cancelled';

/// What one Job asks of the Engine, in the shape of `job.run`.
class JobRequest {
  const JobRequest({
    required this.jobId,
    required this.task,
    required this.inputPath,
    required this.outputPath,
    required this.model,
    required this.device,
    required this.params,
  });

  final String jobId;

  /// The Task id, such as `image_upscaling`.
  final String task;
  final String inputPath;
  final String outputPath;

  /// A Model id from the handshake.
  final String model;

  /// A usable Device id from the handshake, passed back unchanged.
  final String device;

  /// The Task's own parameters.
  final Map<String, Object?> params;
}

/// The files a finished Job left.
class JobOutput {
  const JobOutput({required this.outputPath, required this.previewPath});

  final String outputPath;

  /// An image of the output for display; it may be the output itself.
  final String previewPath;
}

/// A Job failed. [code] is an error code from the protocol schema,
/// [engineCrashedCode], or a code from a newer Engine that this App doesn't
/// know: callers treat unknown codes as a generic failure.
class JobFailedException implements Exception {
  const JobFailedException(this.code);

  final String code;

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

/// Starts the Engine, runs the handshake, runs Jobs and stops the Engine.
class EngineService {
  EngineService(this._start);

  final EngineStarter _start;
  EngineConnection? _connection;

  /// Starts the Engine and runs `engine.hello`.
  ///
  /// Throws [ProtocolMismatchException] if the Engine speaks another protocol
  /// version, and [EngineConnectionException] if it stops or misbehaves.
  Future<EngineInfo> connect() async {
    final connection = await EngineConnection.start(_start);
    _connection = connection;
    final result = await connection.call('engine.hello');
    final found = result['protocol_version'];
    if (found is! int || found != protocolVersion) {
      await stop();
      throw ProtocolMismatchException(
        found: found is int ? found : 0,
        expected: protocolVersion,
      );
    }
    return EngineInfo(
      engineVersion: result['engine_version'] as String? ?? '',
      devices: [
        for (final device in result['devices'] as List<Object?>? ?? const [])
          if (device is Map<String, Object?>) _device(device),
      ],
      models: [
        for (final model in result['models'] as List<Object?>? ?? const [])
          if (model is Map<String, Object?>)
            Model(
              id: model['id'] as String? ?? '',
              architecture: model['architecture'] as String? ?? '',
              runtime: model['runtime'] as String? ?? '',
            ),
      ],
    );
  }

  /// Runs one Job with `job.run`, reporting the Engine's `job.progress` to
  /// [onProgress] as unit-free `done` and `total`.
  ///
  /// Throws [JobFailedException] when the Job fails, is cancelled, or the
  /// Engine stops ([engineCrashedCode]).
  Future<JobOutput> runJob(
    JobRequest job, {
    void Function(int done, int total)? onProgress,
  }) async {
    final connection = _connection;
    if (connection == null) throw const JobFailedException(engineCrashedCode);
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
      throw const JobFailedException(engineCrashedCode);
    } finally {
      unawaited(progress.cancel());
    }
  }

  /// Asks the Engine to stop the Job [jobId]. The Job's [runJob] then fails
  /// with [cancelledCode], unless it finished first.
  Future<void> cancelJob(String jobId) async {
    try {
      await _connection?.call('job.cancel', {'job_id': jobId});
    } on Exception {
      // The Engine stopped: the Job's own [runJob] reports that.
    }
  }

  /// Stops the Engine.
  Future<void> stop() async {
    final connection = _connection;
    _connection = null;
    await connection?.close();
  }

  static Device _device(Map<String, Object?> json) {
    final reason = json['reason'];
    return Device(
      id: json['id'] as String? ?? '',
      kind: switch (json['kind']) {
        'cuda' => DeviceKind.cuda,
        'cpu' => DeviceKind.cpu,
        _ => DeviceKind.other,
      },
      name: json['name'] as String?,
      memoryBytes: json['memory_bytes'] as int?,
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
