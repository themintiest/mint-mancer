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

  /// Deletes every file of Job [jobId]: its output and its Preview, whole
  /// or partly written, named `<jobId>.<…>`. Never throws: a file that can't
  /// be deleted is left.
  void discard(String jobId) {
    try {
      for (final entity in directory.listSync()) {
        final name = entity.uri.pathSegments.last;
        if (entity is File && name.startsWith('$jobId.')) {
          try {
            entity.deleteSync();
          } on FileSystemException {
            // In use by another program; left behind.
          }
        }
      }
    } on FileSystemException {
      // The folder doesn't exist: nothing to delete.
    }
  }
}
