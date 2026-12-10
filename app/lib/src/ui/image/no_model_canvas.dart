import 'package:flutter/material.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/ui/shell/copy_diagnostics_button.dart';

/// The canvas when the Engine reports no usable Model: nothing can be
/// upscaled, so it says so in place of the drop target.
class NoModelCanvas extends StatelessWidget {
  const NoModelCanvas({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return DecoratedBox(
      key: const ValueKey('no-model'),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 12,
              children: [
                Icon(
                  Icons.image_not_supported_outlined,
                  size: 48,
                  color: colors.onSurfaceVariant,
                ),
                Text(
                  l10n.noModelTitle,
                  style: textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                Text(
                  l10n.noModelBody,
                  style: TextStyle(color: colors.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                const CopyDiagnosticsButton(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
