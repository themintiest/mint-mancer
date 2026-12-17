import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/ui/shell/copy_diagnostics_button.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';
import 'package:mintmancer/src/ui/shell/licenses.dart';
import 'package:mintmancer/src/ui/shell/page_layout.dart';

/// The About page: the App, its version, its legal notices and help with
/// reporting a problem.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return SingleColumnPage(
      children: [
        Row(
          spacing: 16,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.auto_awesome, color: colors.onPrimaryContainer),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('MintMancer', style: textTheme.headlineSmall),
                  Text(
                    l10n.aboutVersion(appVersion),
                    style: textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        Text(l10n.aboutTagline, style: textTheme.bodyLarge),
        SectionCard(
          children: [
            Text(l10n.aboutCopyright),
            Text(l10n.aboutWarranty),
            Text(l10n.aboutCudaPermission),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: () => _showLicense(context),
                  child: Text(l10n.viewLicense),
                ),
                FilledButton.tonal(
                  onPressed: () => showThirdPartyLicenses(
                    context,
                    context.read<EngineCubit>(),
                    unavailable: l10n.packageLicenseUnavailable,
                    applicationName: 'MintMancer',
                    applicationVersion: appVersion,
                    applicationLegalese: l10n.aboutCopyright,
                  ),
                  child: Text(l10n.thirdPartyLicenses),
                ),
              ],
            ),
          ],
        ),
        SectionCard(
          children: [Text(l10n.aboutHelp), const CopyDiagnosticsButton()],
        ),
      ],
    );
  }

  static Future<void> _showLicense(BuildContext context) => showAppDialog<void>(
    context: context,
    builder: (context) => const _LicenseDialog(),
  );
}

/// The full license, always in English: the GPL text, then the additional
/// permission for the NVIDIA CUDA libraries.
class _LicenseDialog extends StatefulWidget {
  const _LicenseDialog();

  @override
  State<_LicenseDialog> createState() => _LicenseDialogState();
}

class _LicenseDialogState extends State<_LicenseDialog> {
  late final Future<String> _text = _load();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  static Future<String> _load() async {
    final gpl = await rootBundle.loadString('assets/legal/LICENSE');
    final permission = await rootBundle.loadString(
      'assets/legal/LICENSE-ADDITIONAL-PERMISSION.md',
    );
    return '$gpl\n\n$permission';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.licenseDialogTitle),
      content: SizedBox(
        width: 640,
        child: FutureBuilder(
          future: _text,
          builder: (context, snapshot) => switch (snapshot.data) {
            final text? => Scrollbar(
              controller: _scroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.only(right: 16),
                child: Text(text, style: Theme.of(context).textTheme.bodySmall),
              ),
            ),
            null => const Center(child: CircularProgressIndicator()),
          },
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.closeAction),
        ),
      ],
    );
  }
}
