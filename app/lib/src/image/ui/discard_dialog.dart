import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/image/state/upscale_cubit.dart';
import 'package:mintmancer/src/image/state/upscale_state.dart';
import 'package:mintmancer/src/image/ui/result_export.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';

enum _Choice { export, discard }

/// Asks before the result, which hasn't been Exported, is deleted: with
/// [closing], because the window is closing. **Export…** Exports first.
///
/// Completes with whether to go on: after **Discard**, or once the result is
/// Exported. Cancel, or an Export that didn't happen, keeps the result.
Future<bool> confirmDiscard(
  BuildContext context, {
  bool closing = false,
}) async {
  final choice = await showAppDialog<_Choice>(
    context: context,
    builder: (context) => _DiscardDialog(closing: closing),
  );
  if (!context.mounted) return false;
  return switch (choice) {
    _Choice.discard => true,
    _Choice.export => await exportResult(context),
    null => false,
  };
}

/// Leaves the result for the image and its settings, after asking when the
/// result hasn't been Exported.
Future<void> changeSettings(BuildContext context) async {
  final upscale = context.read<UpscaleCubit>();
  if (upscale.state.phase case UpscaleFinished(exported: false)) {
    if (!await confirmDiscard(context)) return;
  }
  upscale.changeSettings();
}

class _DiscardDialog extends StatelessWidget {
  const _DiscardDialog({required this.closing});

  final bool closing;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(closing ? l10n.closeAppTitle : l10n.discardResultTitle),
      content: Text(l10n.discardResultBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancelAction),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.of(context).pop(_Choice.export),
          child: Text(l10n.exportAction),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: colors.error,
            foregroundColor: colors.onError,
          ),
          onPressed: () => Navigator.of(context).pop(_Choice.discard),
          child: Text(
            closing ? l10n.discardAndCloseAction : l10n.discardAction,
          ),
        ),
      ],
    );
  }
}
