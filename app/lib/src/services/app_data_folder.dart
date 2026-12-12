import 'dart:io';

/// The folder of the App's own data (settings, Job outputs) and of the
/// Engine's log: `%LOCALAPPDATA%\MintMancer`, from [environment], the App's
/// own by default.
///
/// When `%LOCALAPPDATA%` is missing or empty, it is `MintMancer` in
/// [temporaryFolder], the system's by default, where the Engine then writes
/// its log too. The packages folder has no such fallback: see the Engine
/// starter.
Directory appDataFolder({
  Map<String, String>? environment,
  Directory? temporaryFolder,
}) {
  final localAppData = (environment ?? Platform.environment)['LOCALAPPDATA'];
  final base = localAppData == null || localAppData.isEmpty
      ? (temporaryFolder ?? Directory.systemTemp).path
      : localAppData;
  return Directory('$base${Platform.pathSeparator}MintMancer');
}
