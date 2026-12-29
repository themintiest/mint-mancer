import 'dart:async';
import 'dart:ui' show AppExitType;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/theme/app_theme.dart';
import 'package:mintmancer/src/ui/shell/copy_diagnostics_button.dart';

/// Takes over the whole window when the App and the Engine don't match, so
/// nothing can be done but reinstalling.
class ReinstallScreen extends StatelessWidget {
  const ReinstallScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 48,
                  color: AppColors.of(context).warning,
                ),
                Text(
                  l10n.reinstallTitle,
                  style: textTheme.headlineSmall,
                  textAlign: TextAlign.center,
                ),
                Text(l10n.reinstallBody, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    const CopyDiagnosticsButton(),
                    FilledButton(
                      // Cancelable, as the window's own close button is, so
                      // a result that wasn't Exported is asked about.
                      onPressed: () => unawaited(
                        ServicesBinding.instance.exitApplication(
                          AppExitType.cancelable,
                        ),
                      ),
                      child: Text(l10n.closeAction),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
