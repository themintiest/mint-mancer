import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/services/working_folder.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';

export 'package:mintmancer/src/services/engine_service.dart'
    show JobOutput, cancelledCode, engineCrashedCode;

/// What a Workspace asks the queue to run: one Task applied to one input.
class JobSpec {
  const JobSpec({
    required this.task,
    required this.inputPath,
    required this.outputExtension,
    required this.params,
  });

  /// The Task id, such as `image_upscaling`.
  final String task;

  /// The absolute path of the input file.
  final String inputPath;

  /// The extension of the output file, which names its format.
  final String outputExtension;

  /// The Task's own parameters, in the shape of the protocol schema.
  final Map<String, Object?> params;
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

/// Finished, with its output.
final class JobSucceeded extends JobStatus {
  const JobSucceeded(this.output);

  final JobOutput output;
}

/// Failed with an error [code]: one from the protocol schema,
/// [engineCrashedCode], or a code this App doesn't know.
final class JobFailed extends JobStatus {
  const JobFailed(this.code);

  final String code;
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
    this.startedAt,
    this.finishedAt,
  });

  final String id;
  final JobSpec spec;
  final JobStatus status;

  /// When the Engine started the Job.
  final DateTime? startedAt;

  /// When the Job stopped, for whatever reason.
  final DateTime? finishedAt;

  /// Whether the Job is queued or running.
  bool get active => status is JobQueued || status is JobRunning;

  Job _with(JobStatus status, {DateTime? startedAt, DateTime? finishedAt}) =>
      Job(
        id: id,
        spec: spec,
        status: status,
        startedAt: startedAt ?? this.startedAt,
        finishedAt: finishedAt ?? this.finishedAt,
      );
}

/// Every Job submitted since the App started, oldest first.
class JobQueueState {
  const JobQueueState([this.jobs = const []]);

  final List<Job> jobs;

  /// The Job with [id], or null.
  Job? job(String id) => jobs.where((job) => job.id == id).firstOrNull;

  /// The Job the Engine is running, or null.
  Job? get running => jobs.where((job) => job.status is JobRunning).firstOrNull;
}

/// The App's Job queue. Workspaces submit Jobs; the queue hands them to the
/// Engine one at a time, in order, as soon as the Engine is ready.
///
/// The queue chooses the Model and the Device for each Job when it starts.
class JobQueueCubit extends Cubit<JobQueueState> {
  JobQueueCubit(this._engine, this._workingFolder)
    : super(const JobQueueState()) {
    _engineChanges = _engine.stream.listen((_) => _runNext());
  }

  final EngineCubit _engine;
  final WorkingFolder _workingFolder;
  late final StreamSubscription<EngineState> _engineChanges;

  /// Makes Job ids unique across App sessions, so a new Job's output never
  /// lands on an old one's.
  final _session = clock.now().microsecondsSinceEpoch;
  var _count = 0;

  /// Adds a Job to the queue and returns its id.
  String submit(JobSpec spec) {
    final id = 'job-$_session-${++_count}';
    emit(JobQueueState([...state.jobs, Job(id: id, spec: spec)]));
    _runNext();
    return id;
  }

  /// Cancels the Job [id]. A queued Job is dropped at once; a running one
  /// stops when the Engine reaches a checkpoint, unless it finishes first.
  Future<void> cancel(String id) async {
    final job = state.job(id);
    switch (job?.status) {
      case JobQueued():
        _update(id, (job) => job._with(const JobCancelled()));
      case JobRunning(:final done, :final total, cancelling: false):
        _update(
          id,
          (job) =>
              job._with(JobRunning(done: done, total: total, cancelling: true)),
        );
        await _engine.cancelJob(id);
      default:
        return;
    }
  }

  void _runNext() {
    if (isClosed || state.running != null) return;
    final next = state.jobs.where((job) => job.status is JobQueued).firstOrNull;
    final engine = _engine.state;
    if (next == null || engine is! EngineReady) return;
    unawaited(_run(next, engine));
  }

  Future<void> _run(Job job, EngineReady engine) async {
    _update(
      job.id,
      (job) => job._with(const JobRunning(), startedAt: clock.now()),
    );
    JobStatus outcome;
    try {
      final model = engine.models.firstOrNull;
      final device = preferredDevice(engine.devices);
      if (model == null || device == null) {
        throw const JobFailedException('internal');
      }
      final output = await _engine.runJob(
        JobRequest(
          jobId: job.id,
          task: job.spec.task,
          inputPath: job.spec.inputPath,
          outputPath: _workingFolder.outputPath(
            job.id,
            job.spec.outputExtension,
          ),
          model: model.id,
          device: device.id,
          params: job.spec.params,
        ),
        onProgress: (done, total) => _update(job.id, (job) {
          final status = job.status;
          return status is JobRunning
              ? job._with(
                  JobRunning(
                    done: done,
                    total: total,
                    cancelling: status.cancelling,
                  ),
                )
              : job;
        }),
      );
      outcome = JobSucceeded(output);
    } on JobFailedException catch (e) {
      outcome = e.code == cancelledCode
          ? const JobCancelled()
          : JobFailed(e.code);
    } on FileSystemException {
      outcome = const JobFailed('internal');
    }
    if (isClosed) return;
    _update(job.id, (job) => job._with(outcome, finishedAt: clock.now()));
    _runNext();
  }

  void _update(String id, Job Function(Job job) change) {
    if (isClosed) return;
    emit(
      JobQueueState([
        for (final job in state.jobs) job.id == id ? change(job) : job,
      ]),
    );
  }

  @override
  Future<void> close() async {
    await _engineChanges.cancel();
    return super.close();
  }
}
