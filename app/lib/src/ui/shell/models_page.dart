import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_state.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/download_dialog.dart';
import 'package:mintmancer/src/ui/shell/file_sizes.dart';
import 'package:mintmancer/src/ui/shell/model_names.dart';
import 'package:mintmancer/src/ui/shell/package_failures.dart';
import 'package:mintmancer/src/ui/shell/page_layout.dart';

/// The Models page: the installed Models, and, in an App that can download
/// Packages, the ones to download. Opening it uses no network; only its
/// buttons do.
class ModelsPage extends StatelessWidget {
  const ModelsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SingleColumnPage(
      children: [
        Text(l10n.navModels, style: Theme.of(context).textTheme.headlineSmall),
        SectionCard(
          title: l10n.installedModels,
          children: const [_InstalledModels()],
        ),
        if (context.read<PackageCatalogCubit>().enabled)
          SectionCard(
            title: l10n.moreModels,
            children: const [_ModelsToDownload()],
          ),
      ],
    );
  }
}

class _InstalledModels extends StatelessWidget {
  const _InstalledModels();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final engine = context.watch<EngineCubit>().state;
    if (engine is! EngineReady) return Text(l10n.modelsEngineNotReady);
    final device = engine
        .deviceChoice(context.watch<SettingsCubit>().state.device)
        .device;
    if (engine.models.isEmpty) return Text(l10n.noInstalledModels);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        for (final model in engine.models)
          _ModelText(
            name: modelName(l10n, model.id),
            id: model.id,
            description: modelHint(l10n, model.id),
            problem: model.runsOn(device)
                ? null
                : model.usable
                ? l10n.modelNotOnDevice
                : l10n.modelUnusable,
          ),
      ],
    );
  }
}

class _ModelsToDownload extends StatelessWidget {
  const _ModelsToDownload();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final cubit = context.watch<PackageCatalogCubit>();
    final fetch = cubit.state.catalog;
    final fetching = fetch is CatalogFetching;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Text(
          l10n.moreModelsPrivacy,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: colors.onSurfaceVariant),
        ),
        ...switch (fetch) {
          CatalogNotFetched() => const <Widget>[],
          CatalogFetching() => const [LinearProgressIndicator()],
          CatalogFetchFailed(:final failure) => [
            Text(
              packageFailureMessage(l10n, failure),
              style: TextStyle(color: colors.error),
            ),
          ],
          CatalogFetched(:final catalog) when catalog.entries.isEmpty => [
            Text(l10n.noModelsToDownload),
          ],
          CatalogFetched(:final catalog) => [
            for (final entry in catalog.entries) _CatalogEntryView(entry),
          ],
        },
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.tonal(
            onPressed: fetching || cubit.state.activity != null
                ? null
                : cubit.fetchCatalog,
            child: Text(
              fetch is CatalogFetched
                  ? l10n.refreshModels
                  : fetch is CatalogFetchFailed
                  ? l10n.tryAgain
                  : l10n.findModels,
            ),
          ),
        ),
      ],
    );
  }
}

/// One Package to download: what it is, and its Download button, progress or
/// why it can't be downloaded.
class _CatalogEntryView extends StatelessWidget {
  const _CatalogEntryView(this.entry);

  final CatalogEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = context.watch<PackageCatalogCubit>().state;
    final engine = context.watch<EngineCubit>().state;
    final activity = state.activity;
    final status = engine is EngineReady
        ? PackageCatalogCubit.statusOf(entry, engine)
        : null;
    final name = entry.models.map((id) => modelName(l10n, id)).join(', ');
    final failure = state.failed?.id == entry.id ? state.failed?.failure : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Row(
          spacing: 16,
          children: [
            Expanded(
              child: _ModelText(
                name: name,
                id: entry.models.join(', '),
                description: entry.summaryIn(l10n.localeName),
                facts:
                    '${fileSize(l10n, entry.file.size)} · ${entry.licenseId}',
                problem: failure != null
                    ? packageFailureMessage(l10n, failure)
                    : switch (status) {
                        CatalogEntryStatus.needsNewerApp =>
                          l10n.modelNeedsNewerApp,
                        CatalogEntryStatus.runtimeUnavailable =>
                          l10n.modelRuntimeUnavailable,
                        CatalogEntryStatus.forOlderApp => l10n.modelForOlderApp,
                        _ => null,
                      },
              ),
            ),
            if (activity?.id != entry.id)
              FilledButton(
                onPressed:
                    activity == null &&
                        (status == CatalogEntryStatus.available ||
                            status == CatalogEntryStatus.updatable)
                    ? () => confirmDownload(context, entry, name)
                    : null,
                child: Text(switch (status) {
                  CatalogEntryStatus.installed ||
                  CatalogEntryStatus.replaceable ||
                  CatalogEntryStatus.newerInstalled => l10n.modelInstalled,
                  CatalogEntryStatus.updatable => l10n.updateAction,
                  _ => l10n.downloadAction,
                }),
              ),
          ],
        ),
        // Repairs an installed Model whose files were damaged since.
        if (activity == null &&
            (status == CatalogEntryStatus.installed ||
                status == CatalogEntryStatus.replaceable))
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: () => confirmDownload(context, entry, name),
              child: Text(
                status == CatalogEntryStatus.installed
                    ? l10n.downloadAgainAction
                    : l10n.replaceWithVersionAction(entry.version),
              ),
            ),
          ),
        if (activity != null && activity.id == entry.id) _Progress(activity),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.activity);

  final PackageActivity activity;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return switch (activity) {
      final PackageDownloading download => Row(
        spacing: 16,
        children: [
          Expanded(
            child: LinearProgressIndicator(
              value: download.fraction,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          Text(
            l10n.downloadProgress(
              fileSize(l10n, download.received),
              fileSize(l10n, download.total),
            ),
          ),
          OutlinedButton(
            onPressed: context.read<PackageCatalogCubit>().cancelDownload,
            child: Text(l10n.cancelAction),
          ),
        ],
      ),
      PackageInstalling() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          LinearProgressIndicator(borderRadius: BorderRadius.circular(4)),
          Text(l10n.modelInstalling),
        ],
      ),
    };
  }
}

/// A Model's name, its id, and what to know about it.
class _ModelText extends StatelessWidget {
  const _ModelText({
    required this.name,
    required this.id,
    this.description,
    this.facts,
    this.problem,
  });

  final String name;
  final String id;
  final String? description;
  final String? facts;
  final String? problem;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final small = textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: [
        Text(name, style: textTheme.titleSmall),
        if (id != name) Text(id, style: small),
        if (description case final description?) Text(description),
        if (facts case final facts?) Text(facts, style: small),
        if (problem case final problem?)
          Text(problem, style: TextStyle(color: colors.error)),
      ],
    );
  }
}
