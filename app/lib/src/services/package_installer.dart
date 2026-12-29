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

export 'package:mintmancer/src/package_downloads/package_downloader.dart'
    show DownloadCancellation;

/// Downloads Packages and installs them into the packages folder.
///
/// Everything up to the last step happens in `downloads` and `installing`,
/// beside the packages folder and so on the same volume, while the Engine
/// goes on working. The packages folder only ever changes by renaming a
/// whole, checked Package into it, or an older one out of it, with the
/// Engine stopped.
class PackageInstaller {
  PackageInstaller(this._supervisor, this._catalogs);

  final EngineSupervisor _supervisor;
  final CatalogService _catalogs;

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
    final name = '${entry.id}-${entry.version}';
    final downloads = _beside(packagesFolder, 'downloads');
    final installing = _beside(packagesFolder, 'installing');
    final file = File('${downloads.path}$_separator$name.part');
    final unpacked = Directory('${installing.path}$_separator$name');
    try {
      await downloads.create(recursive: true);
      _checkDiskSpace(downloads, entry.file.size + entry.unpackedSize);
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
      onInstall?.call();
      final expected = ExpectedPackage(
        id: entry.id,
        version: entry.version,
        unpackedSize: entry.unpackedSize,
        licenseSha256: entry.licenseText.sha256,
        engineVersion: engineVersion,
        trustedKeys: _catalogs.source.trustedKeys,
      );
      await _deleteFolder(unpacked);
      await _unpack(file, entry.file.sha256, unpacked, expected);
      await _apply(entry, unpacked, packagesFolder);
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
      await _deleteFolder(downloads);
      await _deleteFolder(installing);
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
  /// is stopped, and takes its older versions out.
  ///
  /// The new version goes in before the older ones go out, and the Engine
  /// uses the newest: whenever the App stops in between, the packages folder
  /// holds whole Packages only, so nothing has to be undone at the next
  /// start.
  Future<void> _apply(
    CatalogEntry entry,
    Directory unpacked,
    String packagesFolder,
  ) async {
    final versions = Directory('$packagesFolder$_separator${entry.id}');
    final target = Directory('${versions.path}$_separator${entry.version}');
    final result = await _supervisor.withEngineStopped(() async {
      await versions.create(recursive: true);
      // The same version, when it is installed but broken.
      if (await target.exists()) {
        await _rename(target, '${unpacked.path}.replaced');
      }
      await _rename(unpacked, target.path);
      for (final folders in await installedPackageFolders(packagesFolder)) {
        for (final folder in folders) {
          final version = folder.path.split(_separator).last;
          if (folder.parent.path != versions.path || version == entry.version) {
            continue;
          }
          try {
            await _rename(folder, '${unpacked.path}.old-$version');
          } on FileSystemException {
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

  /// Deletes what an App that stopped partway left in `downloads` and
  /// `installing`. Never throws.
  static Future<void> removeLeftovers(String packagesFolder) async {
    await _deleteFolder(_beside(packagesFolder, 'downloads'));
    await _deleteFolder(_beside(packagesFolder, 'installing'));
  }

  static Directory _beside(String packagesFolder, String name) =>
      Directory('${Directory(packagesFolder).parent.path}$_separator$name');

  static void _checkDiskSpace(Directory folder, int needed) {
    final free = freeDiskSpace(folder.path);
    if (free != null && free < needed) {
      throw PackageException(
        PackageFailure.diskFull,
        '$free bytes free, $needed needed',
      );
    }
  }

  /// Renames [folder], trying for a few seconds: Windows refuses while
  /// another program, such as a virus scanner, has a file in it open.
  static Future<void> _rename(Directory folder, String target) async {
    for (var tries = 1; ; tries++) {
      try {
        await folder.rename(target);
        return;
      } on FileSystemException {
        if (tries == 10) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  static Future<void> _deleteFolder(Directory folder) async {
    try {
      if (await folder.exists()) await folder.delete(recursive: true);
    } on FileSystemException {
      // In use by another program; deleted at the next start.
    }
  }

  /// Windows' `ERROR_HANDLE_DISK_FULL` and `ERROR_DISK_FULL`, and `ENOSPC`.
  static const _diskFull = {39, 112, 28};
}
