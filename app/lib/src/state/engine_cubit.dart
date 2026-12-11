import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/device_choice.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

export 'package:mintmancer/src/services/device_choice.dart'
    show CpuFallback, DeviceChoice;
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

  /// The Device Jobs run on, given the id of the Device the user [chosen] in
  /// Settings (null for Automatic). See [chooseDevice].
  DeviceChoice deviceChoice(String? chosen) => chooseDevice(devices, chosen);

  @override
  bool get canRunJobs => jobModel != null && deviceChoice(null).device != null;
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

/// The Engine couldn't be started, or stopped during the handshake, or a
/// restarted Engine stopped again soon after it started, before it ran a Job
/// (see [quickStop]).
class EngineFailed extends EngineState {
  const EngineFailed([this.startFailure]);

  /// Why, for diagnostics; null when nothing more is known.
  final EngineStartFailure? startFailure;

  @override
  EngineLaunch? get launch => startFailure?.launch;
}

/// Starts the Engine and holds what its handshake reported. Closing the Cubit
/// stops the Engine.
///
/// How soon after its handshake a restarted Engine that stops before it ran
/// a Job counts as failing to start, rather than as stopping after it ran
/// fine.
const quickStop = Duration(seconds: 30);

/// When the Engine stops on its own, or is ended because a cancelled Job
/// didn't stop, the Cubit starts it again. A restarted Engine that stops
/// again within [quickStop] of its handshake, before it ran a Job, isn't
/// restarted: the Engine has failed.
class EngineCubit extends Cubit<EngineState> {
  EngineCubit(this._service) : super(const EngineStarting()) {
    _stops = _service.stopped.listen(_restart);
  }

  final EngineService _service;
  late final StreamSubscription<Future<EngineStartFailure>> _stops;

  /// Whether [close] has been called. Set before it waits on anything, so
  /// that a [start] that finishes meanwhile sees it.
  var _closing = false;

  /// Counts the Engine's stops, so that a [start] whose Engine stopped
  /// before the handshake's answer was handled doesn't report it ready.
  var _stopCount = 0;

  /// Whether the Engine running now was started by [_restart].
  var _restarted = false;

  /// Shows the Engine as starting at once, so that no Job is sent to it,
  /// then, once its process has exited, starts it again or gives up.
  Future<void> _restart(Future<EngineStartFailure> exited) async {
    _stopCount++;
    if (_closing) return;
    final sinceReady = _service.sinceReady;
    final giveUp =
        _restarted &&
        !_service.ranJob &&
        sinceReady != null &&
        sinceReady < quickStop;
    emit(const EngineStarting());
    final stopped = await exited;
    if (_closing) return;
    if (giveUp) {
      emit(EngineFailed(stopped));
      return;
    }
    _restarted = true;
    await start();
  }

  /// Starts the Engine and runs the handshake.
  Future<void> start() async {
    final stopCount = _stopCount;
    try {
      final info = await _service.connect();
      if (_closing) {
        // The App closed while the Engine was starting.
        await _service.stop();
        return;
      }
      // When the Engine stopped meanwhile, [_restart] has handled it.
      if (stopCount == _stopCount) {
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
    _closing = true;
    unawaited(_stops.cancel());
    await _service.stop();
    return super.close();
  }
}
