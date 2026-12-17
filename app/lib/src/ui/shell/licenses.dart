import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/theme/app_theme.dart';

/// Notices for software the installer ships outside Packages, by the names
/// shown on the license page. Each installed Package carries its own license,
/// which the license page lists from the files the Engine names.
const _bundledNotices = <(List<String>, String)>[
  // Network code vendored in the Engine: RRDBNet from BasicSR, and SPAN from
  // the SPAN authors' fork of BasicSR, whose license file is BasicSR's.
  (['BasicSR', 'SPAN'], 'assets/licenses/BasicSR.txt'),
  (['Python'], 'assets/licenses/Python.txt'),
  // One entry for every copy the installer ships: the App's, Python's and
  // the ncnn Runtime package's.
  (['Microsoft Visual C++ runtime'], 'assets/licenses/Microsoft-VC-Redist.txt'),
];

var _registered = false;

/// Reads the installed Packages' licenses for the license page: those of the
/// Engine whose About page last opened it.
Future<List<PackageLicenseText>> Function() _packageLicenses = () async =>
    const [];

/// What the license page shows for a Package's license that is unavailable,
/// in the language of the About page that last opened it.
var _unavailable = '';

/// Adds the bundled font's license, the bundled notices and the installed
/// Packages' licenses to the license page that "Third-party licenses" opens.
/// Safe to call more than once.
void registerLicenses() {
  if (_registered) return;
  _registered = true;
  registerFontLicense();
  LicenseRegistry.addLicense(() async* {
    for (final (packages, asset) in _bundledNotices) {
      yield LicenseEntryWithLineBreaks(
        packages,
        // Read only when the license page opens: no need to keep them.
        await rootBundle.loadString(asset, cache: false),
      );
    }
  });
  LicenseRegistry.addLicense(() async* {
    for (final license in await _packageLicenses()) {
      yield LicenseEntryWithLineBreaks([
        license.package,
      ], license.text ?? _unavailable);
    }
  });
}

/// Opens the license page, with the licenses of the installed Packages that
/// [engine] knows of (see [EngineCubit.packageLicenses]), each one that is
/// unavailable shown as [unavailable].
void showThirdPartyLicenses(
  BuildContext context,
  EngineCubit engine, {
  required String unavailable,
  required String applicationName,
  required String applicationVersion,
  required String applicationLegalese,
}) {
  _packageLicenses = engine.packageLicenses;
  _unavailable = unavailable;
  showLicensePage(
    context: context,
    applicationName: applicationName,
    applicationVersion: applicationVersion,
    applicationLegalese: applicationLegalese,
  );
}
