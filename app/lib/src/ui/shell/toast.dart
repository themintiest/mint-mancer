import 'package:flutter/material.dart';

/// Shows [message] as a toast at the bottom of the content area for about
/// four seconds, in place of any toast already shown.
///
/// Below a [ToastRedirect] with a messenger, the toast goes to that
/// messenger instead.
void showToast(BuildContext context, String message) {
  final redirect = context
      .getInheritedWidgetOfExactType<ToastRedirect>()
      ?.messenger
      ?.currentState;
  (redirect ?? ScaffoldMessenger.of(context))
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
}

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
