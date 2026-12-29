import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/image/state/upscale_cubit.dart';
import 'package:mintmancer/src/image/state/upscale_state.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/theme/app_theme.dart';
import 'package:mintmancer/src/image/ui/discard_dialog.dart';
import 'package:mintmancer/src/image/ui/result_export.dart';
import 'package:mintmancer/src/ui/shell/choose_image.dart';
import 'package:mintmancer/src/ui/shell/copy_diagnostics_button.dart';

/// The pinned bottom of the side panel: the size and error cards above
/// Upscale; the progress and Cancel while a Job runs; the outcome once it has
/// finished.
class JobFooter extends StatelessWidget {
  const JobFooter({super.key});

  @override
  Widget build(BuildContext context) {
    final phase = context.select((UpscaleCubit cubit) => cubit.state.phase);
    return switch (phase) {
      UpscaleRunning() => _Progress(phase),
      UpscaleFinished() => _Finished(phase),
      UpscaleIdle() => const _Ready(),
    };
  }
}

class _Ready extends StatelessWidget {
  const _Ready();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final state = context.watch<UpscaleCubit>().state;
    final engine = context.watch<EngineCubit>().state;
    final upscale = context.read<UpscaleCubit>();
    final device = context.select((SettingsCubit cubit) => cubit.state.device);
    final canStart = state.canUpscale && engine.canRunJobs(device);
    final choice = engine is EngineReady ? engine.deviceChoice(device) : null;
    final noModel =
        engine is EngineReady &&
        engine.modelChoice(null, choice?.device).model == null;
    // Other Devices may still run one.
    final noModelForChosenDevice =
        noModel &&
        choice!.chosenInSettings &&
        engine.models.any((model) => model.usable);
    final repairsModel =
        state.modelFailed && context.read<PackageCatalogCubit>().enabled;
    final hint = state.image == null
        ? l10n.upscaleHintNoImage
        : engine is EngineStarting || engine is EngineStopping
        ? l10n.upscaleHintStarting
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (noModel)
          _NoticeCard(
            key: const ValueKey('no-model-card'),
            kind: _NoticeKind.warning,
            message: noModelForChosenDevice
                ? l10n.noModelForDeviceNotice
                : l10n.noModelNotice,
            action: noModelForChosenDevice
                ? l10n.openSettingsAction
                : l10n.copyDiagnostics,
            onAction: noModelForChosenDevice
                ? context.read<NavigationCubit>().showSettings
                : () => copyDiagnostics(context),
          ),
        ...switch (state.sizeCheck) {
          SizeFits() => const <Widget>[],
          SizeTooLargeForScale(
            :final scale,
            :final width,
            :final height,
            :final largestFittingScale,
          ) =>
            [
              _NoticeCard(
                key: const ValueKey('size-card'),
                kind: _NoticeKind.warning,
                message: l10n.sizeTooLargeForScale(scale, width, height),
                action: l10n.useScale(largestFittingScale),
                onAction: () => upscale.setTargetScale(largestFittingScale),
              ),
            ],
          SizeTooLargeForWebp(:final width, :final height) => [
            _NoticeCard(
              key: const ValueKey('size-card'),
              kind: _NoticeKind.warning,
              message: l10n.sizeTooLargeForWebp(width, height),
              action: l10n.saveAsPng,
              onAction: () => upscale.setOutputFormat(OutputFormat.png),
            ),
          ],
          SizeTooLarge(:final width, :final height) => [
            _NoticeCard(
              key: const ValueKey('size-card'),
              kind: _NoticeKind.error,
              message: l10n.imageTooLarge(width, height),
              action: l10n.chooseAnotherImage,
              onAction: () => chooseImage(context),
            ),
          ],
        },
        if (state.shownError case final code?)
          _NoticeCard(
            key: const ValueKey('error-card'),
            kind: _NoticeKind.error,
            message: switch (code) {
              outOfMemoryCode || outOfRamCode => l10n.errorOutOfMemory,
              unsupportedInputCode => l10n.errorUnsupportedInput,
              modelUnavailableCode when repairsModel => l10n.errorModelDamaged,
              modelUnavailableCode => l10n.errorModelUnavailable,
              engineCrashedCode => l10n.errorEngineCrashed,
              // `internal`, and any code from a newer Engine.
              _ => l10n.errorGeneric,
            },
            action: code == unsupportedInputCode
                ? l10n.chooseAnotherImage
                : repairsModel
                ? l10n.openModelsAction
                : l10n.tryAgain,
            onAction: code == unsupportedInputCode
                ? () => chooseImage(context)
                : repairsModel
                ? context.read<NavigationCubit>().showModels
                : canStart
                ? upscale.upscale
                : null,
            alternative:
                state.gpuOutOfMemory &&
                    engine is EngineReady &&
                    engine.modelChoice(null, engine.usableCpu).model != null &&
                    engine.usableCpu != null
                ? (
                    note: l10n.cpuTimeEstimate,
                    action: l10n.useCpuAction,
                    onAction: canStart ? upscale.upscaleOnCpu : null,
                  )
                : null,
          ),
        FilledButton(
          onPressed: canStart ? upscale.upscale : null,
          child: Text(l10n.upscaleAction),
        ),
        if (hint != null)
          Text(
            hint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.running);

