import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/catalog_service.dart';
import 'package:mintmancer/src/services/catalog_source.dart';
import 'package:mintmancer/src/services/diagnostics_service.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';
import 'package:mintmancer/src/services/package_installer.dart';
import 'package:mintmancer/src/services/settings_service.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';
import 'package:mintmancer/src/services/working_folder.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/mintmancer_app.dart';

import 'fake_engine.dart';

/// A settings file in a new temporary folder, deleted after the test. The
/// file itself doesn't exist yet, nor does its parent folder.
File tempSettingsFile() =>
    File('${tempFolder().path}/MintMancer/settings.json');

/// A new, empty temporary folder, deleted after the test.
///
/// Windows refuses to delete a file that is still open, as an image file can
/// be while the canvas reads it; such a folder is left to the system's
/// temporary-file cleanup rather than failing the test.
Directory tempFolder() {
  final dir = Directory.systemTemp.createTempSync('mintmancer_test_');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // Still in use; see above.
    }
  });
  return dir;
}

/// The home folder the App sees in tests.
const testHomeFolder = r'C:\Users\Test';

/// The Windows version the App sees in tests, as Dart reports it.
const testWindowsVersion = '"Windows 10 Pro" 10.0 (Build 19045)';

/// An Engine that starts but never answers, so the App stays in "starting".
Future<EngineProcess> silentEngine({bool readAgain = true}) =>
    Completer<EngineProcess>().future;

/// The App window's default size.
const defaultWindowSize = Size(1280, 800);

/// The smallest the App's window can be.
const minimumWindowSize = Size(900, 600);

