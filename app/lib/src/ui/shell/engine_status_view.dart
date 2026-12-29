import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/theme/app_colors.dart';
import 'package:mintmancer/src/ui/shell/copy_diagnostics_button.dart';
import 'package:mintmancer/src/ui/shell/device_names.dart';

/// The Engine's handshake outcome and the Device card, at the top of a
/// Workspace's side panel.
class EngineStatusView extends StatelessWidget {
  const EngineStatusView({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<EngineCubit>().state;
    final chosen = context.select((SettingsCubit cubit) => cubit.state.device);
    final onCpuOnce = context.select(
      (JobQueueCubit queue) => queue.state.running?.spec.onCpu ?? false,
    );
    final l10n = AppLocalizations.of(context);
    return switch (state) {
      EngineStarting() ||
      EngineStopping() => _DeviceCard.starting(l10n.engineStarting),
      EngineReady() when onCpuOnce => _DeviceCard.cpuOnce(l10n),
      EngineReady() => _DeviceCard.of(l10n, state.deviceChoice(chosen)),
      // The App shows the reinstall screen instead of any Workspace.
      EngineIncompatible() => _Message(l10n.reinstallTitle),
      EngineFailed(:final plannedRestart) => _Message(
        plannedRestart ? l10n.engineRestartFailed : l10n.engineFailed,
        actions: [
          FilledButton(
            onPressed: context.read<EngineCubit>().retry,
            child: Text(l10n.engineRetry),
          ),
          const CopyDiagnosticsButton(),
        ],
      ),
    };
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.actions = const []});

  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Text(text),
        if (actions.isNotEmpty)
          Wrap(spacing: 8, runSpacing: 8, children: actions),
      ],
    ),
  );
}

