import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/settings_service.dart';

export 'package:mintmancer/src/services/settings_service.dart'
    show
        ColorSchemePreference,
        LanguagePreference,
        SavedDevice,
        Settings,
        WorkspaceId;

/// The user's preferences. Every change applies at once and is saved.
class SettingsCubit extends Cubit<Settings> {
  SettingsCubit(this._service, super.initial);

  /// Loads the saved settings, or the defaults if there are none.
  static Future<SettingsCubit> load(SettingsService service) async =>
      SettingsCubit(service, await service.load());

  final SettingsService _service;

  Future<void> setLanguage(LanguagePreference language) =>
      _update(state.copyWith(language: language));

  Future<void> setColorScheme(ColorSchemePreference colorScheme) =>
      _update(state.copyWith(colorScheme: colorScheme));

  /// Remembers [workspace] as the one the App opens in next time.
  Future<void> setLastWorkspace(WorkspaceId workspace) =>
      _update(state.copyWith(lastWorkspace: workspace));

  /// Chooses the Device Jobs run on; null for Automatic.
  Future<void> setDevice(Device? device) => _update(
    state.copyWith(
      device: () => device == null ? null : SavedDevice.of(device),
    ),
  );

  /// Chooses the Model that Jobs of the Task [task] run with.
  Future<void> setModel(String task, String model) =>
      _update(state.copyWith(models: {...state.models, task: model}));

  Future<void> _update(Settings settings) async {
    if (settings == state) return;
    emit(settings);
    await _service.save(settings);
  }
}
