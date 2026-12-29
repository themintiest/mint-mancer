import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/catalog.dart';
import 'package:mintmancer/src/services/catalog_entry_status.dart';
import 'package:mintmancer/src/services/catalog_service.dart';
import 'package:mintmancer/src/services/diagnostics_service.dart';
import 'package:mintmancer/src/services/package_failure.dart';
import 'package:mintmancer/src/services/package_installer.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_state.dart';

export 'package:mintmancer/src/services/catalog.dart'
    show Catalog, CatalogEntry;
export 'package:mintmancer/src/services/catalog_entry_status.dart'
    show CatalogEntryStatus;
export 'package:mintmancer/src/services/package_failure.dart'
    show PackageException, PackageFailure;

/// The Packages the user can download: fetches the Catalog, and downloads
/// and installs its Packages. It uses the network only when one of its
/// methods is called, which the App does only when the user asks for it.
class PackageCatalogCubit extends Cubit<PackageCatalogState> {
  PackageCatalogCubit(this._engine, this._service, this._installer)
    : super(const PackageCatalogState()) {
    _removeLeftovers(_engine.state);
    _engineChanges = _engine.stream.listen(_removeLeftovers);
  }

  final EngineCubit _engine;
  final CatalogService _service;
  final PackageInstaller _installer;
  late final StreamSubscription<EngineState> _engineChanges;

  /// Whether what an earlier session left behind was deleted, which waits
  /// until the packages folder is known.
  var _leftoversRemoved = false;

  /// License texts already fetched, by their checksum.
  final _licenses = <String, String>{};

  DownloadCancellation? _cancellation;

  /// Whether this App can download anything at all.
  bool get enabled => _service.source.enabled;

  /// What the user can do with [entry], on [engine].
  static CatalogEntryStatus statusOf(CatalogEntry entry, EngineReady engine) =>
      catalogEntryStatus(
        entry,
        packages: engine.packages,
        runtimes: engine.runtimes,
        appVersion: appVersion,
        engineVersion: engine.engineVersion,
      );

  /// Fetches the Catalog, again when the App already has one.
  Future<void> fetchCatalog() async {
    if (!enabled ||
        state.catalog is CatalogFetching ||
        state.activity != null) {
      return;
    }
    emit(const PackageCatalogState(catalog: CatalogFetching()));
    // Whatever goes wrong, the user can try again.
    CatalogFetch result = const CatalogFetchFailed(
      PackageFailure.serverRefused,
    );
    try {
      result = CatalogFetched(await _service.fetch());
    } on PackageException catch (e) {
      result = CatalogFetchFailed(e.failure);
    } finally {
      if (!isClosed) emit(PackageCatalogState(catalog: result));
    }
  }

  /// The license texts of [entry], fetched the first time. Throws
  /// [PackageException].
  Future<String> licenseText(CatalogEntry entry) async {
    final catalog = _catalog;
    if (catalog == null) {
      throw const PackageException(PackageFailure.noConnection, 'no Catalog');
    }
    return _licenses[entry.licenseText.sha256] ??= await _service.fetchLicense(
      catalog,
      entry,
    );
  }

  /// Downloads and installs [entry]. Does nothing while another Package is
  /// being installed, or the Engine isn't ready.
  Future<void> install(CatalogEntry entry) async {
    final catalog = _catalog;
    final engine = _engine.state;
    if (catalog == null || state.activity != null || engine is! EngineReady) {
      return;
    }
    final packagesFolder = engine.launch?.packagesFolder;
    if (packagesFolder == null) return;
    final cancellation = _cancellation = DownloadCancellation();
    final total = entry.file.size;
    _show(PackageDownloading(entry.id, 0, total));
    var shown = 0;
    ({String id, PackageFailure failure})? failed;
    try {
      await _installer.install(
        catalog,
        entry,
        packagesFolder: packagesFolder,
        engineVersion: engine.engineVersion,
        cancellation: cancellation,
        onProgress: (received) {
          // At most a hundred updates for each download.
          final percent = received * 100 ~/ total;
          if (percent == shown) return;
          shown = percent;
          _show(PackageDownloading(entry.id, received, total));
        },
        onInstall: () => _show(PackageInstalling(entry.id)),
      );
    } on PackageException catch (e) {
      failed = (id: entry.id, failure: e.failure);
    } finally {
      _cancellation = null;
      if (!isClosed) {
        emit(PackageCatalogState(catalog: state.catalog, failed: failed));
      }
    }
  }

  /// Stops the download. A Package that is already being installed goes on.
  void cancelDownload() => _cancellation?.cancel();

  Catalog? get _catalog => switch (state.catalog) {
    CatalogFetched(:final catalog) => catalog,
    _ => null,
  };

  void _show(PackageActivity activity) {
    if (isClosed) return;
    emit(PackageCatalogState(catalog: state.catalog, activity: activity));
  }

  void _removeLeftovers(EngineState engine) {
    final folder = engine.launch?.packagesFolder;
    if (folder == null || _leftoversRemoved) return;
    _leftoversRemoved = true;
    PackageInstaller.removeLeftovers(folder);
  }

  @override
  Future<void> close() async {
    cancelDownload();
    unawaited(_engineChanges.cancel());
    return super.close();
  }
}