/// The Device card: the Device Jobs run on, and why when it isn't a GPU.
/// Its warnings never block a Job.
class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    required this.name,
    required this.dot,
    this.warning = false,
    this.note,
    this.message,
  });

  /// The card for the Device chosen in [choice].
  factory _DeviceCard.of(AppLocalizations l10n, DeviceChoice choice) {
    final device = choice.device;
    if (device == null) {
      return _DeviceCard(
        name: l10n.deviceNoneUsable,
        dot: _Dot.error,
        warning: true,
        message: choice.gpuOffForSession
            ? l10n.deviceNoneAfterGpuCrashes
            : choice.cpuFallback == CpuFallback.runtimeUnavailable
            ? l10n.gpuReasonRuntimeUnavailable
            : null,
      );
    }
    if (choice.gpuOffForSession && !choice.chosenInSettings) {
      return _DeviceCard(
        name: deviceName(l10n, device),
        dot: _Dot.warning,
        warning: true,
        note: choice.settingsChoiceSetAside
            ? l10n.deviceSettingsChoiceSetAside
            : choice.overrideUnavailable
            ? l10n.deviceOverrideUnavailable
            : null,
        message: l10n.cpuWarningGpuOffAfterCrashes,
      );
    }
    final fallback = choice.cpuFallback;
    final passedOver = choice.integratedGpuPassedOver;
    // The CPU, chosen by the App, comes with how slow it is.
    final cpuNote = passedOver
        ? '${l10n.cpuBeforeIntegratedGpu(_settingsLink)} '
              '${l10n.cpuTimeEstimate}'
        : device.kind == DeviceKind.cpu && !choice.chosenInSettings
        ? l10n.cpuSlowNote
        : null;
    final integratedGpuChosen =
        choice.chosenInSettings && device.gpuType == GpuType.integrated;
    return _DeviceCard(
      name: deviceName(l10n, device),
      dot: fallback == null ? _Dot.ready : _Dot.warning,
      warning: fallback != null,
      note: choice.chosenInSettings
          ? l10n.deviceChosenInSettings
          : choice.overrideUnavailable
          ? l10n.deviceOverrideUnavailable
          : null,
      message: integratedGpuChosen
          ? l10n.integratedGpuChosenNote
          : fallback == null
          ? cpuNote
          : '${_reason(l10n, choice, fallback)} $cpuNote',
    );
  }

  /// Why no GPU can run Jobs, in one or two sentences.
  static String _reason(
    AppLocalizations l10n,
    DeviceChoice choice,
    CpuFallback fallback,
  ) => switch (fallback) {
    CpuFallback.noGpu => l10n.gpuReasonNoGpu,
    CpuFallback.noVulkanDriver => l10n.gpuReasonNoVulkanDriver,
    CpuFallback.detectionFailed => l10n.gpuReasonDetectionFailed,
    CpuFallback.runtimeUnavailable => l10n.gpuReasonRuntimeUnavailable,
    CpuFallback.noFp16 => l10n.gpuReasonNoFp16,
    CpuFallback.noCuda => l10n.gpuReasonNoCuda,
    CpuFallback.driverTooOld => l10n.gpuReasonDriverTooOld(
      choice.driverFound!,
      choice.driverRequired!,
    ),
    CpuFallback.noModel => l10n.gpuReasonNoModel,
    CpuFallback.unknown => l10n.gpuReasonUnknown,
  };

  /// The card while a Job the user sent to the CPU, for that Job only, runs.
  _DeviceCard.cpuOnce(AppLocalizations l10n)
    : name = l10n.deviceCpuName,
      dot = _Dot.ready,
      warning = false,
      note = l10n.deviceForThisImageOnly,
      message = null;

  /// The card while the Engine starts.
  const _DeviceCard.starting(this.name)
    : dot = _Dot.spinner,
      warning = false,
      note = null,
      message = null;

  final String name;
  final _Dot dot;
  final bool warning;
  final String? note;

  /// The text below the name. Each [_settingsLink] in it is shown as a link to
  /// the Settings page.
  final String? message;

  /// Stands for a link to Settings in [message].
  static const _settingsLink = '\u{E000}';

  /// [message] with its links.
  static List<InlineSpan> _withLinks(
    BuildContext context,
    String message,
    TextStyle? style,
  ) {
    final parts = message.split(_settingsLink);
    return [
      TextSpan(text: parts.first),
      for (final part in parts.skip(1)) ...[
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: SelectionContainer.disabled(
            child: InkWell(
              onTap: context.read<NavigationCubit>().showSettings,
              child: Text(
                AppLocalizations.of(context).navSettings,
                style: style?.copyWith(
                  decoration: TextDecoration.underline,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        TextSpan(text: part),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final appColors = AppColors.of(context);
    final textTheme = Theme.of(context).textTheme;
    final foreground = warning
        ? appColors.onWarningContainer
        : colors.onSurface;
    final secondary = warning
        ? appColors.onWarningContainer
        : colors.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: DecoratedBox(
        key: const ValueKey('device-card'),
        decoration: BoxDecoration(
          color: warning ? appColors.warningContainer : colors.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foreground),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 4,
              children: [
                Text(
                  l10n.deviceCardHeading,
                  style: textTheme.labelMedium?.copyWith(color: secondary),
                ),
                Row(
                  spacing: 8,
                  children: [
                    switch (dot) {
                      _Dot.spinner => const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      _ => DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: switch (dot) {
                            _Dot.ready => appColors.success,
                            _Dot.warning => appColors.warning,
                            _ => colors.error,
                          },
                        ),
                        child: const SizedBox.square(dimension: 8),
                      ),
                    },
                    Expanded(
                      child: Text(
                        name,
                        style: textTheme.bodyMedium?.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (note case final note?)
                  Text(
                    note,
                    style: textTheme.bodySmall?.copyWith(color: secondary),
                  ),
                if (message case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text.rich(
                      TextSpan(
                        children: _withLinks(
                          context,
                          message,
                          textTheme.bodySmall?.copyWith(color: foreground),
                        ),
                      ),
                      style: textTheme.bodySmall?.copyWith(color: foreground),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _Dot { spinner, ready, warning, error }
