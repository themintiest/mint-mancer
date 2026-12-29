import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/image/state/upscale_cubit.dart';
import 'package:mintmancer/src/image/state/upscale_state.dart';
import 'package:mintmancer/src/image/ui/file_names.dart';
import 'package:mintmancer/src/image/ui/job_footer.dart';
import 'package:mintmancer/src/ui/shell/engine_status_view.dart';
import 'package:mintmancer/src/ui/shell/model_setting.dart';

/// The Image Workspace's side panel: the Device card pinned at the top, the
/// file and the settings in the middle, which scrolls, and the cards and the
/// main action pinned at the bottom. Its layout is the same in every state.
class SidePanel extends StatelessWidget {
  const SidePanel({super.key});

  /// The most of the panel's height that each pinned part takes. A pinned
  /// part scrolls on its own only in a window too short for it, so the
  /// settings in the middle always keep some room. The footer, with the
  /// actions, gets the larger share.
  static const _deviceShare = 0.3;
  static const _footerShare = 0.5;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // A Material, so the format choices' ink shows on the panel.
    return Material(
      color: colors.surface,
      shape: Border(left: BorderSide(color: colors.outlineVariant)),
      child: LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * _deviceShare,
              ),
              // Repainted apart from the rest of the panel.
              child: const SingleChildScrollView(
                child: RepaintBoundary(child: EngineStatusView()),
              ),
            ),
            Divider(color: colors.outlineVariant, height: 1),
            const Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [
                    _FileInfo(),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [_ModelSetting(), _TargetScale()],
                    ),
                    _OutputFormat(),
                  ],
                ),
              ),
            ),
            Divider(color: colors.outlineVariant, height: 1),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * _footerShare,
              ),
              child: const SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: JobFooter(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FileInfo extends StatelessWidget {
  const _FileInfo();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final state = context.watch<UpscaleCubit>().state;
    final image = state.image;
    if (image == null) {
      return Text(
        l10n.noImageChosen,
        style: TextStyle(color: colors.onSurfaceVariant),
      );
    }
    final facts = image.facts;
    final result = state.resultSize;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: [
        Text(fileNameOf(image.path), style: textTheme.titleSmall),
        if (facts != null)
          Text(
            l10n.imageSize(facts.width, facts.height),
            style: textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        if (result != null) ...[
          const SizedBox(height: 10),
          _Label(l10n.resultSizeLabel),
          Text(
            l10n.imageSize(result.width, result.height),
            style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ],
    );
  }
}

class _ModelSetting extends StatelessWidget {
  const _ModelSetting();

  @override
  Widget build(BuildContext context) => ModelSetting(
    task: imageUpscalingTask,
    enabled: context.select(
      (UpscaleCubit cubit) => cubit.state.phase is UpscaleIdle,
    ),
  );
}

class _TargetScale extends StatelessWidget {
  const _TargetScale();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = context.watch<UpscaleCubit>().state;
    final locked = state.phase is! UpscaleIdle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        _Label(l10n.targetScaleLabel),
        SelectionContainer.disabled(
          child: SegmentedButton<int>(
            key: const ValueKey('target-scale'),
            showSelectedIcon: false,
            segments: [
              for (final scale in targetScales)
                ButtonSegment(
                  value: scale,
                  label: Text(l10n.targetScaleOption(scale)),
                ),
            ],
            selected: {state.targetScale},
            onSelectionChanged: locked
                ? null
                : (selected) => context.read<UpscaleCubit>().setTargetScale(
                    selected.single,
                  ),
          ),
        ),
      ],
    );
  }
}

class _OutputFormat extends StatelessWidget {
  const _OutputFormat();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = context.watch<UpscaleCubit>().state;
    final locked = state.phase is! UpscaleIdle;
    final format = state.image?.facts?.format;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Label(l10n.outputFormatLabel),
        SelectionContainer.disabled(
          child: RadioGroup<OutputFormat>(
            groupValue: state.outputFormat,
            onChanged: (value) {
              if (value != null) {
                context.read<UpscaleCubit>().setOutputFormat(value);
              }
            },
            child: Column(
              children: [
                _FormatChoice(
                  value: OutputFormat.png,
                  title: l10n.outputFormatPng,
                  hint: l10n.outputFormatPngHint,
                  enabled: !locked,
                ),
                _FormatChoice(
                  value: OutputFormat.sameAsInput,
                  title: l10n.outputFormatSame,
                  hint: format == null
                      ? l10n.outputFormatSameHintNoImage
                      : l10n.outputFormatSameHint(_formatName(l10n, format)),
                  enabled: !locked,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _formatName(AppLocalizations l10n, ImageFormat format) =>
      switch (format) {
        ImageFormat.png => l10n.imageFormatPng,
        ImageFormat.jpeg => l10n.imageFormatJpeg,
        ImageFormat.webp => l10n.imageFormatWebp,
      };
}

class _FormatChoice extends StatelessWidget {
  const _FormatChoice({
    required this.value,
    required this.title,
    required this.hint,
    required this.enabled,
  });

  final OutputFormat value;
  final String title;
  final String hint;
  final bool enabled;

  @override
  Widget build(BuildContext context) => RadioListTile<OutputFormat>(
    value: value,
    enabled: enabled,
    contentPadding: EdgeInsets.zero,
    visualDensity: VisualDensity.compact,
    title: Text(title),
    subtitle: Text(hint),
  );
}

/// A small heading above a part of the panel.
class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.labelMedium
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
  );
}
