import 'package:flutter/material.dart';

/// Shows [message] as a toast for about four seconds, in place of any toast
/// already shown: at the bottom of the nearest [ScaffoldMessenger]'s area,
/// which is the content area, or a Workspace's canvas when the Workspace has
/// its own messenger so that toasts never cover its side panel.
///
/// Below a [ToastRedirect] whose target is set when the toast is shown, the
/// toast goes there instead.
void showToast(BuildContext context, String message) =>
    toastSender(context)(message);

/// Returns a function that shows a toast as [showToast] would at the moment
/// it is called, for a toast shown after an `await`: it doesn't use
/// [context] again, so it works even once [context] is gone.
void Function(String message) toastSender(BuildContext context) {
  final redirect = context.getInheritedWidgetOfExactType<ToastRedirect>();
  final messenger = ScaffoldMessenger.of(context);
  return (message) {
    final target = redirect?.target() ?? messenger;
    if (!target.mounted) return;
    target
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          // A toast's text can't be selected, even where its area sits
          // inside a selectable page.
          content: SelectionContainer.disabled(child: Text(message)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
        ),
      );
  };
}

/// Sends the toasts of the widgets below it to the messenger [target]
/// returns when each toast is shown, for a part of the window that is hidden
/// at that moment, whose own toasts no one would see. When [target] returns
/// null, toasts go to the nearest messenger as usual.
///
/// [target] reads the App's state when it is called rather than when this
/// widget was built, so a toast shown just after the window changes, before
/// the next frame, goes to the right place.
class ToastRedirect extends InheritedWidget {
  const ToastRedirect({required this.target, required super.child, super.key});

  final ScaffoldMessengerState? Function() target;

  @override
  bool updateShouldNotify(ToastRedirect oldWidget) => false;
}
