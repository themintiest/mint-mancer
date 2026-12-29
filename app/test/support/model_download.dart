import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/catalog_source.dart';

import 'app.dart';
import 'catalog_server.dart';
import 'fake_engine.dart';

const fastModelId = 'realesr-general-x4v3';
const packageFile = '$fastModelId-1.0.0.zip';

/// The fast Model, as the Engine reports it once it is installed.
final fastModel = <String, Object?>{
  ...defaultModel,
  'id': fastModelId,
  'architecture': 'srvgg',
  'runtimes': ['ncnn'],
  'package': fastModelId,
};

/// The App on a new packages folder, with a [server] that serves nothing yet.
class ModelDownload {
  ModelDownload._(this.tester, this.server, this.folder);

  static Future<ModelDownload> start(WidgetTester tester) async {
    // The test framework answers every request with 400 otherwise.
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final server = (await tester.runAsync(CatalogServer.start))!;
    return ModelDownload._(tester, server, tempFolder());
  }

  final WidgetTester tester;
  final CatalogServer server;

  /// Holds the packages folder, and the settings.
  final Directory folder;

  /// What the packages folder's path ends in, as when it is given with a
  /// trailing separator.
  var packagesFolderEnd = '';

  /// Whether the Engines started from now on never become ready.
  var enginesHang = false;

  late final engines = FakeEngines(
    () => FakeEngine(
      hangsOnHello: enginesHang,
      hello: helloResult(
        runtimes: [
          {'id': 'ncnn', 'status': 'available'},
        ],
        models: [defaultModel, if (installed.isNotEmpty) fastModel],
        packages: [
          defaultModelPackage,
          if (installed.isNotEmpty)
            {
              ...defaultModelPackage,
              'id': fastModelId,
              'version': installed.last,
            },
        ],
      ),
    ),
  );

  Directory get packages => Directory(_path('packages'));
  Directory get work => Directory(_path('work'));
  File get settings => File(_path('MintMancer/settings.json'));

  String _path(String relative) =>
      [folder.path, ...relative.split('/')].join(Platform.pathSeparator);

  /// The versions of the fast Model's Package in the packages folder.
  List<String> get installed {
    final folder = Directory(_path('packages/$fastModelId'));
    if (!folder.existsSync()) return const [];
    return [
      for (final entry in folder.listSync())
        entry.path.split(Platform.pathSeparator).last,
    ]..sort();
  }

  /// The folder a download goes through.
  Directory get downloads => Directory(_path('mintmancer-downloads'));

  /// What is left in [downloads].
  List<String> get leftovers {
    if (!downloads.existsSync()) return const [];
    return [
      for (final entry in downloads.listSync())
        entry.path.split(Platform.pathSeparator).last,
    ];
  }

  /// Serves [packages] (the fast Model by default), as
  /// [CatalogServer.publish] does.
  Future<void> publish(Future<void> Function(CatalogServer server) publish) =>
      tester.runAsync(() => publish(server));

  Future<void> openModels({
    CatalogSource? source,
    String label = 'Models',
    Size windowSize = defaultWindowSize,
  }) async {
    packages.createSync();
    await pumpApp(
      tester,
      ({required readAgain}) => engines.spawn(
        EngineLaunch(
          python: 'python.exe',
          pythonSource: LaunchSource.variable,
          packagesFolder: '${packages.path}$packagesFolderEnd',
          packagesSource: LaunchSource.variable,
        ),
      ),
      settingsFile: settings,
      workingFolder: work,
      catalogSource: source ?? server.source,
      windowSize: windowSize,
    );
    await tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text(label),
      ),
    );
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    // Progress bars never settle.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Waits for [finder], in an App whose progress bars may never settle.
  Future<void> waitFor(Finder finder) async {
    for (var i = 0; i < 1000 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(finder, findsWidgets);
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Fetches the Catalog, and opens the dialog of the Model it lists.
  Future<void> openDialog() async {
    await tap(find.text('Find Models'));
    await waitFor(find.text('Download…'));
    await tap(find.text('Download…'));
    await waitFor(find.textContaining(fastModelLicense.trim()));
  }

  Future<void> download() async {
    await openDialog();
    await tap(find.widgetWithText(FilledButton, 'Download'));
  }

  /// Until the installed Package's Engine reports it.
  Future<void> waitForInstalled() =>
      waitFor(find.widgetWithText(FilledButton, 'Installed'));
}

/// Gives work outside the test's fake clock a moment, on a screen whose
/// progress bars never settle.
Future<void> settleRealTime(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
}
