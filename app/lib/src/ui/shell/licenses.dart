import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mintmancer/src/theme/app_theme.dart';

/// Notices for software the installer bundles beside the App, by the names
/// shown on the license page.
const _bundledNotices = <(List<String>, String)>[
  (['PyTorch'], 'assets/licenses/PyTorch.txt'),
  // The Model's weights are published with Real-ESRGAN, under its license.
  (['Real-ESRGAN', 'RealESRGAN_x4plus'], 'assets/licenses/Real-ESRGAN.txt'),
  // Network code vendored in the Engine: RRDBNet from BasicSR, and SPAN from
  // the SPAN authors' fork of BasicSR, whose license file is BasicSR's.
  (['BasicSR', 'SPAN'], 'assets/licenses/BasicSR.txt'),
  (['Python'], 'assets/licenses/Python.txt'),
];

var _registered = false;

/// Adds the bundled font's license and the bundled notices to the license
/// page that "Third-party licenses" opens. Safe to call more than once.
void registerLicenses() {
  if (_registered) return;
  _registered = true;
  registerFontLicense();
  LicenseRegistry.addLicense(() async* {
    for (final (packages, asset) in _bundledNotices) {
      yield LicenseEntryWithLineBreaks(
        packages,
        await rootBundle.loadString(asset),
      );
    }
  });
}
