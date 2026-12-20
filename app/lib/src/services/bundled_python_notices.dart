import 'dart:convert';
import 'dart:io';

import 'package:mintmancer/src/services/package_licenses.dart';

/// The file, in the bundled Python's folder, that the installer's payload
/// build writes the notices for everything that Python ships into.
const bundledPythonNoticesFile = 'third-party-notices.json';

/// The name of the notice shown as unavailable when the notices file can't
/// be read.
const _pythonNoticeName = 'Python';

/// The notices for everything the bundled Python ships (the Python
/// interpreter at [python]), from the notices file in its folder, in order.
/// When the file is missing or can't be read, as for a development Python,
/// one notice named Python, with a null text.
Future<List<PackageLicenseText>> readBundledPythonNotices(String python) async {
  final file = File(
    '${File(python).parent.path}${Platform.pathSeparator}'
    '$bundledPythonNoticesFile',
  );
  try {
    final notices = switch (jsonDecode(await file.readAsString())) {
      {'notices': final List<Object?> notices} => [
        for (final notice in notices)
          if (notice case {
            'name': final String name,
            'text': final String text,
          })
            PackageLicenseText(name: name, text: text),
      ],
      _ => const <PackageLicenseText>[],
    };
    if (notices.isNotEmpty) return notices;
  } on FileSystemException {
    // Unavailable.
  } on FormatException {
    // Unavailable.
  }
  return const [PackageLicenseText(name: _pythonNoticeName)];
}
