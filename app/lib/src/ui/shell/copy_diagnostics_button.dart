import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';

/// **Copy diagnostics**: copies the diagnostics for a problem report to the
/// clipboard, then says so in a toast.
class CopyDiagnosticsButton extends StatelessWidget {
  const CopyDiagnosticsButton({super.key});

  @override
  Widget build(BuildContext context) {
    final copying =
        context.watch<DiagnosticsCubit>().state == DiagnosticsStatus.copying;
    return FilledButton.tonalIcon(
      onPressed: copying ? null : () => copyDiagnostics(context),
      icon: const Icon(Icons.content_copy, size: 18),
      label: Text(AppLocalizations.of(context).copyDiagnostics),
    );
  }
}

/// Copies the diagnostics to the clipboard, then says so in a toast.
Future<void> copyDiagnostics(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final copied = AppLocalizations.of(context).diagnosticsCopied;
  await context.read<DiagnosticsCubit>().copy();
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(copied),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
}
