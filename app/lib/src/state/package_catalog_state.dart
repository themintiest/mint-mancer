import 'package:mintmancer/src/services/catalog.dart';
import 'package:mintmancer/src/services/package_failure.dart';

/// The Catalog, as far as the App has fetched it, and the Package it is
/// downloading or installing.
class PackageCatalogState {
  const PackageCatalogState({
    this.catalog = const CatalogNotFetched(),
    this.activity,
    this.failed,
  });

  final CatalogFetch catalog;

  /// What the App is doing with a Package; null when nothing. It handles one
  /// at a time.
  final PackageActivity? activity;

  /// The id of the last Package that couldn't be installed, and why; null
  /// once the user tries again.
  final ({String id, PackageFailure failure})? failed;
}

/// Whether the App has the Catalog.
sealed class CatalogFetch {
  const CatalogFetch();
}

/// The user hasn't asked for it yet.
class CatalogNotFetched extends CatalogFetch {
  const CatalogNotFetched();
}

class CatalogFetching extends CatalogFetch {
  const CatalogFetching();
}

class CatalogFetched extends CatalogFetch {
  const CatalogFetched(this.catalog);

  final Catalog catalog;
}

class CatalogFetchFailed extends CatalogFetch {
  const CatalogFetchFailed(this.failure);

  final PackageFailure failure;
}

/// What the App is doing with the Package [id].
sealed class PackageActivity {
  const PackageActivity(this.id);

  final String id;
}

class PackageDownloading extends PackageActivity {
  const PackageDownloading(super.id, this.received, this.total);

  /// In bytes.
  final int received;
  final int total;

  double get fraction => total == 0 ? 0 : received / total;
}

/// It is downloaded: it is being checked and unpacked, or waits for the
/// running Job, or the Engine restarts with it. It can't be cancelled.
class PackageInstalling extends PackageActivity {
  const PackageInstalling(super.id);
}
