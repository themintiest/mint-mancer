import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/page_layout.dart';

/// The Settings page. Every change applies at once and is saved; there is no
/// Save button.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = context.watch<SettingsCubit>();
    final textTheme = Theme.of(context).textTheme;
    return SingleColumnPage(
      children: [
        Text(l10n.navSettings, style: textTheme.headlineSmall),
        SectionCard(
          title: l10n.languageSection,
          children: [
            // The theme keeps buttons out of text selection; a dropdown isn't
            // one, so it opts out here.
            SelectionContainer.disabled(
              child: DropdownButton<LanguagePreference>(
                value: settings.state.language,
                onChanged: (language) {
                  if (language != null) settings.setLanguage(language);
                },
                items: [
                  for (final (value, label) in [
                    (LanguagePreference.system, l10n.systemDefault),
                    (LanguagePreference.english, l10n.languageEnglish),
                    (LanguagePreference.vietnamese, l10n.languageVietnamese),
                  ])
                    DropdownMenuItem(value: value, child: Text(label)),
                ],
              ),
            ),
          ],
        ),
        SectionCard(
          title: l10n.appearanceSection,
          children: [
            Text(l10n.colorSchemeLabel, style: textTheme.labelLarge),
            // Segments aren't buttons the theme reaches either.
            SelectionContainer.disabled(
              child: SegmentedButton<ColorSchemePreference>(
                showSelectedIcon: false,
                selected: {settings.state.colorScheme},
                onSelectionChanged: (selected) =>
                    settings.setColorScheme(selected.single),
                segments: [
                  for (final (value, label) in [
                    (ColorSchemePreference.system, l10n.systemDefault),
                    (ColorSchemePreference.light, l10n.colorSchemeLight),
                    (ColorSchemePreference.dark, l10n.colorSchemeDark),
                  ])
                    ButtonSegment(value: value, label: Text(label)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
