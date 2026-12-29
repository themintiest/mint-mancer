import 'dart:io';
import 'dart:isolate';

import 'package:mintmancer/src/package_downloads/package_downloader.dart';
import 'package:mintmancer/src/services/catalog.dart';
import 'package:mintmancer/src/services/catalog_service.dart';
import 'package:mintmancer/src/services/disk_space.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';
import 'package:mintmancer/src/services/package_failure.dart';
import 'package:mintmancer/src/services/package_file.dart';
import 'package:mintmancer/src/services/package_manifests.dart';
import 'package:mintmancer/src/services/session_folder.dart';
import 'package:mintmancer/src/services/working_folder.dart';

export 'package:mintmancer/src/package_downloads/package_downloader.dart'
    show DownloadCancellation;

/// Downloads Packages and installs them into the packages folder.
///
/// Everything up to the last step happens in this copy of the App's part of
/// `mintmancer-downloads`, beside the packages folder and so on the same
/// volume, while the Engine goes on working. The packages folder only ever
/// changes with the Engine stopped: a whole, checked Package is renamed into
/// it, or an older one out of it, or each file of a Package downloaded again
/// replaces the one there.
class PackageInstaller {
  PackageInstaller(this._supervisor, this._catalogs, this._workingFolder);

  final EngineSupervisor _supervisor;
  final CatalogService _catalogs;
  final WorkingFolder _workingFolder;

  static final _separator = Platform.pathSeparator;

  /// Downloads the Package of [entry] in [catalog], checks it and installs
  /// it into [packagesFolder], the one the Engine was started with; the
  /// Engine is [engineVersion].
  ///
  /// Reports the bytes received to [onProgress], and then calls [onInstall]
  /// once the file is whole. From then on [cancellation] has no effect.
  /// Applying the change waits for the running Job, and restarts the Engine.
  ///
  /// Returns whether it was installed: false when it was cancelled. Throws
  /// [PackageException]. Unless it is installed, nothing is left behind.
  Future<bool> install(
    Catalog catalog,
    CatalogEntry entry, {
    required String packagesFolder,
    required String engineVersion,
    required DownloadCancellation cancellation,
    void Function(int received)? onProgress,
    void Function()? onInstall,
  }) async {
    CatalogService.checkNotExpired(catalog);
    final name = '${entry.id}-${entry.version}';
    final packages = _plainPath(packagesFolder);
    final sessions = _downloadsBeside(packages);
    try {
      final own = sessions.claim();
      final file = File('${own.path}$_separator$name.part');
      final unpacked = Directory('${own.path}$_separator$name');
      _checkDiskSpace(own, entry.file.size + entry.unpackedSize);
      await fetching(
        () => _catalogs.downloader.fetchFile(
          entry.file.url,
          file,
          size: entry.file.size,
          redirectHosts: catalog.redirectHosts,
          cancellation: cancellation,
          onProgress: onProgress,
        ),
      );
      // Cancelled after the last byte came, while the file was being written.
      if (cancellation.cancelled) return false;
      onInstall?.call();
      final expected = ExpectedPackage(
        id: entry.id,
        version: entry.version,
        unpackedSize: entry.unpackedSize,
        licenseSha256: entry.licenseText.sha256,
        engineVersion: engineVersion,
        trustedKeys: _catalogs.source.trustedKeys,
      );
      await _unpack(file, entry.file.sha256, unpacked, expected);
      await _apply(entry, unpacked, packages);
      return true;
    } on DownloadException {
      // [fetching] lets only a cancelled download through.
      return false;
    } on FileSystemException catch (e) {
      throw PackageException(
        _diskFull.contains(e.osError?.errorCode)
            ? PackageFailure.diskFull
            : PackageFailure.cantWrite,
        '${e.message} (OS error ${e.osError?.errorCode})',
      );
    } finally {
      sessions.release();
    }
  }

  /// Checks and unpacks [file] in an isolate of its own, so that hashing and
  /// decompressing a large Package never holds up the screen.
  static Future<void> _unpack(
    File file,
    String checksum,
    Directory folder,
    ExpectedPackage expected,
  ) {
    final (filePath, folderPath) = (file.path, folder.path);
    return Isolate.run(() async {
      if (await sha256OfFile(File(filePath)) != checksum) {
        throw const PackageException(
          PackageFailure.damaged,
          "the file doesn't match the Catalog's checksum",
        );
      }
      await unpackPackage(File(filePath), Directory(folderPath), expected);
    });
  }

