import 'package:flutter/material.dart';

/// Shows [message] as a toast for about four seconds, in place of any toast
/// already shown: at the bottom of the nearest [ScaffoldMessenger]'s area,
/// which is the content area, or a Workspace's canvas when the Workspace has
/// its own messenger so that toasts never cover its side panel.
///
/// Below a [ToastRedirect] with a messenger, the toast goes to that
/// messenger instead.
void showToast(BuildContext context, String message) {
  final redirect = context
      .getInheritedWidgetOfExactType<ToastRedirect>()
      ?.messenger
      ?.currentState;
  showToastIn(redirect ?? ScaffoldMessenger.of(context), message);
}

/// Shows [message] as a toast through [messenger], as [showToast] does.
///
/// A toast's text can't be selected, even where its area sits inside a
/// selectable page.
void showToastIn(ScaffoldMessengerState messenger, String message) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(
    SnackBar(
      content: SelectionContainer.disabled(child: Text(message)),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 4),
    ),
  );

/// Sends the toasts of the widgets below it to [messenger], while it is set:
/// for a part of the window that is hidden, whose own toasts no one would
/// see.
class ToastRedirect extends InheritedWidget {
  const ToastRedirect({
    required this.messenger,
    required super.child,
    super.key,
  });

  final GlobalKey<ScaffoldMessengerState>? messenger;

  @override
  bool updateShouldNotify(ToastRedirect oldWidget) =>
      messenger != oldWidget.messenger;
}