  final UpscaleRunning running;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final remaining = running.remaining(clock.now());
    final strong = textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Row(
          children: [
            Expanded(child: Text(l10n.upscaling, style: strong)),
            Text(
              l10n.progressPercent((running.fraction * 100).floor()),
              style: strong?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        LinearProgressIndicator(
          value: running.fraction,
          borderRadius: BorderRadius.circular(4),
        ),
        Text(
          remaining == null
              ? l10n.timeLeftEstimating
              : remaining < const Duration(seconds: 60)
              ? l10n.timeLeftSeconds(_seconds(remaining))
              : l10n.timeLeftMinutes(_roundedMinutes(remaining)),
          style: textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        OutlinedButton(
          onPressed: running.cancelling
              ? null
              : context.read<UpscaleCubit>().cancel,
          child: Text(l10n.cancelAction),
        ),
      ],
    );
  }
}

class _Finished extends StatelessWidget {
  const _Finished(this.finished);

  final UpscaleFinished finished;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final success = AppColors.of(context).success;
    final elapsed = finished.elapsed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Row(
          spacing: 4,
          children: [
            Expanded(
              child: Text(
                elapsed < const Duration(seconds: 60)
                    ? l10n.doneInSeconds(_seconds(elapsed))
                    : l10n.doneInMinutes(_roundedMinutes(elapsed)),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (finished.exported) ...[
              Icon(Icons.check, size: 16, color: success),
              Text(
                l10n.exported,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: success, fontWeight: FontWeight.w600),
              ),
            ],
          ],
        ),
        FilledButton(
          onPressed: finished.exporting ? null : () => exportResult(context),
          child: Text(l10n.exportAction),
        ),
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: finished.exporting
                    ? null
                    : () => chooseImage(context),
                child: Text(l10n.newImageAction),
              ),
            ),
            Expanded(
              child: TextButton(
                onPressed: finished.exporting
                    ? null
                    : () => changeSettings(context),
                child: Text(l10n.changeSettings),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// [duration] in whole seconds, rounded, and at least 1.
int _seconds(Duration duration) {
  final seconds = (duration.inMilliseconds / 1000).round();
  return seconds < 1 ? 1 : seconds;
}

/// [duration] in whole minutes, rounded.
int _roundedMinutes(Duration duration) =>
    (duration.inMilliseconds / 60000).round();

enum _NoticeKind { warning, error }

/// A card in the footer with a message and one action, and sometimes an
/// alternative to it.
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    super.key,
    required this.kind,
    required this.message,
    required this.action,
    required this.onAction,
    this.alternative,
  });

  final _NoticeKind kind;
  final String message;
  final String action;

  /// Null disables the action.
  final VoidCallback? onAction;

  /// Another action, and what to know before choosing it.
  final ({String note, String action, VoidCallback? onAction})? alternative;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = AppColors.of(context);
    final (background, foreground) = switch (kind) {
      _NoticeKind.warning => (
        appColors.warningContainer,
        appColors.onWarningContainer,
      ),
      _NoticeKind.error => (colors.errorContainer, colors.onErrorContainer),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(message, style: TextStyle(color: foreground)),
            if (alternative case final alternative?)
              Text(alternative.note, style: TextStyle(color: foreground)),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                children: [
                  if (alternative case final alternative?)
                    TextButton(
                      style: TextButton.styleFrom(foregroundColor: foreground),
                      onPressed: alternative.onAction,
                      child: Text(alternative.action),
                    ),
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: foreground),
                    onPressed: onAction,
                    child: Text(action),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
