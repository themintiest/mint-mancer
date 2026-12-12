import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/image/upscale_cubit.dart';
import 'package:mintmancer/src/ui/image/file_names.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';
import 'package:mintmancer/src/ui/shell/toast.dart';

/// Opens the Windows "Save as" dialog in the original image's folder, with
/// `<original name>_x<scale>.<extension>` suggested, and Exports the result
/// where the user chooses. A toast tells how it went.
///
/// Completes with whether the result was Exported; false when there is no
/// result, the user cancelled, or the copy failed.
Future<bool> exportResult(BuildContext context) async {
  final upscale = context.read<UpscaleCubit>();
  final state = upscale.state;
  final name = state.exportName;
  final extension = state.resultExtension;
  if (name == null || extension == null) return false;
  final l10n = AppLocalizations.of(context);
  final FileSaveLocation? location;
  try {
    location = await getSaveLocation(
      initialDirectory: state.exportFolder,
      suggestedName: name,
      acceptedTypeGroups: [
        XTypeGroup(
          label: switch (extension.toLowerCase()) {
            'png' => l10n.imageFormatPng,
            'jpg' || 'jpeg' => l10n.imageFormatJpeg,
            'webp' => l10n.imageFormatWebp,
            _ => extension.toUpperCase(),
          },
          extensions: [extension],
        ),
      ],
    );
  } on PlatformException {
    // The Save dialog couldn't open.
    if (context.mounted) showToast(context, l10n.exportFailed);
    return false;
  }
  if (location == null || !context.mounted) return false;
  final planned = upscale.exportTarget(location.path);
  if (planned == null) return false;
  if (planned.replacesUnasked) {
    final replace = await showAppDialog<bool>(
      context: context,
      builder: (context) => _ReplaceFileDialog(fileNameOf(planned.target)),
    );
    if (!(replace ?? false) || !context.mounted) return false;
  }
  try {
    final target = await upscale.export(planned.target);
    if (target == null) return false;
    if (context.mounted) showToast(context, l10n.exportedTo(target));
    return true;
  } on FileSystemException {
    if (context.mounted) showToast(context, l10n.exportFailed);
    return false;
  }
}

/// Asks before Export replaces a file the Save dialog didn't ask about.
class _ReplaceFileDialog extends StatelessWidget {
  const _ReplaceFileDialog(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.replaceFileTitle(name)),
      content: Text(l10n.replaceFileBody(name)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancelAction),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.replaceAction),
        ),
      ],
    );
  }
}
