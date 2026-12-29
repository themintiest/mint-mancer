import 'dart:math' as math;

import 'package:mintmancer/src/image/services/image_facts.dart';
import 'package:mintmancer/src/state/job_queue_state.dart';

export 'package:mintmancer/src/image/services/image_facts.dart'
    show ImageFacts, ImageFormat;
export 'package:mintmancer/src/state/job_queue_state.dart'
    show JobOutput, engineCrashedCode;

/// The Task id of Image Upscaling.
const imageUpscalingTask = 'image_upscaling';

/// The Target scales the user can choose.
const targetScales = [2, 3, 4];

/// The Target scale chosen until the user picks another.
const defaultTargetScale = 4;

/// The error code for an input that can't be read as an image.
const unsupportedInputCode = 'unsupported_input';

/// The error code for a Job whose Model the Engine can't use.
const modelUnavailableCode = 'model_unavailable';

/// The error code for a Job whose Device ran out of memory.
const outOfMemoryCode = 'out_of_memory';

/// The error code for a Job that ran out of the PC's RAM, which it needs on
/// every Device.
const outOfRamCode = 'out_of_ram';

/// The largest output side, in pixels, the App lets a Job produce.
const maxOutputSide = 16384;

/// The largest side of a WebP image, in pixels: the format holds no more.
const maxWebpSide = 16383;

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

/// The image chosen for the next Job.
class ChosenImage {
  const ChosenImage(this.path, this.facts);

  final String path;

  /// Its format and size, or null when its header can't be read: the App
  /// can't open it.
  final ImageFacts? facts;
}

/// The outcome of checking the output size against [maxOutputSide] and
/// [maxWebpSide].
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

/// The output is within [maxOutputSide], but over [maxWebpSide], and it would
/// be written as WebP. As PNG it fits.
final class SizeTooLargeForWebp extends SizeCheck {
  const SizeTooLargeForWebp({required this.width, required this.height});

  /// The output's size.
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

/// The Job finished: its result is shown until the user moves on, which
/// discards it.
final class UpscaleFinished extends UpscalePhase {
  const UpscaleFinished({
    required this.jobId,
    required this.output,
    required this.elapsed,
    required this.outputSize,
    required this.previewDiffers,
    this.exportedTo,
    this.exporting = false,
  });

  final String jobId;
  final JobOutput output;

  /// How long the Job ran.
  final Duration elapsed;

  /// The output's size in pixels.
  final ({int width, int height}) outputSize;

  /// Whether the Preview copy shows less than the output does, so that the
  /// output itself is shown from 100% zoom: it is smaller, or it is a
  /// lossless PNG of an output in a lossy format, which would hide the
  /// output's compression.
  final bool previewDiffers;

  /// Where the result was last Exported to; null while it hasn't been.
  final String? exportedTo;

  bool get exported => exportedTo != null;

  /// Whether an Export's copy is under way.
  final bool exporting;

  UpscaleFinished withExport(String? exportedTo) =>
      _copy(exportedTo: exportedTo, exporting: exporting);

  UpscaleFinished withExporting(bool exporting) =>
      _copy(exportedTo: exportedTo, exporting: exporting);

  UpscaleFinished _copy({String? exportedTo, required bool exporting}) =>
      UpscaleFinished(
        jobId: jobId,
        output: output,
        elapsed: elapsed,
        outputSize: outputSize,
        previewDiffers: previewDiffers,
        exportedTo: exportedTo,
        exporting: exporting,
      );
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
    this.gpuOutOfMemory = false,
    this.downloadedModelFailed = false,
  });

  final ChosenImage? image;
  final int targetScale;
  final OutputFormat outputFormat;
  final UpscalePhase phase;

  /// Why the last Job failed, while the user hasn't moved on: an error code
  /// from the protocol schema, [engineCrashedCode], or one this App doesn't
  /// know. Null when there is nothing to report.
  final String? errorCode;

  /// Whether [errorCode] says that a Job ran out of memory on a GPU, so that
  /// the CPU may still manage it.
  final bool gpuOutOfMemory;

  /// Whether [errorCode] says that the Engine couldn't use a Model that the
  /// user downloaded: reinstalling the App wouldn't repair it.
  final bool downloadedModelFailed;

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
    final longSide = math.max(facts.width, facts.height);
    bool fits(int scale) => longSide * scale <= maxOutputSide;
    if (fits(targetScale)) {
      final asWebp =
          outputFormat == OutputFormat.sameAsInput &&
          facts.format == ImageFormat.webp;
      return asWebp && longSide * targetScale > maxWebpSide
          ? SizeTooLargeForWebp(
              width: facts.width * targetScale,
              height: facts.height * targetScale,
            )
          : const SizeFits();
    }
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

  /// The folder of the chosen image, where Export starts; null without one.
  String? get exportFolder {
    final path = image?.path;
    if (path == null) return null;
    final end = path.lastIndexOf(RegExp(r'[\\/]'));
    if (end < 0) return null;
    final folder = path.substring(0, end);
    // The root of a drive keeps its separator: `D:` alone is the current
    // folder on drive D.
    return folder.endsWith(':') ? path.substring(0, end + 1) : folder;
  }

  /// The file name Export suggests for the result:
  /// `<original name>_x<Target scale>.<extension>`. Null before a result.
  String? get exportName {
    final path = image?.path;
    if (path == null || phase is! UpscaleFinished) return null;
    return '${_stem(_fileName(path))}_x$targetScale.$resultExtension';
  }

  /// The extension of the result's file, which names its format. Null before
  /// a result.
  String? get resultExtension => switch (phase) {
    UpscaleFinished(:final output) => _extension(_fileName(output.outputPath)),
    _ => null,
  };

  static String _fileName(String path) => path.split(RegExp(r'[\\/]')).last;

  static String _stem(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }

  static String _extension(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? '' : name.substring(dot + 1);
  }

  /// Whether the settings allow an Upscale now, as far as this Workspace can
  /// tell; the Engine must also be ready.
  bool get canUpscale =>
      phase is UpscaleIdle && image?.facts != null && sizeCheck is SizeFits;

  /// A copy with the given changes. A new [errorCode] replaces
  /// [gpuOutOfMemory] and [downloadedModelFailed] too.
  UpscaleState copyWith({
    ChosenImage? image,
    int? targetScale,
    OutputFormat? outputFormat,
    UpscalePhase? phase,
    String? Function()? errorCode,
    bool gpuOutOfMemory = false,
    bool downloadedModelFailed = false,
  }) => UpscaleState(
    image: image ?? this.image,
    targetScale: targetScale ?? this.targetScale,
    outputFormat: outputFormat ?? this.outputFormat,
    phase: phase ?? this.phase,
    errorCode: errorCode == null ? this.errorCode : errorCode(),
    gpuOutOfMemory: errorCode == null ? this.gpuOutOfMemory : gpuOutOfMemory,
    downloadedModelFailed: errorCode == null
        ? this.downloadedModelFailed
        : downloadedModelFailed,
  );
}
