import 'dart:io';

/// The folder of the App's own data (settings, Job outputs) and of the
/// Engine's log: `%LOCALAPPDATA%\MintMancer`, from [environment], the App's
/// own by default.
///
/// When `%LOCALAPPDATA%` is missing, empty or not an absolute path, it is
/// `MintMancer` in [temporaryFolder], the system's by default, where the
/// Engine then writes its log too. A relative path would name one folder for
/// the App and another for the Engine, which starts in its Python's folder.
/// The packages folder has no such fallback: see the Engine starter.
Directory appDataFolder({
  Map<String, String>? environment,
  Directory? temporaryFolder,
}) {
  final localAppData = (environment ?? Platform.environment)['LOCALAPPDATA'];
  final base = localAppData != null && Directory(localAppData).isAbsolute
      ? localAppData
      : (temporaryFolder ?? Directory.systemTemp).path;
  return Directory('$base${Platform.pathSeparator}MintMancer');
}
