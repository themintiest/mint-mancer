import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/image/state/upscale_cubit.dart';
import 'package:mintmancer/src/image/state/upscale_state.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/image/ui/discard_dialog.dart';
import 'package:mintmancer/src/image/ui/empty_canvas.dart';
import 'package:mintmancer/src/image/ui/file_names.dart';
import 'package:mintmancer/src/image/ui/result_export.dart';
import 'package:mintmancer/src/image/ui/result_preview.dart';
import 'package:mintmancer/src/image/ui/side_panel.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';
import 'package:mintmancer/src/ui/shell/exit_guard.dart';
import 'package:mintmancer/src/ui/shell/toast.dart';

/// The Image Workspace: the canvas, and the side panel beside it.
///
/// Toasts shown while it is on screen, including those of the side panel,
/// appear at the bottom of the canvas, the one scaffold of the messenger the
/// shell puts around it, so that they never cover the side panel's buttons.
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
  /// Whether the Replace or discard dialog is open; files arriving meanwhile
  /// are ignored.
  var _confirming = false;

  /// The result's Preview, which the zoom keys reach.
  final _preview = GlobalKey<ResultPreviewState>();

  late final ExitGuard _exitGuard;

  /// Takes the keyboard while the Workspace is shown, so that Enter reaches
  /// its shortcut. Keys it doesn't handle go on to the window's shortcuts.
  final _focus = FocusNode(debugLabel: 'Image Workspace');

  @override
  void initState() {
    super.initState();
    _exitGuard = context.read<ExitGuard>()..add(_mayExit);
    _focusAfterFrame();
  }

  /// Keeps the window open while the user decides about a result that
  /// hasn't been Exported, shown in this Workspace.
  ///
  /// An Export under way is waited for first, so its file is whole.
  Future<bool> _mayExit() async {
    final upscale = context.read<UpscaleCubit>();
    await upscale.exportFinished();
    if (!mounted) return true;
    final phase = upscale.state.phase;
    if (phase is! UpscaleFinished || phase.exported) return true;
    if (_confirming) return false;
    unawaited(context.read<NavigationCubit>().showWorkspace(WorkspaceId.image));
    _confirming = true;
    try {
      return await confirmDiscard(context, closing: true);
    } finally {
      _confirming = false;
    }
  }

  void _focusAfterFrame() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _focus.requestFocus();
  });

  @override
  void dispose() {
    _exitGuard.remove(_mayExit);
    _focus.dispose();
    super.dispose();
  }

  void _toast(String message) => showToast(context, message);

  Future<void> _onArrival(FileArrival arrival) async {
    if (_confirming) return;
    final upscale = context.read<UpscaleCubit>();
    final l10n = AppLocalizations.of(context);
    switch (upscale.offer(arrival.paths)) {
      case ImageOffer.chosen || ImageOffer.ignored:
        return;
      case ImageOffer.busy:
        _toast(l10n.busyDrop);
      case ImageOffer.exporting:
        _toast(l10n.exportBusy);
      case ImageOffer.tooManyFiles:
        _toast(l10n.multipleFilesDropped);
      case ImageOffer.needsReplaceConfirmation:
        final path = arrival.paths.single;
        _confirming = true;
        final bool? replace;
        try {
          replace = await showAppDialog<bool>(
            context: context,
            builder: (context) => _ReplaceDialog(
              newName: fileNameOf(path),
              oldName: fileNameOf(upscale.state.image!.path),
            ),
          );
        } finally {
          _confirming = false;
        }
        if (replace ?? false) upscale.replace(path);
      case ImageOffer.needsDiscardConfirmation:
        _confirming = true;
        final bool discard;
        try {
          discard = await confirmDiscard(context);
        } finally {
          _confirming = false;
        }
        if (discard) upscale.replace(arrival.paths.single);
    }
  }

  void _exportIfFinished() {
    if (context.read<UpscaleCubit>().state.phase case UpscaleFinished(
      exporting: false,
    )) {
      unawaited(exportResult(context));
    }
  }

  /// Upscales on Enter, unless the focused control, such as a button, takes
  /// Enter itself.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final isEnter = const [
      SingleActivator(LogicalKeyboardKey.enter),
      SingleActivator(LogicalKeyboardKey.numpadEnter),
    ].any((enter) => enter.accepts(event, HardwareKeyboard.instance));
    final focused = FocusManager.instance.primaryFocus?.context;
    if (!isEnter ||
        focused != null && Actions.maybeFind<ActivateIntent>(focused) != null) {
      return KeyEventResult.ignored;
    }
    _upscaleIfAllowed();
    return KeyEventResult.handled;
  }

  void _upscaleIfAllowed() {
    final upscale = context.read<UpscaleCubit>();
    if (upscale.state.canUpscale &&
        context.read<EngineCubit>().state.canRunJobs(
          context.read<SettingsCubit>().state.device,
        )) {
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
        // The file may have changed since it was last shown, so a chosen
        // image is always read again.
        BlocListener<UpscaleCubit, UpscaleState>(
          listenWhen: (previous, current) => previous.image != current.image,
          listener: (_, state) {
            if (state.image case final image?) {
              PaintingBinding.instance.imageCache.evict(
                FileImage(File(image.path)),
              );
            }
          },
        ),
        // Installing a Model restarts the Engine.
        BlocListener<EngineCubit, EngineState>(
          listenWhen: (previous, current) =>
              previous is! EngineReady && current is EngineReady,
          listener: (context, _) =>
              context.read<UpscaleCubit>().modelsChanged(),
        ),
        // The Device decides which Models can run.
        BlocListener<SettingsCubit, Settings>(
          listenWhen: (previous, current) =>
              previous.models[imageUpscalingTask] !=
                  current.models[imageUpscalingTask] ||
              previous.device != current.device,
          listener: (context, _) =>
              context.read<UpscaleCubit>().modelsChanged(),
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
      // Enter upscales. The shortcuts sit below the window's own, such as
      // Ctrl+O, which keep working.
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _exportIfFinished,
          // The Preview's zoom: + and − (with or without the number pad),
          // 0 for Fit and 1 for 1:1.
          for (final key in [
            const SingleActivator(LogicalKeyboardKey.numpadAdd),
            const SingleActivator(LogicalKeyboardKey.equal, shift: true),
          ])
            key: () => _preview.currentState?.zoomIn(),
          for (final key in [
            const SingleActivator(LogicalKeyboardKey.numpadSubtract),
            const SingleActivator(LogicalKeyboardKey.minus),
          ])
            key: () => _preview.currentState?.zoomOut(),
          for (final key in [
            const SingleActivator(LogicalKeyboardKey.digit0),
            const SingleActivator(LogicalKeyboardKey.numpad0),
          ])
            key: () => _preview.currentState?.fit(),
          for (final key in [
            const SingleActivator(LogicalKeyboardKey.digit1),
            const SingleActivator(LogicalKeyboardKey.numpad1),
          ])
            key: () => _preview.currentState?.actualSize(),
        },
        child: Focus(
          focusNode: _focus,
          onKeyEvent: _onKeyEvent,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final panelWidth = (constraints.maxWidth * 0.3).clamp(
                280.0,
                360.0,
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Toasts show on the canvas's scaffold. The canvas is a
                  // selectable area of its own, inside the scaffold, so that
                  // a drag over a toast selects nothing beneath it.
                  Expanded(
                    child: Scaffold(
                      backgroundColor: Colors.transparent,
                      body: SelectionArea(child: _Canvas(preview: _preview)),
                    ),
                  ),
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

/// The chosen image, dimmed while it is upscaled; then the result, beside
/// the original.
class _Canvas extends StatelessWidget {
  const _Canvas({required this.preview});

  final GlobalKey<ResultPreviewState> preview;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<UpscaleCubit>().state;
    final phase = state.phase;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: switch ((state.image, phase)) {
        (null, _) => const EmptyCanvas(),
        (final image?, final UpscaleFinished finished) => ResultPreview(
          key: preview,
          originalPath: image.path,
          finished: finished,
        ),
        (final image?, _) => AnimatedOpacity(
          key: const ValueKey('chosen-image'),
          duration: const Duration(milliseconds: 150),
          opacity: phase is UpscaleRunning ? 0.45 : 1,
          // A new one for each chosen image, even from the same path.
          child: _FittedImage(key: ObjectKey(image), path: image.path),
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
