import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/image/services/image_facts.dart';
import 'package:mintmancer/src/image/state/upscale_state.dart';
import 'package:mintmancer/src/services/model_choice.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/job_queue_state.dart';

/// What happened to files offered to the Image Workspace.
enum ImageOffer {
  /// The image was chosen.
  chosen,

  /// Another image is already chosen: ask the user before replacing it.
  needsReplaceConfirmation,

  /// A result that hasn't been Exported is shown: ask the user before
  /// discarding it.
  needsDiscardConfirmation,

  /// More than one file: the whole offer is refused.
  tooManyFiles,

  /// A Job is running: the offer is refused until it stops.
  busy,

  /// The result is being Exported: the offer is refused until the copy ends.
  exporting,

  /// No files: nothing to do.
  ignored,
}

/// The Image Workspace: choosing an image, the Image Upscaling settings,
/// running its Job through the App's Job queue, and Exporting or discarding
/// the result.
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
    if (state.phase case UpscaleFinished(exporting: true)) {
      return ImageOffer.exporting;
    }
    if (state.phase case UpscaleFinished(exported: false)) {
      return ImageOffer.needsDiscardConfirmation;
    }
    if (state.image != null) return ImageOffer.needsReplaceConfirmation;
    _choose(paths.single);
    return ImageOffer.chosen;
  }

  /// Replaces the chosen image with [path], once the user has confirmed, and
  /// discards any result. The settings are kept.
  void replace(String path) {
    if (state.phase case UpscaleRunning() || UpscaleFinished(exporting: true)) {
      return;
    }
    final finished = state.phase;
    _choose(path);
    if (finished is UpscaleFinished) _queue.discard(finished.jobId);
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

  /// Forgets that the last Job's Model couldn't be used: Jobs may now run with
  /// another one, or with a repaired one.
  void modelsChanged() {
    if (state.errorCode != modelUnavailableCode) return;
    emit(state.copyWith(errorCode: () => null));
  }

  /// Submits a Job for the chosen image with the current settings.
  void upscale() => _submit();

  /// Submits the same Job as [upscale], but on the CPU, for this Job only.
  void upscaleOnCpu() => _submit(onCpu: true);

  void _submit({bool onCpu = false}) {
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
        onCpu: onCpu,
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

  /// Leaves the finished result, back to the image and its settings, and
  /// discards the result. The user has confirmed, or Exported it.
  void changeSettings() {
    final finished = state.phase;
    if (finished is! UpscaleFinished || finished.exporting) return;
    emit(state.copyWith(phase: const UpscaleIdle()));
    _queue.discard(finished.jobId);
  }

  /// Exports the result to [destination], with the result's extension added
  /// unless the name already ends in it, so the file's name always tells its
  /// format. Returns where the result went; null when there is no result or
  /// an Export is already under way.
  ///
  /// While the copy runs, the result can't be left or Exported again.
  ///
  /// Throws [FileSystemException] if the copy fails.
  Future<String?> export(String destination) async {
    final finished = state.phase;
    final extension = state.resultExtension;
    if (finished is! UpscaleFinished ||
        finished.exporting ||
        extension == null) {
      return null;
    }
    final target = _withExtension(destination, extension);
    final done = Completer<void>();
    _exportDone = done.future;
    emit(state.copyWith(phase: finished.withExporting(true)));
    try {
      await _queue.export(finished.jobId, target);
      return target;
    } finally {
      if (state.phase case final UpscaleFinished shown
          when shown.jobId == finished.jobId) {
        emit(state.copyWith(phase: shown.withExporting(false)));
      }
      _exportDone = null;
      done.complete();
    }
  }

  Future<void>? _exportDone;

  /// Where [export] puts the result for the [chosen] path, and whether that
  /// replaces a file the Save dialog didn't ask about: one whose name only
  /// the added extension makes. Null before a result.
  ({String target, bool replacesUnasked})? exportTarget(String chosen) {
    final extension = state.resultExtension;
    if (extension == null) return null;
    final target = _withExtension(chosen, extension);
    return (
      target: target,
      replacesUnasked: target != chosen && File(target).existsSync(),
    );
  }

  /// Completes once the Export under way, if any, has finished.
  Future<void> exportFinished() => _exportDone ?? Future<void>.value();

  /// [path] ending in [extension], which is added unless the name already
  /// ends in it or a spelling of it (`.jpeg` for `.jpg`), in any case.
  static String _withExtension(String path, String extension) {
    if (extension.isEmpty) return path;
    final name = path.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    final given = dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
    String spelling(String e) => e == 'jpeg' ? 'jpg' : e;
    return spelling(given) == spelling(extension.toLowerCase())
        ? path
        : '$path.$extension';
  }

  void _onQueueChanged(JobQueueState queue) {
    switch (state.phase) {
      case UpscaleRunning(job: Job(:final id)):
        final job = queue.job(id);
        if (job == null) return;
        switch (job.status) {
          case JobQueued() || JobRunning():
            emit(state.copyWith(phase: UpscaleRunning(job)));
          case JobFailed(:final code, :final model):
            emit(
              state.copyWith(
                phase: const UpscaleIdle(),
                errorCode: () => code,
                gpuOutOfMemory:
                    code == outOfMemoryCode && job.device == DeviceKind.gpu,
                downloadedModelFailed:
                    code == modelUnavailableCode &&
                    model != null &&
                    model != defaultModelId,
              ),
            );
          case JobCancelled():
            emit(state.copyWith(phase: const UpscaleIdle()));
          case JobSucceeded(:final output):
            emit(state.copyWith(phase: _finished(job, output)));
        }
      case final UpscaleFinished finished:
        if (queue.job(finished.jobId)?.status
            case JobSucceeded(:final exportedTo)
            when exportedTo != finished.exportedTo) {
          emit(state.copyWith(phase: finished.withExport(exportedTo)));
        }
      case UpscaleIdle():
        return;
    }
  }

  /// The finished phase of [job], which produced [output].
  UpscaleFinished _finished(Job job, JobOutput output) {
    final outputFacts = readImageFacts(output.outputPath);
    final previewFacts = readImageFacts(output.previewPath);
    final outputSize = outputFacts != null
        ? (width: outputFacts.width, height: outputFacts.height)
        : state.resultSize ?? (width: 1, height: 1);
    return UpscaleFinished(
      jobId: job.id,
      output: output,
      elapsed: switch ((job.startedAt, job.finishedAt)) {
        (final start?, final end?) => end.difference(start),
        _ => Duration.zero,
      },
      outputSize: outputSize,
      previewDiffers:
          !output.outputPath.toLowerCase().endsWith('.png') ||
          previewFacts != null &&
              math.max(previewFacts.width, previewFacts.height) <
                  math.max(outputSize.width, outputSize.height),
    );
  }

  @override
  Future<void> close() async {
    await _queueChanges.cancel();
    return super.close();
  }
}
