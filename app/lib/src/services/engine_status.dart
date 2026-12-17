import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// The Engine's status, as [EngineSupervisor] reports it.
sealed class EngineStatus {
  const EngineStatus();
}

/// The Engine is starting: a first start, or a restart after it stopped.
/// No Job is sent to it.
class EngineStatusStarting extends EngineStatus {
  const EngineStatusStarting({this.launch});

  /// What the Engine was started with, once its process has started and
  /// until its handshake ends; null before.
  final EngineLaunch? launch;
}

/// The Engine's handshake succeeded, and it takes Jobs.
class EngineStatusReady extends EngineStatus {
  const EngineStatusReady(
    this.info, {
    required this.launch,
    required this.cpuOnly,
  });

  /// What the latest `engine.hello` reported.
  final EngineInfo info;

  /// What the Engine was started with.
  final EngineLaunch launch;

  /// Whether Jobs run on the CPU for the rest of the session, after repeated
  /// GPU crashes.
  final bool cpuOnly;
}

/// The Engine is stopped, or stopping, for a planned change. No Job is sent
/// to it.
class EngineStatusStopping extends EngineStatus {
  const EngineStatusStopping();
}

/// The Engine couldn't be started, stopped during its handshake or didn't
/// answer it in time, a restarted Engine stopped again soon after it
/// started, before it ran a Job, or the Engine didn't come back after a
/// planned change. No Engine is started after it, until a retry.
class EngineStatusFailed extends EngineStatus {
  const EngineStatusFailed(this.reason, {this.plannedRestart = false});

  /// Why, for diagnostics; null when nothing more is known.
  final EngineStartFailure? reason;

  /// Whether it was the Engine started again after a planned change that
  /// failed.
  final bool plannedRestart;
}

/// The Engine speaks protocol version [found] instead of [expected]: the
/// installation is broken.
class EngineStatusIncompatible extends EngineStatus {
  const EngineStatusIncompatible({
    required this.found,
    required this.expected,
    required this.launch,
  });

  final int found;
  final int expected;
  final EngineLaunch launch;
}
