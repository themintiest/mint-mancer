import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

export 'package:mintmancer/src/services/protocol_types.dart'
    show
        Device,
        DeviceKind,
        DeviceReason,
        InstalledPackage,
        Model,
        Runtime,
        Unavailability;

/// The Engine's state as the App sees it.
sealed class EngineState {
  const EngineState();

  /// Whether the Engine can take a Job: it is ready, with a usable Model and
  /// a usable Device.
  bool get canRunJobs => false;

  /// What the App started the Engine with, for diagnostics; null while it
  /// starts, or when that isn't known.
  EngineLaunch? get launch => null;
}

/// The Engine is starting, or the handshake hasn't finished.
class EngineStarting extends EngineState {
  const EngineStarting();
}

/// The handshake succeeded.
class EngineReady extends EngineState {
  const EngineReady(
    this.devices, {
    this.models = const [],
    this.runtimes = const [],
    this.packages = const [],
    this.launch,
  });

  @override
  final EngineLaunch? launch;

  final List<Device> devices;

  /// Every Model of the installed Model packages, usable or not.
  final List<Model> models;
  final List<Runtime> runtimes;
  final List<InstalledPackage> packages;

  /// The Model a Job runs with: the first usable one. Null when none is.
  Model? get jobModel => models.where((model) => model.usable).firstOrNull;

  @override
  bool get canRunJobs => jobModel != null && preferredDevice(devices) != null;
}

/// The Engine speaks another protocol version: the installation is broken.
class EngineIncompatible extends EngineState {
  const EngineIncompatible({
    required this.found,
    required this.expected,
    this.launch,
  });

  final int found;
  final int expected;

  @override
  final EngineLaunch? launch;
}

/// The Engine couldn't be started, or stopped during the handshake.
class EngineFailed extends EngineState {
  const EngineFailed([this.startFailure]);

  /// Why, for diagnostics; null when nothing more is known.
  final EngineStartFailure? startFailure;

  @override
  EngineLaunch? get launch => startFailure?.launch;
}

/// Starts the Engine and holds what its handshake reported. Closing the Cubit
/// stops the Engine.
class EngineCubit extends Cubit<EngineState> {
  EngineCubit(this._service) : super(const EngineStarting());

  final EngineService _service;

  /// Starts the Engine and runs the handshake.
  Future<void> start() async {
    try {
      final info = await _service.connect();
      if (!isClosed) {
        emit(
          EngineReady(
            info.devices,
            models: info.models,
            runtimes: info.runtimes,
            packages: info.packages,
            launch: _service.launch,
          ),
        );
      }
    } on ProtocolMismatchException catch (e) {
      if (!isClosed) {
        emit(
          EngineIncompatible(
            found: e.found,
            expected: e.expected,
            launch: _service.launch,
          ),
        );
      }
    } on EngineStartFailure catch (e) {
      await _service.stop();
      if (!isClosed) emit(EngineFailed(e));
    } on Exception {
      await _service.stop();
      if (!isClosed) emit(const EngineFailed());
    }
  }

  /// Runs one Job on the Engine. See [EngineService.runJob].
  Future<JobOutput> runJob(
    JobRequest job, {
    void Function(int done, int total)? onProgress,
  }) => _service.runJob(job, onProgress: onProgress);

  /// Asks the Engine to stop a Job. See [EngineService.cancelJob].
  Future<void> cancelJob(String jobId) => _service.cancelJob(jobId);

  @override
  Future<void> close() async {
    await _service.stop();
    return super.close();
  }
}
