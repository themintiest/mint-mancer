import 'package:mintmancer/src/services/catalog.dart';
import 'package:mintmancer/src/services/package_manifests.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// What the user can do with an entry of the Catalog on this computer.
enum CatalogEntryStatus {
  /// It isn't installed, or what is installed is broken.
  available,

  /// An older version of it is installed.
  updatable,

  /// This version of it, or a newer one, is installed.
  installed,

  /// It needs a newer version of the App.
  needsNewerApp,

  /// None of the Runtimes it has weights for works on this computer.
  runtimeUnavailable,
}

/// The status of [entry], given the [packages] and [runtimes] the Engine
/// reported and this App's version, [appVersion].
CatalogEntryStatus catalogEntryStatus(
  CatalogEntry entry, {
  required List<InstalledPackage> packages,
  required List<Runtime> runtimes,
  required String appVersion,
}) {
  final installed = packages
      .where((package) => package.id == entry.id && package.reason == null)
      .firstOrNull;
  if (installed != null &&
      compareVersions(installed.version, entry.version) >= 0) {
    return CatalogEntryStatus.installed;
  }
  if (compareVersions(appVersion, entry.minAppVersion) < 0) {
    return CatalogEntryStatus.needsNewerApp;
  }
  if (!runtimes.any((r) => r.available && entry.runtimes.contains(r.id))) {
    return CatalogEntryStatus.runtimeUnavailable;
  }
  return installed == null
      ? CatalogEntryStatus.available
      : CatalogEntryStatus.updatable;
}
