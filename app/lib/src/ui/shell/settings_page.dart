import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/device_names.dart';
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
        SectionCard(
          title: l10n.advancedSection,
          children: [
            Text(l10n.processingDeviceLabel, style: textTheme.labelLarge),
            const _DeviceDropdown(),
            const _AutomaticDevice(),
            Text(
              l10n.processingDeviceHelp,
              style: textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The Device that Automatic chose, while Automatic is selected.
class _AutomaticDevice extends StatelessWidget {
  const _AutomaticDevice();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final saved = context.select((SettingsCubit cubit) => cubit.state.device);
    final engine = context.watch<EngineCubit>().state;
    if (saved != null || engine is! EngineReady) return const SizedBox.shrink();
    final device = engine.deviceChoice(null).device;
    if (device == null) return const SizedBox.shrink();
    return Text(l10n.deviceAutomaticUses(deviceName(l10n, device)));
  }
}

/// The Processing device dropdown: Automatic, each detected Device (an
/// unusable one listed but disabled), and the CPU.
class _DeviceDropdown extends StatelessWidget {
  const _DeviceDropdown();

  /// The dropdown's value for Automatic. Device ids are never empty.
  static const _automatic = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings = context.watch<SettingsCubit>();
    final engine = context.watch<EngineCubit>().state;
    final devices = engine is EngineReady ? engine.devices : const <Device>[];
    final saved = settings.state.device;
    // A saved GPU whose id changed shows as the Device it now matches.
    final chosen = saved == null
        ? null
        : savedDevice(devices, saved)?.id ?? saved.id;
    // A GPU entry without a name stands for the absence of one.
    final listed = [
      ...devices.where((d) => d.kind != DeviceKind.cpu && d.name != null),
      ...devices.where((d) => d.kind == DeviceKind.cpu),
    ];
    return SelectionContainer.disabled(
      child: DropdownButton<String>(
        key: const ValueKey('device-override'),
        isExpanded: true,
        value: chosen ?? _automatic,
        onChanged: (id) {
          if (id == _automatic) {
            settings.setDevice(null);
            return;
          }
          // A Device picked from a menu opened before the Engine restarted
          // may not be reported any more: keep the saved choice.
          final device = devices.where((d) => d.id == id).firstOrNull;
          if (device != null) settings.setDevice(device);
        },
        items: [
          DropdownMenuItem(
            value: _automatic,
            child: Text(l10n.deviceAutomatic),
          ),
          for (final device in listed)
            DropdownMenuItem(
              value: device.id,
              enabled: device.usable,
              child: Text(
                device.usable
                    ? deviceName(l10n, device)
                    : l10n.deviceCantBeUsed(deviceName(l10n, device)),
              ),
            ),
          if (chosen != null && !listed.any((d) => d.id == chosen))
            DropdownMenuItem(
              value: chosen,
              enabled: false,
              child: Text(l10n.deviceOverrideMissing),
            ),
        ],
      ),
    );
  }
}
