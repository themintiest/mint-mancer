import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/image/chosen_image_cubit.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/ui/image/empty_canvas.dart';
import 'package:mintmancer/src/ui/image/file_names.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';
import 'package:mintmancer/src/ui/shell/engine_status_view.dart';

/// The Image Workspace: the canvas, and the side panel beside it.
class ImageWorkspace extends StatelessWidget {
  const ImageWorkspace({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => ChosenImageCubit(),
    child: const _ImageWorkspaceView(),
  );
}

class _ImageWorkspaceView extends StatefulWidget {
  const _ImageWorkspaceView();

  @override
  State<_ImageWorkspaceView> createState() => _ImageWorkspaceViewState();
}

class _ImageWorkspaceViewState extends State<_ImageWorkspaceView> {
  /// Whether the Replace dialog is open; files arriving meanwhile are ignored.
  var _confirming = false;

  Future<void> _onArrival(FileArrival arrival) async {
    if (_confirming) return;
    final chosen = context.read<ChosenImageCubit>();
    final l10n = AppLocalizations.of(context);
    switch (chosen.offer(arrival.paths)) {
      case ImageOffer.chosen || ImageOffer.ignored:
        return;
      case ImageOffer.tooManyFiles:
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(l10n.multipleFilesDropped),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
      case ImageOffer.needsReplaceConfirmation:
        final path = arrival.paths.single;
        _confirming = true;
        final replace = await showAppDialog<bool>(
          context: context,
          builder: (context) => _ReplaceDialog(
            newName: fileNameOf(path),
            oldName: fileNameOf(chosen.state!),
          ),
        );
        _confirming = false;
        if (replace ?? false) chosen.replace(path);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<IncomingFilesCubit, IncomingFiles>(
      listenWhen: (previous, current) =>
          current.arrival != null && current.arrival != previous.arrival,
      listener: (context, incoming) => _onArrival(incoming.arrival!),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final panelWidth = (constraints.maxWidth * 0.3).clamp(280.0, 360.0);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Expanded(child: _Canvas()),
              // A pane beside another is its own selectable area: in one area
              // spanning both, a drag that starts above the canvas's text
              // would select nothing.
              SizedBox(
                width: panelWidth,
                child: const SelectionArea(child: _SidePanel()),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Canvas extends StatelessWidget {
  const _Canvas();

  @override
  Widget build(BuildContext context) {
    final path = context.watch<ChosenImageCubit>().state;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: path == null
          ? const EmptyCanvas()
          : Image.file(
              File(path),
              fit: BoxFit.contain,
              errorBuilder: (context, _, _) => Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  size: 48,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
    );
  }
}

class _SidePanel extends StatelessWidget {
  const _SidePanel();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final path = context.watch<ChosenImageCubit>().state;
    final l10n = AppLocalizations.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(left: BorderSide(color: colors.outlineVariant)),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const EngineStatusView(),
            Divider(color: colors.outlineVariant, height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: path == null
                  ? Text(
                      l10n.noImageChosen,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    )
                  : Text(
                      fileNameOf(path),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReplaceDialog extends StatelessWidget {
  const _ReplaceDialog({required this.newName, required this.oldName});

  final String newName;
  final String oldName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.replaceImageTitle),
      content: Text(l10n.replaceImageBody(newName, oldName)),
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
