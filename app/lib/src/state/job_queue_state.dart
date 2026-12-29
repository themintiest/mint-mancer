import 'package:mintmancer/src/services/protocol_types.dart';

export 'package:mintmancer/src/services/job_outcome.dart'
    show cancelledCode, engineCrashedCode;
export 'package:mintmancer/src/services/protocol_types.dart'
    show DeviceKind, JobOutput;

/// What a Workspace asks the queue to run: one Task applied to one input.
class JobSpec {
  const JobSpec({
    required this.task,
    required this.inputPath,
    required this.outputExtension,
    required this.params,
    this.onCpu = false,
  });

  /// The Task id, such as `image_upscaling`.
  final String task;

  /// The absolute path of the input file.
  final String inputPath;

  /// The extension of the output file, which names its format.
  final String outputExtension;

  /// The Task's own parameters, in the shape of the protocol schema.
  final Map<String, Object?> params;

  /// Whether this Job alone runs on the CPU, whatever Device is chosen.
  final bool onCpu;
}

/// Where a Job is in its life.
sealed class JobStatus {
  const JobStatus();
}

/// Waiting for the Engine, or for the Job before it.
final class JobQueued extends JobStatus {
  const JobQueued();
}

/// Running on the Engine. [total] is 0 until the Engine reports progress.
final class JobRunning extends JobStatus {
  const JobRunning({this.done = 0, this.total = 0, this.cancelling = false});

  final int done;
  final int total;

  /// Whether the user asked to cancel the Job and it hasn't stopped yet.
  final bool cancelling;

  /// The share of the Job that is done, from 0 to 1.
  double get fraction => total <= 0 ? 0 : (done / total).clamp(0, 1);
}

/// Finished, with its output in the working folder.
final class JobSucceeded extends JobStatus {
  const JobSucceeded(this.output, {this.exportedTo});

  final JobOutput output;

  /// Where the output was last Exported to; null until it has been.
  final String? exportedTo;
}

/// Failed with an error [code]: one from the protocol schema,
/// [engineCrashedCode], or a code this App doesn't know.
final class JobFailed extends JobStatus {
  const JobFailed(this.code, {this.model});

  final String code;

  /// The id of the Model it ran with, when the Engine reported the error.
  final String? model;
}

/// Stopped at the user's request.
final class JobCancelled extends JobStatus {
  const JobCancelled();
}

/// One Job in the queue.
class Job {
  const Job({
    required this.id,
    required this.spec,
    this.status = const JobQueued(),
    this.device,
    this.startedAt,
    this.finishedAt,
  });

  final String id;
  final JobSpec spec;
  final JobStatus status;

  /// The kind of Device the Job was last started on; null before that.
  final DeviceKind? device;

  /// When the Engine started the Job.
  final DateTime? startedAt;

  /// When the Job stopped, for whatever reason.
  final DateTime? finishedAt;

  /// Whether the Job is queued or running.
  bool get active => status is JobQueued || status is JobRunning;

  Job withStatus(
    JobStatus status, {
    DeviceKind? device,
    DateTime? startedAt,
    DateTime? finishedAt,
  }) => Job(
    id: id,
    spec: spec,
    status: status,
    device: device ?? this.device,
    startedAt: startedAt ?? this.startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
  );
}

/// Every Job submitted since the App started, oldest first, except the
/// finished ones whose output was discarded.
class JobQueueState {
  const JobQueueState([this.jobs = const []]);

  final List<Job> jobs;

  /// The Job with [id], or null.
  Job? job(String id) => jobs.where((job) => job.id == id).firstOrNull;

  /// The Job the Engine is running, or null.
  Job? get running => jobs.where((job) => job.status is JobRunning).firstOrNull;
}