/// Pumps the whole App in a window of [windowSize], loading its settings from
/// [settingsFile] (a new temporary one by default), and returns its
/// [SettingsCubit]. The Engine's log is read from [logFolder], an empty
/// temporary folder by default, the home folder is [homeFolder], with the
/// short form [homeFolderShortForm], none by default, and the Windows version
/// is [windowsVersion]. Job outputs go to [workingFolder], a new temporary
/// folder by default.
///
/// The Engine's running time is timed with [engineStopwatch], by default one
/// that follows the test's fake clock. [onSupervisor] receives the App's
/// [EngineSupervisor], for a test to make the planned changes that no screen
/// makes yet.
///
/// The App downloads Models from [catalogSource]; without one, as in an App
/// that trusts no key, it can't download any.
///
/// Pass `settle: false` when the screen animates without end, such as a
/// spinner.
Future<SettingsCubit> pumpApp(
  WidgetTester tester,
  EngineStarter start, {
  File? settingsFile,
  Directory? logFolder,
  Directory? workingFolder,
  String homeFolder = testHomeFolder,
  String? homeFolderShortForm,
  String windowsVersion = testWindowsVersion,
  bool settle = true,
  Size windowSize = defaultWindowSize,
  Stopwatch Function()? engineStopwatch,
  void Function(EngineSupervisor supervisor)? onSupervisor,
  CatalogSource? catalogSource,
}) async {
  tester.view.physicalSize = windowSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final service = SettingsService(settingsFile ?? tempSettingsFile());
  final settings = (await tester.runAsync(() => SettingsCubit.load(service)))!;
  final supervisor = EngineSupervisor(
    start,
    stopwatch: engineStopwatch ?? clock.stopwatch,
  );
  onSupervisor?.call(supervisor);
  final engine = EngineCubit(supervisor);
  final catalogs = CatalogService(
    catalogSource ?? CatalogSource(url: Uri(), trustedKeys: const []),
    acceptedFile: File('${service.file.parent.path}/catalog-accepted.json'),
  );
  final diagnostics = DiagnosticsService(
    logFolder: logFolder ?? tempFolder(),
    homeFolder: homeFolder,
    homeFolderShortForm: homeFolderShortForm,
    windowsVersion: windowsVersion,
  );
  await tester.pumpWidget(
    MintMancerApp(
      engineCubit: engine,
      jobQueueCubit: JobQueueCubit(
        engine,
        supervisor,
        WorkingFolder(workingFolder ?? tempFolder()),
        settings,
      ),
      packageCatalogCubit: PackageCatalogCubit(
        engine,
        catalogs,
        PackageInstaller(supervisor, catalogs),
      ),
      settingsCubit: settings,
      diagnosticsCubit: DiagnosticsCubit(diagnostics, engine),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  return settings;
}

/// Pumps until the App's Engine starter has started [engine] through
/// [FakeEngine.spawn], then lets the handshake finish. The starter reads the
/// packages folder first, which is real I/O, outside the test's fake clock.
Future<void> pumpUntilSpawned(WidgetTester tester, FakeEngine engine) async {
  for (var i = 0; i < 200 && engine.arguments == null; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(
    engine.arguments,
    isNotNull,
    reason: 'the App never started the Engine',
  );
  await tester.pumpAndSettle();
}

/// Changes the language as the Settings screen does, waits for the settings
/// file to be written, and lets the App rebuild.
Future<void> setLanguage(
  WidgetTester tester,
  SettingsCubit settings,
  LanguagePreference language,
) async {
  await tester.runAsync(() => settings.setLanguage(language));
  await tester.pumpAndSettle();
}

/// Changes the color scheme as the Settings screen does, waits for the
/// settings file to be written, and lets the App rebuild.
Future<void> setColorScheme(
  WidgetTester tester,
  SettingsCubit settings,
  ColorSchemePreference colorScheme,
) async {
  await tester.runAsync(() => settings.setColorScheme(colorScheme));
  await tester.pumpAndSettle();
}

/// Removes the App, as when it exits, so that it can be pumped again.
Future<void> closeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

/// Drags [paths] over the window and drops them, as Windows does.
///
/// Pass `settle: false` when the screen animates without end, such as a
/// spinner.
Future<void> dropFiles(
  WidgetTester tester,
  List<String> paths, {
  bool settle = true,
}) async {
  await dragFilesOver(tester);
  await _sendDropEvent(tester, 'performOperation', paths);
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

/// Drags files over the window without dropping them.
Future<void> dragFilesOver(WidgetTester tester) async {
  await _sendDropEvent(tester, 'entered', <double>[400, 300]);
  await tester.pump();
}

/// Drags files out of the window again.
Future<void> dragFilesAway(WidgetTester tester) async {
  await _sendDropEvent(tester, 'exited', null);
  await tester.pump();
}

Future<void> _sendDropEvent(
  WidgetTester tester,
  String method,
  Object? arguments,
) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
  'desktop_drop',
  const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
  (_) {},
);

/// Makes the Windows "Open" dialog return [path], or be cancelled when [path]
/// is null. Returns the calls the App makes to open it.
List<MethodCall> answerOpenDialog(WidgetTester tester, String? path) =>
    answerFileDialogs(tester, open: path);

/// Makes the Windows "Open" dialog return [open] and the "Save as" dialog
/// return [save]; each is cancelled when its path is null. Returns the calls
/// the App makes to open them.
List<MethodCall> answerFileDialogs(
  WidgetTester tester, {
  String? open,
  String? save,
}) {
  const channel = MethodChannel('plugins.flutter.io/file_selector');
  final calls = <MethodCall>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    return switch (call.method) {
      'getSavePath' => save,
      _ => open == null ? null : [open],
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return calls;
}

/// Pumps until [done], then lets the App settle. Between pumps, work the App
/// does outside the test's fake clock, such as copying a file, goes on in real
/// time, however long it takes. Fails with [reason] if [done] never comes.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  required String reason,
}) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(done(), isTrue, reason: reason);
  await tester.pumpAndSettle();
}

/// Pumps until [finder] finds something: what the App shows once work outside
/// the test's fake clock is done. See [pumpUntil].
Future<void> pumpUntilFound(WidgetTester tester, Finder finder) => pumpUntil(
  tester,
  () => finder.evaluate().isNotEmpty,
  reason: 'never found: $finder',
);

/// Gives file work the App shouldn't be doing a moment to show, before a test
/// checks that nothing changed.
///
/// The work may take longer than this. To wait for work the App does do, use
/// [pumpUntilFound] or [pumpUntil].
Future<void> settleFiles(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }
}
