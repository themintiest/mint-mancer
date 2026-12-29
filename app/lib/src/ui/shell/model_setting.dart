import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/model_names.dart';

/// The choice of the Model that Jobs of one Task run with, for a Workspace's
/// side panel, with the gap below it.
///
/// It takes no room while there is nothing to choose or to say: with one
/// Model that runs on the Device Jobs use, in an App that can't download more.
class ModelSetting extends StatelessWidget {
  const ModelSetting({super.key, required this.task, required this.enabled});

  final String task;

  /// Whether the choice can be changed now.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final engine = context.watch<EngineCubit>().state;
    final settings = context.watch<SettingsCubit>();
    final canDownload = context.read<PackageCatalogCubit>().enabled;
    if (engine is! EngineReady) return const SizedBox.shrink();
    final device = engine.deviceChoice(settings.state.device).device;
    final choice = engine.modelChoice(settings.state.models[task], device);
    final model = choice.model;
    final usable = engine.models
        .where((model) => model.runsOn(device))
        .toList();
    if (model == null ||
        usable.length == 1 && !choice.savedUnavailable && !canDownload) {
      return const SizedBox.shrink();
    }
    final small = textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            l10n.modelLabel,
            style: textTheme.labelMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          // A dropdown isn't one of the buttons the theme keeps out of text
          // selection.
          SelectionContainer.disabled(
            child: DropdownButton<String>(
              key: const ValueKey('model-setting'),
              isExpanded: true,
              value: model.id,
              onChanged: enabled
                  ? (id) {
                      if (id != null) settings.setModel(task, id);
                    }
                  : null,
              items: [
                for (final Model(:id) in usable)
                  DropdownMenuItem(value: id, child: Text(modelName(l10n, id))),
              ],
            ),
          ),
          if (choice.savedUnavailable)
            Text(l10n.modelSavedUnavailable, style: small)
          else if (modelHint(l10n, model.id) case final hint?)
            Text(hint, style: small),
          if (canDownload)
            TextButton(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: context.read<NavigationCubit>().showModels,
              child: Text(l10n.getMoreModels),
            ),
        ],
      ),
    );
  }
}
