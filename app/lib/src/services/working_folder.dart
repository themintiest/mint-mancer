import 'dart:io';

import 'package:clock/clock.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// The folder the Engine writes Job outputs to, until they are Exported.
///
/// Everything in it is temporary. Each running copy of the App keeps its
/// outputs in its own part of the folder, which it holds locked while it
/// runs, so that one copy never deletes another's. An output is deleted once
/// the user moves on from it, the App's part goes when it closes, and parts
/// no running copy holds are deleted at startup.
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

  static const _lockName = '.lock';

  /// This App's part of the folder, once claimed.
  Directory? _own;
  RandomAccessFile? _lock;

  String get _separator => Platform.pathSeparator;

  /// How long another copy may take between making its part and locking it.
  /// A part that old with no lock file was left by a copy that stopped in
  /// between.
  static const _setUpTime = Duration(days: 1);

  /// This App's part of the folder, created and locked on first use.
  ///
  /// Throws [FileSystemException] if it can't be created or locked.
  Directory get _part {
    final own = _own;
    if (own != null) return own;
    final part = Directory(
      '${directory.absolute.path}$_separator'
      'session-$pid-${clock.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    final lock = File('${part.path}$_separator$_lockName')
        .openSync(mode: FileMode.write);
    try {
      lock.lockSync();
    } on FileSystemException {
      lock.closeSync();
      rethrow;
    }
    _lock = lock;
    return _own = part;
  }

  /// The absolute path for the output of Job [jobId], with [extension].
  ///
  /// Throws [FileSystemException] if the folder can't be created.
  String outputPath(String jobId, String extension) {
    // The App's lock keeps its part from being deleted while it runs; should
    // the part go all the same, the Job still has a folder to write to.
    final part = _part..createSync(recursive: true);
    return '${part.path}$_separator$jobId.$extension';
  }

  /// Claims this App's part of the folder, and deletes whatever is there that
  /// no running copy of the App holds: what earlier sessions left.
  void removeLeftovers() {
    final Directory own;
    final List<FileSystemEntity> entries;
    try {
      own = _part;
      entries = directory.listSync();
    } on FileSystemException {
      return; // No folder, nor a way to make one: nothing to delete.
    }
    for (final entry in entries) {
      if (entry.absolute.path == own.path) continue;
      if (entry is Directory && _isHeld(entry)) continue;
      _deleteQuietly(entry);
    }
  }

  /// Whether a running copy of the App holds [part], or may be about to: a
  /// copy makes its part a moment before it locks it.
  bool _isHeld(Directory part) {
    final lockFile = File('${part.path}$_separator$_lockName');
    if (!lockFile.existsSync()) {
      final made = part.statSync().modified;
      return clock.now().difference(made) < _setUpTime;
    }
    final RandomAccessFile lock;
    try {
      lock = lockFile.openSync(mode: FileMode.append);
    } on FileSystemException {
      return true; // Open in another copy, without sharing.
    }
    try {
      lock.lockSync();
      lock.unlockSync();
      return false;
    } on FileSystemException {
      return true;
    } finally {
      lock.closeSync();
    }
  }

  /// Deletes every file of Job [jobId] from this App's part of the folder:
  /// its output and its Preview, whole or partly written, named
  /// `<jobId>.<…>`. Never throws: a file that can't
  /// be deleted is left.
  void discard(String jobId) {
    final own = _own;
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
  void release() {
    final own = _own;
    if (own == null) return;
    _own = null;
    try {
      _lock?.closeSync();
    } on FileSystemException {
      // Closed already.
    }
    _lock = null;
    _deleteQuietly(own);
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
