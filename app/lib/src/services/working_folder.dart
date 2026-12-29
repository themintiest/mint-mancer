import 'dart:io';

import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/app_data_folder.dart';
import 'package:mintmancer/src/services/session_folder.dart';

/// The folder the Engine writes Job outputs to, until they are Exported.
///
/// Everything in it is temporary. Each running copy of the App keeps its
/// outputs in its own part of the folder, which it holds locked while it
/// runs, so that one copy never deletes another's. An output is deleted once
/// the user moves on from it, the App's part goes when it closes, and parts
/// no running copy holds are deleted at startup.
class WorkingFolder {
  WorkingFolder(Directory directory) : _sessions = SessionFolder(directory);

  /// `%LOCALAPPDATA%\MintMancer\work`.
  /// See [appDataFolder] for when it is elsewhere.
  static Directory defaultDirectory() =>
      Directory('${appDataFolder().path}${Platform.pathSeparator}work');

  final SessionFolder _sessions;

  static final _separator = Platform.pathSeparator;

  /// The absolute path for the output of Job [jobId], with [extension].
  ///
  /// Throws [FileSystemException] if the folder can't be created.
  String outputPath(String jobId, String extension) {
    // The App's lock keeps its part from being deleted while it runs; should
    // the part go all the same, the Job still has a folder to write to.
    final part = _sessions.claim()..createSync(recursive: true);
    return '${part.path}$_separator$jobId.$extension';
  }

  /// Whether another copy of the App is running: each holds its part of the
  /// folder from its start.
  bool get anotherCopyRuns => _sessions.heldByAnotherCopy;

  /// Claims this App's part of the folder, and deletes whatever is there that
  /// no running copy of the App holds: what earlier sessions left.
  void removeLeftovers() {
    try {
      _sessions.claim();
    } on FileSystemException {
      return; // No folder, nor a way to make one: nothing to delete.
    }
    _sessions.removeLeftovers();
  }

  /// Deletes every file of Job [jobId] from this App's part of the folder:
  /// its output and its Preview, whole or partly written, named
  /// `<jobId>.<…>`. Never throws: a file that can't be deleted is left.
  void discard(String jobId) {
    final own = _sessions.own;
    if (own == null) return;
    try {
      for (final entity in own.listSync()) {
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
  /// The copy goes to a temporary file beside [destination] first and takes
  /// its place only once it is whole, so a copy that fails partway (a full
  /// or unplugged drive) leaves any earlier file there untouched.
  ///
  /// Throws [FileSystemException] if it can't.
  Future<void> export(JobOutput output, String destination) async {
    final partial = File('$destination.$pid.part');
    try {
      await File(output.outputPath).copy(partial.path);
      await partial.rename(destination);
    } on FileSystemException {
      try {
        if (partial.existsSync()) partial.deleteSync();
      } on FileSystemException {
        // Nothing more can be done about it.
      }
      rethrow;
    }
  }

  /// Deletes this App's part of the folder, with every output in it, as the
  /// App closes.
  void release() => _sessions.release();
}
