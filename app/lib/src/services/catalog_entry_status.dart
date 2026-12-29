import 'package:mintmancer/src/services/catalog.dart';
import 'package:mintmancer/src/services/package_manifests.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// What the user can do with an entry of the Catalog on this computer.
enum CatalogEntryStatus {
  /// It isn't installed, or what is installed is broken.
  available,

  /// An older version of it is installed.
  updatable,

  /// This version of it is installed.
  installed,

  /// A newer version of it is installed, which this one can replace.
  replaceable,

  /// A newer version of it is installed, and this one can't be used here.
  newerInstalled,

  /// It needs a newer version of the App, or of the App's Engine.
  needsNewerApp,

  /// It works only with an older Engine than this App's.
  forOlderApp,

  /// None of the Runtimes it has weights for works on this computer.
  runtimeUnavailable,
}

/// The status of [entry], given the [packages] and [runtimes] the Engine
/// reported, this App's version, [appVersion], and its Engine's,
/// [engineVersion].
CatalogEntryStatus catalogEntryStatus(
  CatalogEntry entry, {
  required List<InstalledPackage> packages,
  required List<Runtime> runtimes,
  required String appVersion,
  required String engineVersion,
}) {
  final installed = packages
      .where((package) => package.id == entry.id && package.reason == null)
      .firstOrNull;
  final order = installed == null
      ? null
      : compareVersions(installed.version, entry.version);
  if (order == 0) return CatalogEntryStatus.installed;
  final obstacle = _obstacle(entry, runtimes, appVersion, engineVersion);
  return switch (order) {
    null => obstacle ?? CatalogEntryStatus.available,
    < 0 => obstacle ?? CatalogEntryStatus.updatable,
    _ when obstacle == null => CatalogEntryStatus.replaceable,
    _ => CatalogEntryStatus.newerInstalled,
  };
}

/// Why [entry] can't be used on this computer, or null when it can.
CatalogEntryStatus? _obstacle(
  CatalogEntry entry,
  List<Runtime> runtimes,
  String appVersion,
  String engineVersion,
) {
  if (compareVersions(appVersion, entry.minAppVersion) < 0 ||
      entry.compatibleEngine.needsNewer(engineVersion)) {
    return CatalogEntryStatus.needsNewerApp;
  }
  if (entry.compatibleEngine.needsOlder(engineVersion)) {
    return CatalogEntryStatus.forOlderApp;
  }
  if (!runtimes.any((r) => r.available && entry.runtimes.contains(r.id))) {
    return CatalogEntryStatus.runtimeUnavailable;
  }
  return null;
}
