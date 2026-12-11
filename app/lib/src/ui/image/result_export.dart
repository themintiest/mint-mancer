import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/image/upscale_cubit.dart';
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
  final location = await getSaveLocation(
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
  if (location == null || !context.mounted) return false;
  try {
    final target = await upscale.export(location.path);
    if (target == null) return false;
    if (context.mounted) showToast(context, l10n.exportedTo(target));
    return true;
  } on FileSystemException {
    if (context.mounted) showToast(context, l10n.exportFailed);
    return false;
  }
}
