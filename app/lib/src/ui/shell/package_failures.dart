import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';

/// What to tell the user about [failure].
String packageFailureMessage(AppLocalizations l10n, PackageFailure failure) =>
    switch (failure) {
      PackageFailure.noConnection => l10n.packageErrorNoConnection,
      PackageFailure.serverRefused => l10n.packageErrorServer,
      PackageFailure.damaged => l10n.packageErrorDamaged,
      PackageFailure.untrusted => l10n.packageErrorUntrusted,
      PackageFailure.outdated => l10n.packageErrorOutdated,
      PackageFailure.expired => l10n.packageErrorExpired,
      PackageFailure.needsNewerApp => l10n.packageErrorNeedsNewerApp,
      PackageFailure.forOlderApp => l10n.packageErrorForOlderApp,
      PackageFailure.diskFull => l10n.packageErrorDiskFull,
      PackageFailure.cantWrite => l10n.packageErrorCantWrite,
    };
