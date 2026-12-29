import 'dart:io';

import 'package:clock/clock.dart';

/// A folder of temporary files, shared by every running copy of the App.
///
/// Each copy keeps its files in its own part of [directory], which it holds
/// locked while it uses it, so that one copy never deletes another's. Parts
/// no running copy holds are what earlier sessions left.
///
/// [directory] must be the App's own: [removeLeftovers] deletes whatever is
/// in it.
class SessionFolder {
  SessionFolder(this.directory);

  final Directory directory;

  static const _lockName = '.lock';

  /// How long another copy may take between making its part and locking it.
  /// A part that old with no lock file was left by a copy that stopped in
  /// between.
  static const _setUpTime = Duration(days: 1);

  static final _separator = Platform.pathSeparator;

  Directory? _own;
  RandomAccessFile? _lock;

  /// This copy's part of the folder, or null while it holds none.
  Directory? get own => _own;

  /// This copy's part of the folder, made and locked unless it is held
  /// already.
  ///
  /// Throws [FileSystemException] if it can't be made or locked.
  Directory claim() {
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

  /// Deletes this copy's part of the folder, with everything in it. Never
  /// throws.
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

  /// Whether another running copy of the App holds a part of the folder, or
  /// may be about to.
  bool get heldByAnotherCopy {
    try {
      return directory.listSync().whereType<Directory>().any(
        (part) => part.absolute.path != _own?.path && _isHeld(part),
      );
    } on FileSystemException {
      return false; // No folder: no copy has made its part.
    }
  }

  /// Deletes whatever is in the folder that no running copy of the App
  /// holds. Never throws.
  void removeLeftovers() {
    final List<FileSystemEntity> entries;
    try {
      entries = directory.listSync(followLinks: false);
    } on FileSystemException {
      return; // No folder: nothing to delete.
    }
    for (final entry in entries) {
      if (entry.absolute.path == _own?.path) continue;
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

  /// Deletes [entry], and returns whether it is gone.
  ///
  /// A file still in use can't be deleted on Windows; it goes at a later
  /// startup instead. Until then its part keeps its lock file, without which
  /// it would look like one another copy has just made.
  static bool _deleteQuietly(FileSystemEntity entry) {
    try {
      if (entry is Directory) {
        var emptied = true;
        for (final child in entry.listSync(followLinks: false)) {
          if (child.path.endsWith('$_separator$_lockName')) continue;
          if (!_deleteQuietly(child)) emptied = false;
        }
        if (!emptied) return false;
      }
      entry.deleteSync(recursive: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
