import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/ui/shell/dialogs.dart';
import 'package:mintmancer/src/ui/shell/file_sizes.dart';
import 'package:mintmancer/src/ui/shell/package_failures.dart';

/// Asks whether to download [entry], named [name], with its size and license
/// on screen, and downloads it when the user agrees.
Future<void> confirmDownload(
  BuildContext context,
  CatalogEntry entry,
  String name,
) async {
  final catalog = context.read<PackageCatalogCubit>();
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (context) =>
        _DownloadDialog(catalog: catalog, entry: entry, name: name),
  );
  if (confirmed ?? false) await catalog.install(entry);
}

/// The license text is fetched when the dialog opens. Downloading waits for
/// it: nobody downloads a Package whose license they couldn't read.
class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({
    required this.catalog,
    required this.entry,
    required this.name,
  });

  final PackageCatalogCubit catalog;
  final CatalogEntry entry;
  final String name;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  final _scroll = ScrollController();
  String? _license;
  PackageFailure? _failure;

  @override
  void initState() {
    super.initState();
    _fetchLicense();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _fetchLicense() async {
    try {
      final license = await widget.catalog.licenseText(widget.entry);
      if (mounted) setState(() => _license = license);
    } on PackageException catch (e) {
      if (mounted) setState(() => _failure = e.failure);
    }
  }

  void _tryAgain() {
    setState(() => _failure = null);
    _fetchLicense();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final entry = widget.entry;
    // It can stop while the dialog is open, and installing needs it.
    final engineReady = context.select(
      (EngineCubit cubit) => cubit.state is EngineReady,
    );
    return AlertDialog(
      title: Text(l10n.downloadDialogTitle(widget.name)),
      content: SizedBox(
        width: 640,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            Text(
              l10n.downloadDialogFacts(
                fileSize(l10n, entry.file.size),
                entry.licenseId,
              ),
            ),
            SizedBox(
              height: 200,
              child: switch ((_license, _failure)) {
                (final license?, _) => Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.only(right: 16),
                    child: Text(license, style: textTheme.bodySmall),
                  ),
                ),
                (_, final failure?) => Align(
                  alignment: AlignmentDirectional.topStart,
                  child: Text(
                    packageFailureMessage(l10n, failure),
                    style: TextStyle(color: colors.error),
                  ),
                ),
                _ => const Center(child: CircularProgressIndicator()),
              },
            ),
            if (!engineReady)
              Text(
                l10n.modelsEngineNotReady,
                style: TextStyle(color: colors.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancelAction),
        ),
        if (_failure == null)
          FilledButton(
            onPressed: _license == null || !engineReady
                ? null
                : () => Navigator.of(context).pop(true),
            child: Text(l10n.downloadConfirm),
          )
        else
          FilledButton(onPressed: _tryAgain, child: Text(l10n.tryAgain)),
      ],
    );
  }
}
