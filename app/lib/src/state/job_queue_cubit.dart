import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';
import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/working_folder.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/job_queue_state.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

/// The App's Job queue. Workspaces submit Jobs; the queue hands them to the
/// Engine one at a time, in order, as soon as [EngineCubit] shows it ready,
/// and runs and cancels them through [EngineSupervisor].
///
/// The queue chooses the Model and the Device for each Job when it starts,
/// both as chosen in [SettingsCubit]'s settings when they are usable, and the
/// Model among those that run on the Device. A Job
/// that asks for the CPU ([JobSpec.onCpu]) gets it.
///
/// It owns the working folder: a finished Job's output stays there until the
/// Workspace discards it, after Exporting it or not.
class JobQueueCubit extends Cubit<JobQueueState> {
  JobQueueCubit(
    this._engine,
    this._supervisor,
    this._workingFolder,
    this._settings,
  ) : super(const JobQueueState()) {
    _engineChanges = _engine.stream.listen((_) => _runNext());
  }

  final EngineCubit _engine;
  final EngineSupervisor _supervisor;
  final WorkingFolder _workingFolder;
  final SettingsCubit _settings;
  late final StreamSubscription<EngineState> _engineChanges;

  /// Makes Job ids unique across App sessions, so a new Job's output never
  /// lands on an old one's.
  final _session = clock.now().microsecondsSinceEpoch;
  var _count = 0;

  /// Deletes whatever earlier sessions left in the working folder.
  void removeLeftovers() => _workingFolder.removeLeftovers();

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
        _update(id, (job) => job.withStatus(const JobCancelled()));
      case JobRunning(:final done, :final total, cancelling: false):
        _update(
          id,
          (job) => job.withStatus(
            JobRunning(done: done, total: total, cancelling: true),
          ),
        );
        await _supervisor.cancelJob(id);
      default:
        return;
    }
  }

  /// Copies the output of the finished Job [id] to [destination].
  ///
  /// Throws [FileSystemException] if it can't, or if [id] isn't a Job that
  /// succeeded.
  Future<void> export(String id, String destination) async {
    final status = state.job(id)?.status;
    if (status is! JobSucceeded) {
      // Never report an Export that wrote nothing.
      throw FileSystemException('No result to Export', destination);
    }
    final output = status.output;
    await _workingFolder.export(output, destination);
    _update(
      id,
      (job) => job.withStatus(JobSucceeded(output, exportedTo: destination)),
    );
  }

  /// Deletes the output of the finished Job [id] from the working folder, and
  /// drops the Job.
  void discard(String id) {
    if (state.job(id)?.status is JobSucceeded) {
      _workingFolder.discard(id);
      emit(JobQueueState([...state.jobs.where((job) => job.id != id)]));
    }
  }

  /// Deletes every output of this App in the working folder, as the App
  /// closes.
  void discardAll() {
    _workingFolder.release();
    if (isClosed) return;
    emit(JobQueueState([...state.jobs.where((job) => job.active)]));
  }

  void _runNext() {
    if (isClosed || state.running != null) return;
    final next = state.jobs.where((job) => job.status is JobQueued).firstOrNull;
    final engine = _engine.state;
    if (next == null || engine is! EngineReady) return;
    unawaited(_run(next, engine));
  }

  Future<void> _run(Job job, EngineReady engine) async {
    final device = job.spec.onCpu
        ? engine.usableCpu
        : engine.deviceChoice(_settings.state.device).device;
    _update(
      job.id,
      (job) => job.withStatus(
        const JobRunning(),
        device: device?.kind,
        startedAt: clock.now(),
      ),
    );
    final model = engine
        .modelChoice(_settings.state.models[job.spec.task], device)
        .model;
    final JobOutcome outcome;
    try {
      outcome = model == null || device == null
          // The last usable Model can go away while the Job is queued.
          ? JobOutcomeFailed(model == null ? 'model_unavailable' : 'internal')
          : await _supervisor.runJob(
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
                    ? job.withStatus(
                        JobRunning(
                          done: done,
                          total: total,
                          cancelling: status.cancelling,
                        ),
                      )
                    : job;
              }),
            );
    } on EngineNotReadyException {
      // The Engine stopped between the queue's look at it and the Job: the
      // Job waits for the next Engine, which runs it once it is ready.
      _update(job.id, (job) => job.withStatus(const JobQueued()));
      return;
    } on FileSystemException {
      _finish(job.id, const JobFailed('internal'));
      return;
    }
    _finish(job.id, switch (outcome) {
      JobOutcomeDone(:final output) => JobSucceeded(output),
      JobOutcomeFailed(:final code) => JobFailed(code, model: model?.id),
      JobOutcomeCancelled() => const JobCancelled(),
      JobOutcomeEngineStopped() => const JobFailed(engineCrashedCode),
    }, engineExited: outcome.exited);
  }

  /// Ends the Job [id] with [status], and runs the next one.
  void _finish(String id, JobStatus status, {Future<void>? engineExited}) {
    // The Engine removes what it wrote when it stops a Job itself, but not
    // when it stops partway. Its process has usually exited by now; if not,
    // it may still write them, so they are deleted again once it has. The
    // Job doesn't wait for that, which may never happen.
    if (status is! JobSucceeded) {
      _workingFolder.discard(id);
      unawaited(
        engineExited?.then(
          (_) => _workingFolder.discard(id),
          onError: (Object _) {},
        ),
      );
    }
    if (isClosed) return;
    _update(id, (job) => job.withStatus(status, finishedAt: clock.now()));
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
