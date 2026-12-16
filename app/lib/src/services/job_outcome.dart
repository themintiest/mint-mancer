import 'package:mintmancer/src/services/protocol_types.dart';

/// The error code for a Job that stopped because the Engine stopped. The
/// Engine never sends it: the App reports it in the same way as the Engine's
/// own codes.
const engineCrashedCode = 'engine_crashed';

/// The error code for a Job stopped by `job.cancel`.
const cancelledCode = 'cancelled';

/// How a Job that [EngineSupervisor.runJob] ran ended.
sealed class JobOutcome {
  const JobOutcome();

  /// When the Engine stopped during the Job: completes once its process has
  /// exited, which may be after the Job settled, or never, for a process
  /// stuck in a driver call. Until then the process may still write the
  /// Job's files. Null when the Engine itself answered the Job.
  Future<void>? get exited => null;
}

/// The Engine finished the Job and wrote [output].
class JobOutcomeDone extends JobOutcome {
  const JobOutcomeDone(this.output);

  final JobOutput output;
}

/// The Engine reported that the Job failed with [code]: a code from the
/// protocol schema, or one from a newer Engine that this App doesn't know,
/// which callers treat as a generic failure.
class JobOutcomeFailed extends JobOutcome {
  const JobOutcomeFailed(this.code);

  final String code;
}

/// The Job stopped because it was cancelled: the Engine stopped it, or the
/// Engine stopped while the cancel was pending, as when the App ended it
/// because the Job didn't stop in time.
class JobOutcomeCancelled extends JobOutcome {
  const JobOutcomeCancelled({this.exited});

  @override
  final Future<void>? exited;
}

/// The Engine stopped during the Job. [crashed] says it stopped on its own,
/// rather than because the App stopped it.
class JobOutcomeEngineStopped extends JobOutcome {
  const JobOutcomeEngineStopped({required this.crashed, required this.exited});

  final bool crashed;

  @override
  final Future<void> exited;
}

/// A Job was given to the Engine while it wasn't ready. Jobs are never held
/// back for a later Engine.
class EngineNotReadyException implements Exception {
  const EngineNotReadyException();

  @override
  String toString() => 'EngineNotReadyException()';
}
