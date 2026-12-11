import 'package:flutter/material.dart';

/// Shows [message] as a toast at the bottom of the content area for about
/// four seconds, in place of any toast already shown.
void showToast(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
        ),
      );
