import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/image/upscale_cubit.dart';
import 'package:mintmancer/src/state/image/upscale_state.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/image/empty_canvas.dart';
import 'package:mintmancer/src/ui/image/file_names.dart';
import 'package:mintmancer/src/ui/image/no_model_canvas.dart';
import 'package:mintmancer/src/ui/image/side_panel.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';

/// The Image Workspace: the canvas, and the side panel beside it.
class ImageWorkspace extends StatelessWidget {
  const ImageWorkspace({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => UpscaleCubit(context.read<JobQueueCubit>()),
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

  /// Takes the keyboard while the Workspace is shown, so that Enter reaches
  /// its shortcut. Keys it doesn't handle go on to the window's shortcuts.
  final _focus = FocusNode(debugLabel: 'Image Workspace');

  @override
  void initState() {
    super.initState();
    _focusAfterFrame();
  }

  void _focusAfterFrame() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _focus.requestFocus();
  });

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _toast(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );

  Future<void> _onArrival(FileArrival arrival) async {
    if (_confirming) return;
    final upscale = context.read<UpscaleCubit>();
    final l10n = AppLocalizations.of(context);
    switch (upscale.offer(arrival.paths)) {
      case ImageOffer.chosen || ImageOffer.ignored:
        return;
      case ImageOffer.busy:
        _toast(l10n.busyDrop);
      case ImageOffer.tooManyFiles:
        _toast(l10n.multipleFilesDropped);
      case ImageOffer.needsReplaceConfirmation:
        final path = arrival.paths.single;
        _confirming = true;
        final replace = await showAppDialog<bool>(
          context: context,
          builder: (context) => _ReplaceDialog(
            newName: fileNameOf(path),
            oldName: fileNameOf(upscale.state.image!.path),
          ),
        );
        _confirming = false;
        if (replace ?? false) upscale.replace(path);
    }
  }

  void _upscaleIfAllowed() {
    final upscale = context.read<UpscaleCubit>();
    if (upscale.state.canUpscale &&
        context.read<EngineCubit>().state.canRunJobs) {
      upscale.upscale();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<IncomingFilesCubit, IncomingFiles>(
          listenWhen: (previous, current) =>
              current.arrival != null && current.arrival != previous.arrival,
          listener: (context, incoming) => _onArrival(incoming.arrival!),
        ),
        BlocListener<NavigationCubit, Destination>(
          listenWhen: (_, current) =>
              current == const WorkspaceDestination(WorkspaceId.image),
          // Once the Workspace is on screen again.
          listener: (_, _) => _focusAfterFrame(),
        ),
        // A running Job that stops with no error was cancelled.
        BlocListener<UpscaleCubit, UpscaleState>(
          listenWhen: (previous, current) =>
              previous.phase is UpscaleRunning &&
              current.phase is UpscaleIdle &&
              current.errorCode == null,
          listener: (context, _) =>
              _toast(AppLocalizations.of(context).upscalingCancelled),
        ),
      ],
      // Enter upscales. The shortcut sits below the window's own, such as
      // Ctrl+O, which keep working.
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter): _upscaleIfAllowed,
          const SingleActivator(LogicalKeyboardKey.numpadEnter):
              _upscaleIfAllowed,
        },
        child: Focus(
          focusNode: _focus,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final panelWidth = (constraints.maxWidth * 0.3).clamp(
                280.0,
                360.0,
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Expanded(child: _Canvas()),
                  // A pane beside another is its own selectable area: in one
                  // area spanning both, a drag that starts above the canvas's
                  // text would select nothing.
                  SizedBox(
                    width: panelWidth,
                    child: const SelectionArea(child: SidePanel()),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The chosen image, dimmed while it is upscaled; then the result. Without a
/// usable Model, a notice that none is installed.
class _Canvas extends StatelessWidget {
  const _Canvas();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<UpscaleCubit>().state;
    final noModel = context.select(
      (EngineCubit cubit) => switch (cubit.state) {
        EngineReady(:final jobModel) => jobModel == null,
        _ => false,
      },
    );
    final phase = state.phase;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: switch ((state.image, phase)) {
        _ when noModel => const NoModelCanvas(),
        (null, _) => const EmptyCanvas(),
        (_, UpscaleFinished(:final output)) => _FittedImage(
          key: const ValueKey('result-image'),
          path: output.previewPath,
        ),
        (final image?, _) => AnimatedOpacity(
          key: const ValueKey('chosen-image'),
          duration: const Duration(milliseconds: 150),
          opacity: phase is UpscaleRunning ? 0.45 : 1,
          child: _FittedImage(path: image.path),
        ),
      },
    );
  }
}

class _FittedImage extends StatelessWidget {
  const _FittedImage({super.key, required this.path});

  final String path;

  @override
  Widget build(BuildContext context) => Image.file(
    File(path),
    fit: BoxFit.contain,
    errorBuilder: (context, _, _) => Center(
      child: Icon(
        Icons.broken_image_outlined,
        size: 48,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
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
