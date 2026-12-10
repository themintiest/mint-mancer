import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/image_facts.dart';
import 'package:mintmancer/src/state/image/upscale_state.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/job_queue_state.dart';

/// What happened to files offered to the Image Workspace.
enum ImageOffer {
  /// The image was chosen.
  chosen,

  /// Another image is already chosen: ask the user before replacing it.
  needsReplaceConfirmation,

  /// More than one file: the whole offer is refused.
  tooManyFiles,

  /// A Job is running: the offer is refused until it stops.
  busy,

  /// No files: nothing to do.
  ignored,
}

/// The Image Workspace: choosing an image, the Image Upscaling settings, and
/// running its Job through the App's Job queue.
class UpscaleCubit extends Cubit<UpscaleState> {
  UpscaleCubit(this._queue) : super(const UpscaleState()) {
    _queueChanges = _queue.stream.listen(_onQueueChanged);
  }

  final JobQueueCubit _queue;
  late final StreamSubscription<JobQueueState> _queueChanges;

  /// Applies the rules for files arriving by drop or file picker: exactly one
  /// file is needed, none is taken while a Job runs, and an image already
  /// chosen is replaced only after the user confirms ([replace]).
  ImageOffer offer(List<String> paths) {
    if (paths.isEmpty) return ImageOffer.ignored;
    if (state.phase is UpscaleRunning) return ImageOffer.busy;
    if (paths.length > 1) return ImageOffer.tooManyFiles;
    if (state.image != null) return ImageOffer.needsReplaceConfirmation;
    _choose(paths.single);
    return ImageOffer.chosen;
  }

  /// Replaces the chosen image with [path], once the user has confirmed. The
  /// settings are kept.
  void replace(String path) {
    if (state.phase is UpscaleRunning) return;
    _choose(path);
  }

  void _choose(String path) => emit(
    state.copyWith(
      image: ChosenImage(path, readImageFacts(path)),
      phase: const UpscaleIdle(),
      errorCode: () => null,
    ),
  );

  /// Chooses the Target scale. Locked while a Job runs or its result is shown.
  void setTargetScale(int scale) {
    if (state.phase is! UpscaleIdle || !targetScales.contains(scale)) return;
    emit(state.copyWith(targetScale: scale));
  }

  /// Chooses the output format. Locked while a Job runs or its result is
  /// shown.
  void setOutputFormat(OutputFormat format) {
    if (state.phase is! UpscaleIdle) return;
    emit(state.copyWith(outputFormat: format));
  }

  /// Submits a Job for the chosen image with the current settings.
  void upscale() {
    final image = state.image;
    final facts = image?.facts;
    if (!state.canUpscale || image == null || facts == null) return;
    final id = _queue.submit(
      JobSpec(
        task: imageUpscalingTask,
        inputPath: image.path,
        outputExtension: switch (state.outputFormat) {
          OutputFormat.png => ImageFormat.png.extension,
          OutputFormat.sameAsInput => facts.format.extension,
        },
        params: {
          'target_scale': state.targetScale,
          'output_format': state.outputFormat.protocolValue,
        },
      ),
    );
    final job = _queue.state.job(id);
    if (job == null) return;
    // The queue's changes arrive later, through [_onQueueChanged].
    emit(state.copyWith(phase: UpscaleRunning(job), errorCode: () => null));
  }

  /// Cancels the running Job.
  Future<void> cancel() async {
    if (state.phase case UpscaleRunning(:final job)) {
      await _queue.cancel(job.id);
    }
  }

  /// Leaves the finished result, back to the image and its settings.
  void changeSettings() {
    if (state.phase is! UpscaleFinished) return;
    emit(state.copyWith(phase: const UpscaleIdle()));
  }

  void _onQueueChanged(JobQueueState queue) {
    final phase = state.phase;
    if (phase is! UpscaleRunning) return;
    final job = queue.job(phase.job.id);
    if (job == null) return;
    switch (job.status) {
      case JobQueued() || JobRunning():
        emit(state.copyWith(phase: UpscaleRunning(job)));
      case JobFailed(:final code):
        emit(state.copyWith(phase: const UpscaleIdle(), errorCode: () => code));
      case JobCancelled():
        emit(state.copyWith(phase: const UpscaleIdle()));
      case JobSucceeded():
        emit(state.copyWith(phase: _phaseOf(job)));
    }
  }

  /// The finished phase of a Job that succeeded; null otherwise.
  static UpscalePhase? _phaseOf(Job job) => switch (job.status) {
    JobSucceeded(:final output) => UpscaleFinished(
      output: output,
      elapsed: switch ((job.startedAt, job.finishedAt)) {
        (final start?, final end?) => end.difference(start),
        _ => Duration.zero,
      },
    ),
    _ => null,
  };

  @override
  Future<void> close() async {
    await _queueChanges.cancel();
    return super.close();
  }
}