  /// Puts the [unpacked] Package into the packages folder while the Engine
  /// is stopped, and takes its other versions out. While another copy of the
  /// App runs, whose Engine may still use them, older ones stay until the
  /// next update. A newer one always goes: the Engine would use it instead.
  ///
  /// The new version goes in before the others go out, and the Engine
  /// uses the newest, and a version that is installed already never leaves
  /// its place (see [_replaceFiles]). So whenever the App stops in between,
  /// what worked still works, and nothing has to be undone at the next start.
  Future<void> _apply(
    CatalogEntry entry,
    Directory unpacked,
    String packagesFolder,
  ) async {
    final versions = Directory('$packagesFolder$_separator${entry.id}');
    final target = Directory('${versions.path}$_separator${entry.version}');
    final result = await _supervisor.withEngineStopped(() async {
      await versions.create(recursive: true);
      if (await target.exists()) {
        await _replaceFiles(unpacked, target);
      } else {
        await _rename(unpacked, target.path);
      }
      final keepOlder = _workingFolder.anotherCopyRuns;
      for (final folders in await installedPackageFolders(packagesFolder)) {
        for (final folder in folders) {
          final version = folder.path.split(_separator).last;
          final id = folder.parent.path.split(_separator).last;
          if (id != entry.id || version == entry.version) {
            continue;
          }
          final newer = compareVersions(version, entry.version) > 0;
          if (keepOlder && !newer) continue;
          try {
            await _rename(folder, '${unpacked.path}.old-$version');
          } on FileSystemException {
            if (newer) rethrow;
            // Left behind: the Engine uses the newest version all the same.
          }
        }
      }
    });
    if (result case ChangeFailed(:final error)) {
      if (error is FileSystemException) throw error;
      throw PackageException(PackageFailure.cantWrite, '$error');
    }
  }

  /// Deletes what an App that stopped partway left behind, but nothing that
  /// another running copy is downloading or installing. Never throws.
  static void removeLeftovers(String packagesFolder) =>
      _downloadsBeside(_plainPath(packagesFolder)).removeLeftovers();

  /// [folder] with Windows' own separators and none at its end, however
  /// MINTMANCER_PACKAGES_DIR is written: paths are compared as text here, and
  /// a link followed by a separator doesn't count as one.
  static String _plainPath(String folder) {
    var path = Platform.isWindows ? folder.replaceAll('/', r'\') : folder;
    while (path.endsWith(_separator) && Directory(path).parent.path != path) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  /// The packages folder can be anywhere in a debug build, even beside the
  /// user's own Downloads folder, so the name is one only MintMancer uses.
  ///
  /// When the packages folder is a link, it goes beside the folder the link
  /// leads to, which can be on another drive: a folder can't be renamed from
  /// one drive to another.
  static SessionFolder _downloadsBeside(String packagesFolder) {
    var folder = Directory(packagesFolder);
    try {
      if (FileSystemEntity.isLinkSync(folder.path)) {
        folder = Directory(folder.resolveSymbolicLinksSync());
      }
    } on FileSystemException {
      // It leads nowhere: the install fails and says so.
    }
    return SessionFolder(
      Directory('${folder.parent.path}${_separator}mintmancer-downloads'),
    );
  }

  static void _checkDiskSpace(Directory folder, int needed) {
    final free = freeDiskSpace(folder.path);
    if (free != null && free < needed) {
      throw PackageException(
        PackageFailure.diskFull,
        '$free bytes free, $needed needed',
      );
    }
  }

  /// Moves every file of the [unpacked] Package over the one in [installed],
  /// the same version, which may still work. It never leaves its place, and
  /// each file is replaced in one step: a published version never changes, so
  /// whenever this stops partway, what worked still works.
  static Future<void> _replaceFiles(
    Directory unpacked,
    Directory installed,
  ) async {
    for (final file in await unpacked.list(recursive: true).toList()) {
      if (file is! File) continue;
      final path = file.path.substring(unpacked.path.length);
      final target = File('${installed.path}$path');
      await target.parent.create(recursive: true);
      await _rename(file, target.path);
    }
  }

  /// Renames [entity], trying for a few seconds: Windows refuses while
  /// another program, such as a virus scanner, has a file in it open.
  static Future<void> _rename(FileSystemEntity entity, String target) async {
    for (var tries = 1; ; tries++) {
      try {
        await entity.rename(target);
        return;
      } on FileSystemException {
        if (tries == 10) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  /// Windows' `ERROR_HANDLE_DISK_FULL` and `ERROR_DISK_FULL`, and `ENOSPC`.
  static const _diskFull = {39, 112, 28};
}
