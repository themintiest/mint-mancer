import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/settings_service.dart';

export 'package:mintmancer/src/services/settings_service.dart'
    show ColorSchemePreference, LanguagePreference, Settings, WorkspaceId;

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

  /// Chooses the Device Jobs run on, by its id from the Engine; null for
  /// Automatic.
  Future<void> setDevice(String? device) =>
      _update(state.copyWith(device: () => device));

  Future<void> _update(Settings settings) async {
    if (settings == state) return;
    emit(settings);
    await _service.save(settings);
  }
}
