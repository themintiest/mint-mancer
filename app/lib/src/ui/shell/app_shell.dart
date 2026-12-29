import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/image/ui/image_workspace.dart';
import 'package:mintmancer/src/ui/shell/about_page.dart';
import 'package:mintmancer/src/ui/shell/choose_image.dart';
import 'package:mintmancer/src/ui/shell/models_page.dart';
import 'package:mintmancer/src/ui/shell/navigation_rail.dart';
import 'package:mintmancer/src/ui/shell/reinstall_screen.dart';
import 'package:mintmancer/src/ui/shell/settings_page.dart';
import 'package:mintmancer/src/ui/shell/toast.dart';

/// The App's main window: the navigation rail beside the current page.
///
/// Files dropped anywhere in the window, and Ctrl+O, go to the Image
/// Workspace, which opens first. When the Engine doesn't match the App, the
/// reinstall screen takes over the whole window. The main window stays
/// alive, hidden, beneath it: a result that wasn't Exported is still asked
/// about when the window closes, and can still be Exported then, its toasts
/// shown on the reinstall screen.
///
/// Readable text in the content area can be selected and copied. The rail
/// sits outside that area; toasts and, through the theme, buttons are kept
/// out of it. The
/// area sits below the window's shortcuts, which keep working while it has
/// focus.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  /// The reinstall screen's toasts, and the hidden main window's.
  final _reinstallMessages = GlobalKey<ScaffoldMessengerState>();

  /// The toasts shown while another page than a Workspace is on screen, at the bottom of
  /// the content area.
  final _contentMessages = GlobalKey<ScaffoldMessengerState>();

  /// The toasts shown while the Image Workspace is on screen, on its canvas.
  final _workspaceMessages = GlobalKey<ScaffoldMessengerState>();

  @override
  Widget build(BuildContext context) {
    final incompatible =
        context.watch<EngineCubit>().state is EngineIncompatible;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: incompatible,
          child: ExcludeFocus(
            excluding: incompatible,
            child: TickerMode(
              enabled: !incompatible,
              child: ToastRedirect(
                target: () =>
                    context.read<EngineCubit>().state is EngineIncompatible
                    ? _reinstallMessages.currentState
                    : null,
                child: _mainWindow(context, enabled: !incompatible),
              ),
            ),
          ),
        ),
        if (incompatible)
          ScaffoldMessenger(
            key: _reinstallMessages,
            child: const SelectionArea(child: ReinstallScreen()),
          ),
      ],
    );
  }

  Widget _mainWindow(BuildContext context, {required bool enabled}) {
    final incoming = context.read<IncomingFilesCubit>();
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () =>
            chooseImage(context),
      },
      child: Focus(
        autofocus: true,
        child: DropTarget(
          enable: enabled,
          onDragEntered: (_) => incoming.dragEntered(),
          onDragExited: (_) => incoming.dragExited(),
          onDragDone: (details) => deliverFiles(context, [
            for (final file in details.files) file.path,
          ]),
          // A content-area toast would cover the Workspace's side panel, so
          // it goes, with any queued behind it, the moment the Workspace is
          // shown again.
          child: BlocListener<NavigationCubit, Destination>(
            listenWhen: (previous, current) =>
                current is WorkspaceDestination &&
                previous is! WorkspaceDestination,
            // Clearing first drops any toast queued behind the current one,
            // which removing the current one would otherwise show.
            listener: (_, _) => _contentMessages.currentState
              ?..clearSnackBars()
              ..removeCurrentSnackBar(),
            child: Scaffold(
              body: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AppNavigationRail(),
                  // Toasts appear at the bottom of the content area, beside the
                  // rail, except on the Workspace's canvas.
                  Expanded(
                    child: ScaffoldMessenger(
                      key: _contentMessages,
                      child: Scaffold(
                        body: _CurrentPage(
                          contentMessages: _contentMessages,
                          workspaceMessages: _workspaceMessages,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CurrentPage extends StatelessWidget {
  const _CurrentPage({
    required this.contentMessages,
    required this.workspaceMessages,
  });

  final GlobalKey<ScaffoldMessengerState> contentMessages;
  final GlobalKey<ScaffoldMessengerState> workspaceMessages;

  @override
  Widget build(BuildContext context) {
    final destination = context.watch<NavigationCubit>().state;
    // The Workspace stays alive behind the other pages, so its image and
    // settings are kept. Each page is its own selectable area: one area
    // around the stack would also select the hidden pages' text. The Image
    // Workspace makes its own areas, which leave out the toasts it shows over
    // its canvas.
    //
    // Every page's toasts show on the page on screen when each toast is
    // shown, whichever page it comes from: on the Workspace's canvas, where
    // they never cover its side panel, or else at the bottom of the content
    // area. A redirect from above, for the hidden main window, comes first.
    return ToastRedirect(
      target: () =>
          context.getInheritedWidgetOfExactType<ToastRedirect>()?.target() ??
          (context.read<NavigationCubit>().state is WorkspaceDestination
                  ? workspaceMessages
                  : contentMessages)
              .currentState,
      child: IndexedStack(
        index: switch (destination) {
          WorkspaceDestination() => 0,
          ModelsDestination() => 1,
          SettingsDestination() => 2,
          AboutDestination() => 3,
        },
        children: [
          // The Workspace's canvas is the one scaffold below this messenger.
          ScaffoldMessenger(
            key: workspaceMessages,
            child: const ImageWorkspace(),
          ),
          for (final page in const [ModelsPage(), SettingsPage(), AboutPage()])
            SelectionArea(child: page),
        ],
      ),
    );
  }
}
