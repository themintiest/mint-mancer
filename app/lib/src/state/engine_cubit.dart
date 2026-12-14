import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/device_choice.dart';
import 'package:mintmancer/src/services/engine_restart_policy.dart';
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
    this.cpuOnly = false,
  });

  @override
  final EngineLaunch? launch;

  final List<Device> devices;

  /// Whether Jobs run on the CPU for the rest of the session, after repeated
  /// GPU crashes, whatever Device was chosen.
  final bool cpuOnly;

  /// Every Model of the installed Model packages, usable or not.
  final List<Model> models;
  final List<Runtime> runtimes;
  final List<InstalledPackage> packages;

  /// The Model a Job runs with: the first usable one. Null when none is.
  Model? get jobModel => models.where((model) => model.usable).firstOrNull;

  /// The Device Jobs run on, given the id of the Device the user [chosen] in
  /// Settings (null for Automatic). See [chooseDevice].
  DeviceChoice deviceChoice(String? chosen) =>
      chooseDevice(devices, chosen, cpuOnly: cpuOnly);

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
/// (see [EngineRestartPolicy]).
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
/// When the Engine stops on its own, or is ended because a cancelled Job
/// didn't stop, the Cubit starts it again, gives up, or starts it again with
/// Jobs on the CPU only, as [EngineRestartPolicy] decides. The policy's
/// deadline is the service's [EngineTimings.quickStop].
class EngineCubit extends Cubit<EngineState> {
  /// [stopwatch] times how long each Engine has run; tests pass one that
  /// follows their fake clock.
  EngineCubit(this._service, {Stopwatch Function() stopwatch = Stopwatch.new})
    : _policy = EngineRestartPolicy(
        quickStop: _service.timings.quickStop,
        stopwatch: stopwatch,
      ),
      super(const EngineStarting()) {
    _stops = _service.stopped.listen(_restart);
  }

  final EngineService _service;
  final EngineRestartPolicy _policy;
  late final StreamSubscription<EngineStop> _stops;

  /// Whether [close] has been called. Set before it waits on anything, so
  /// that a [start] that finishes meanwhile sees it.
  var _closing = false;

  /// Counts the Engine's stops, so that a [start] whose Engine stopped
  /// before the handshake's answer was handled doesn't report it ready.
  var _stopCount = 0;

  /// Settles once the Job [runJob] is running has ended and the policy has
  /// heard about it; null when no Job is running.
  Future<void>? _jobEnded;

  /// Shows the Engine as starting at once, so that no Job is sent to it,
  /// then, once its process has exited, does what the policy decided.
  Future<void> _restart(EngineStop stop) async {
    _stopCount++;
    if (_closing) return;
    emit(const EngineStarting());
    // The Engine's answer to a running Job can still arrive after its
    // process exited, so the policy hears how the Job ended first. A Job
    // started on this Engine, so the wait can't change a quickStop decision.
    final jobEnded = _jobEnded;
    if (jobEnded != null) await jobEnded;
    if (_closing) return;
    final decision = _policy.ended(
      stop.cancelTimedOut
          ? EngineEndCause.cancelTimedOut
          : EngineEndCause.crash,
    );
    final stopped = await stop.exited;
    if (_closing) return;
    switch (decision) {
      case RestartDecision.restart || RestartDecision.restartCpuOnly:
        await start();
      case RestartDecision.giveUp:
        emit(EngineFailed(stopped));
      case RestartDecision.none:
        return;
    }
  }

  /// Starts the Engine and runs the handshake.
  Future<void> start() async {
    final stopCount = _stopCount;
    _policy.started();
    try {
      final info = await _service.connect();
      if (_closing) {
        // The App closed while the Engine was starting.
        await _service.stop();
        return;
      }
      // When the Engine stopped meanwhile, [_restart] has handled it.
      if (stopCount == _stopCount) {
        _policy.ready();
        emit(
          EngineReady(
            info.devices,
            models: info.models,
            runtimes: info.runtimes,
            packages: info.packages,
            launch: _service.launch,
            cpuOnly: _policy.cpuOnly,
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
      await _startFailed(e);
    } on Exception {
      await _startFailed(null);
    }
  }

  /// The Engine couldn't be started: stops what remains of it, then does
  /// what the policy decided.
  Future<void> _startFailed(EngineStartFailure? failure) async {
    final decision = _policy.ended(EngineEndCause.startFailure);
    await _service.stop();
    if (isClosed) return;
    switch (decision) {
      case RestartDecision.giveUp:
        emit(EngineFailed(failure));
      case RestartDecision.restart || RestartDecision.restartCpuOnly:
        await start();
      case RestartDecision.none:
        return;
    }
  }

  /// Runs one Job on the Engine. See [EngineService.runJob].
  Future<JobOutput> runJob(
    JobRequest job, {
    void Function(int done, int total)? onProgress,
  }) async {
    // A Job reaches the Engine only while it is ready: the Engine is shown
    // as starting from the moment it stops.
    final ready = state;
    final deviceKind = ready is EngineReady
        ? ready.devices.where((d) => d.id == job.device).firstOrNull?.kind ??
              DeviceKind.other
        : null;
    if (deviceKind != null) _policy.jobStarted(deviceKind);
    final jobEnded = Completer<void>();
    _jobEnded = jobEnded.future;
    final stopCount = _stopCount;
    var progressed = false;
    var succeeded = false;
    try {
      final output = await _service.runJob(
        job,
        onProgress: (done, total) {
          if (done > 0) progressed = true;
          onProgress?.call(done, total);
        },
      );
      succeeded = true;
      return output;
    } finally {
      // The Job finished, unless the Engine stopped during it: then only a
      // Job that succeeded finished before the end. A failure the Engine
      // answered after its process exited counts as ending with it.
      if (deviceKind != null && (succeeded || stopCount == _stopCount)) {
        _policy.jobFinished(deviceKind, progressed: progressed);
      }
      if (identical(_jobEnded, jobEnded.future)) _jobEnded = null;
      jobEnded.complete();
    }
  }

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
