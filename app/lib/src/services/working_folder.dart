import 'dart:io';

import 'package:mintmancer/src/services/protocol_types.dart';

/// The folder the Engine writes Job outputs to, until they are Exported.
///
/// Everything in it is temporary: an output is deleted once the user moves on
/// from it, and whatever an earlier session left behind is deleted at
/// startup.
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

  /// Copies [output] to [destination], replacing any file there.
  ///
  /// Throws [FileSystemException] if it can't.
  Future<void> export(JobOutput output, String destination) =>
      File(output.outputPath).copy(destination);

  /// Deletes everything in the folder, except the entries whose names start
  /// with [keepPrefix].
  void clear({String? keepPrefix}) {
    final List<FileSystemEntity> entries;
    try {
      entries = directory.listSync();
    } on FileSystemException {
      return; // No folder: nothing to delete.
    }
    for (final entry in entries) {
      final name = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      if (keepPrefix != null && name.startsWith(keepPrefix)) continue;
      _deleteQuietly(entry);
    }
  }

  /// A file still in use can't be deleted on Windows; it goes at the next
  /// startup instead.
  static void _deleteQuietly(FileSystemEntity entry) {
    try {
      entry.deleteSync(recursive: true);
    } on FileSystemException {
      // See above.
    }
  }
}
