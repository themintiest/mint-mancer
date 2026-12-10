import 'dart:io';

/// The folder the Engine writes Job outputs to, until they are Exported.
class WorkingFolder {
  WorkingFolder(this.directory);

  /// `%LOCALAPPDATA%\MintMancer\work`.
  static Directory defaultDirectory() {
    final base =
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return Directory(
      '$base${Platform.pathSeparator}MintMancer'
      '${Platform.pathSeparator}work',
    );
  }

  final Directory directory;

  /// The absolute path for the output of Job [jobId], with [extension]. Creates
  /// the folder if it doesn't exist yet.
  ///
  /// Throws [FileSystemException] if the folder can't be created.
  String outputPath(String jobId, String extension) {
    directory.createSync(recursive: true);
    return '${directory.absolute.path}${Platform.pathSeparator}'
        '$jobId.$extension';
  }
}
