import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/image_facts.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';

export 'package:mintmancer/src/services/image_facts.dart'
    show ImageFacts, ImageFormat;
export 'package:mintmancer/src/state/job_queue_cubit.dart'
    show JobOutput, engineCrashedCode;

/// The Task id of Image Upscaling.
const imageUpscalingTask = 'image_upscaling';

/// The Target scales the user can choose.
const targetScales = [2, 3, 4];

/// The Target scale chosen until the user picks another.
const defaultTargetScale = 4;

/// The error code for an input that can't be read as an image.
const unsupportedInputCode = 'unsupported_input';

/// The largest output side, in pixels, the App lets a Job produce.
const maxOutputSide = 16384;

/// The format of the upscaled image.
enum OutputFormat {
  /// PNG, whatever the input's format.
  png('png'),

  /// The input's format.
  sameAsInput('same_as_input');

  const OutputFormat(this.protocolValue);

  /// The value of `output_format` in the protocol.
  final String protocolValue;
}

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

/// The image chosen for the next Job.
class ChosenImage {
  const ChosenImage(this.path, this.facts);

  final String path;

  /// Its format and size, or null when its header can't be read: the App
  /// can't open it.
  final ImageFacts? facts;
}

/// The outcome of checking the output size against [maxOutputSide].
sealed class SizeCheck {
  const SizeCheck();
}

/// The output fits, or there is nothing to check yet.
final class SizeFits extends SizeCheck {
  const SizeFits();
}

/// The output at the chosen Target scale would be too large, but
/// [largestFittingScale] fits.
final class SizeTooLargeForScale extends SizeCheck {
  const SizeTooLargeForScale({
    required this.scale,
    required this.width,
    required this.height,
    required this.largestFittingScale,
  });

  final int scale;

  /// The output size at [scale].
  final int width;
  final int height;
  final int largestFittingScale;
}

/// Even the smallest Target scale gives an output that is too large.
final class SizeTooLarge extends SizeCheck {
  const SizeTooLarge({required this.width, required this.height});

  /// The input's size.
  final int width;
  final int height;
}

/// Where the Workspace's Job is.
sealed class UpscalePhase {
  const UpscalePhase();
}

/// No Job is running: the settings can change.
final class UpscaleIdle extends UpscalePhase {
  const UpscaleIdle();
}

/// A Job is queued or running.
final class UpscaleRunning extends UpscalePhase {
  const UpscaleRunning(this.job);

  final Job job;

  /// The share of the Job that is done, from 0 to 1.
  double get fraction => switch (job.status) {
    JobRunning(:final fraction) => fraction,
    _ => 0,
  };

  /// Whether the user asked to cancel and the Job hasn't stopped yet.
  bool get cancelling => switch (job.status) {
    JobRunning(:final cancelling) => cancelling,
    _ => false,
  };

  /// About how long the Job still needs at [now], from how fast it has gone so
  /// far; null until it has gone far enough to tell.
  Duration? remaining(DateTime now) {
    final startedAt = job.startedAt;
    final done = fraction;
    if (startedAt == null || done < 0.05) return null;
    final elapsed = now.difference(startedAt);
    if (elapsed < const Duration(seconds: 2)) return null;
    return elapsed * ((1 - done) / done);
  }
}

/// The Job finished.
final class UpscaleFinished extends UpscalePhase {
  const UpscaleFinished({required this.output, required this.elapsed});

  final JobOutput output;

  /// How long the Job ran.
  final Duration elapsed;
}

/// The Image Workspace's state: the chosen image, the Image Upscaling
/// settings, and the Job.
class UpscaleState {
  const UpscaleState({
    this.image,
    this.targetScale = defaultTargetScale,
    this.outputFormat = OutputFormat.png,
    this.phase = const UpscaleIdle(),
    this.errorCode,
  });

  final ChosenImage? image;
  final int targetScale;
  final OutputFormat outputFormat;
  final UpscalePhase phase;

  /// Why the last Job failed, while the user hasn't moved on: an error code
  /// from the protocol schema, [engineCrashedCode], or one this App doesn't
  /// know. Null when there is nothing to report.
  final String? errorCode;

  /// The output size at the Target scale, or null without a readable image.
  ({int width, int height})? get resultSize => switch (image?.facts) {
    final facts? => (
      width: facts.width * targetScale,
      height: facts.height * targetScale,
    ),
    null => null,
  };

  /// The live size check for the image and the Target scale.
  SizeCheck get sizeCheck {
    final facts = image?.facts;
    if (facts == null) return const SizeFits();
    bool fits(int scale) =>
        math.max(facts.width, facts.height) * scale <= maxOutputSide;
    if (fits(targetScale)) return const SizeFits();
    final smaller = targetScales.reversed.where(fits).firstOrNull;
    if (smaller == null) {
      return SizeTooLarge(width: facts.width, height: facts.height);
    }
    return SizeTooLargeForScale(
      scale: targetScale,
      width: facts.width * targetScale,
      height: facts.height * targetScale,
      largestFittingScale: smaller,
    );
  }

  /// The error to show: why the last Job failed, or `unsupported_input` when
  /// the App can't read the chosen image's header, so no Job could run.
  String? get shownError =>
      errorCode ??
      (image != null && image!.facts == null ? unsupportedInputCode : null);

  /// Whether the settings allow an Upscale now, as far as this Workspace can
  /// tell; the Engine must also be ready.
  bool get canUpscale =>
      phase is UpscaleIdle && image?.facts != null && sizeCheck is SizeFits;

  UpscaleState _copyWith({
    ChosenImage? image,
    int? targetScale,
    OutputFormat? outputFormat,
    UpscalePhase? phase,
    String? Function()? errorCode,
  }) => UpscaleState(
    image: image ?? this.image,
    targetScale: targetScale ?? this.targetScale,
    outputFormat: outputFormat ?? this.outputFormat,
    phase: phase ?? this.phase,
    errorCode: errorCode == null ? this.errorCode : errorCode(),
  );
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
    state._copyWith(
      image: ChosenImage(path, readImageFacts(path)),
      phase: const UpscaleIdle(),
      errorCode: () => null,
    ),
  );

  /// Chooses the Target scale. Locked while a Job runs or its result is shown.
  void setTargetScale(int scale) {
    if (state.phase is! UpscaleIdle || !targetScales.contains(scale)) return;
    emit(state._copyWith(targetScale: scale));
  }

  /// Chooses the output format. Locked while a Job runs or its result is
  /// shown.
  void setOutputFormat(OutputFormat format) {
    if (state.phase is! UpscaleIdle) return;
    emit(state._copyWith(outputFormat: format));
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
    emit(state._copyWith(phase: UpscaleRunning(job), errorCode: () => null));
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
    emit(state._copyWith(phase: const UpscaleIdle()));
  }

  void _onQueueChanged(JobQueueState queue) {
    final phase = state.phase;
    if (phase is! UpscaleRunning) return;
    final job = queue.job(phase.job.id);
    if (job == null) return;
    switch (job.status) {
      case JobQueued() || JobRunning():
        emit(state._copyWith(phase: UpscaleRunning(job)));
      case JobFailed(:final code):
        emit(
          state._copyWith(phase: const UpscaleIdle(), errorCode: () => code),
        );
      case JobCancelled():
        emit(state._copyWith(phase: const UpscaleIdle()));
      case JobSucceeded():
        emit(state._copyWith(phase: _phaseOf(job)));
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
