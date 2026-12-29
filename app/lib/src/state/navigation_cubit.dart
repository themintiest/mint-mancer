import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

/// A page the navigation rail leads to.
sealed class Destination {
  const Destination();
}

/// A Workspace.
final class WorkspaceDestination extends Destination {
  const WorkspaceDestination(this.workspace);

  final WorkspaceId workspace;

  @override
  bool operator ==(Object other) =>
      other is WorkspaceDestination && other.workspace == workspace;

  @override
  int get hashCode => workspace.hashCode;
}

/// The Models page.
final class ModelsDestination extends Destination {
  const ModelsDestination();
}

/// The Settings page.
final class SettingsDestination extends Destination {
  const SettingsDestination();
}

/// The About page.
final class AboutDestination extends Destination {
  const AboutDestination();
}

/// The page the App shows. It opens in the last-used Workspace; the other
/// pages never count as last used.
class NavigationCubit extends Cubit<Destination> {
  NavigationCubit(this._settings)
    : super(WorkspaceDestination(_settings.state.lastWorkspace));

  final SettingsCubit _settings;

  /// Shows [workspace] and remembers it for the next launch.
  Future<void> showWorkspace(WorkspaceId workspace) async {
    emit(WorkspaceDestination(workspace));
    await _settings.setLastWorkspace(workspace);
  }

  void showModels() => emit(const ModelsDestination());

  void showSettings() => emit(const SettingsDestination());

  void showAbout() => emit(const AboutDestination());
}
