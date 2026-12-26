import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/packages.dart';

void main() {
  Future<void> pumpAbout(
    WidgetTester tester, {
    List<Map<String, Object?>> packages = const [defaultModelPackage],
    List<Map<String, Object?>> models = const [defaultModel],
  }) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpApp(
      tester,
      FakeEngine(
        hello: helloResult(packages: packages, models: models),
      ).start,
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('About'),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('the version shown is the version in pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([^+\s]+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(appVersion, version);
  });

  for (final name in ['LICENSE', 'LICENSE-ADDITIONAL-PERMISSION.md']) {
    test('the bundled $name is the repository’s', () {
      expect(
        File('assets/legal/$name').readAsStringSync(),
        File('../$name').readAsStringSync(),
      );
    });
  }

  testWidgets('shows the App, its version and the legal notices', (
    tester,
  ) async {
    await pumpAbout(tester);

    expect(
      find.image(const AssetImage('assets/logo/app_icon.png')),
      findsOneWidget,
    );
    expect(find.text('MintMancer'), findsOneWidget);
    expect(find.text('Version 1.0.0'), findsOneWidget);
    expect(
      find.text('AI image upscaling that runs entirely on your computer.'),
      findsOneWidget,
    );
    expect(find.text('© 2026 The MintMancer contributors'), findsOneWidget);
    expect(find.textContaining('ABSOLUTELY NO WARRANTY'), findsOneWidget);
    expect(
      find.textContaining('version 3 or (at your option) any later version'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'NVIDIA CUDA and Microsoft Visual C++ runtime libraries',
      ),
      findsOneWidget,
    );
    expect(find.text('View license'), findsOneWidget);
    expect(find.text('Third-party licenses'), findsOneWidget);
  });

  testWidgets('View license shows the GPL with the additional permissions', (
    tester,
  ) async {
    await pumpAbout(tester);

    await tester.tap(find.text('View license'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text('GNU General Public License v3.0'), findsOneWidget);
    final text = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.textContaining('GNU GENERAL PUBLIC LICENSE'),
    );
    final shown = tester.widget<Text>(text).data!;
    expect(shown, contains('GNU GENERAL PUBLIC LICENSE'));
    expect(shown, contains('Version 3, 29 June 2007'));
    expect(
      shown,
      contains('Additional permissions under GNU GPL version 3 section 7'),
    );
    expect(shown, contains('combining it with the NVIDIA CUDA libraries'));
    expect(
      shown,
      contains('combining it with the Microsoft Visual C++ runtime libraries'),
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  /// Lets the license page read the licenses, which happens outside the
  /// test's fake clock, until no progress indicator is left.
  Future<void> letLicensesLoad(WidgetTester tester) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (i >= 5 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
  }

  Future<void> openThirdPartyLicenses(WidgetTester tester) async {
    await tester.tap(find.text('Third-party licenses'));
    await letLicensesLoad(tester);
  }

  testWidgets('Third-party licenses lists the bundled notices', (tester) async {
    await pumpAbout(tester, packages: const [], models: const []);

    await openThirdPartyLicenses(tester);

    // Flutter adds the Dart packages' licenses in a real build only.
    expect(find.byType(LicensePage), findsOneWidget);
    for (final package in [
      'BasicSR',
      'SPAN',
      'Be Vietnam Pro',
      'Python',
      'Microsoft Visual C++ runtime',
    ]) {
      expect(find.text(package), findsWidgets, reason: package);
    }
    // Packages carry these now: About lists them from the installed ones.
    for (final package in ['PyTorch', 'Real-ESRGAN', 'RealESRGAN_x4plus']) {
      expect(find.text(package), findsNothing, reason: package);
    }
  });

  /// Pumps the App on a fake Engine started as the App starts the Engine,
  /// with the Python at [python], and opens About.
  Future<void> pumpAboutWithPython(WidgetTester tester, String python) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final engine = FakeEngine(
      hello: helloResult(packages: const [], models: const []),
    );
    await pumpApp(
      tester,
      engineProcessStarter(
        environment: {
          'LOCALAPPDATA': tempFolder().path,
          'MINTMANCER_PACKAGES_DIR': tempFolder().path,
          'MINTMANCER_ENGINE_PYTHON': python,
        },
        release: false,
        readRuntimePackages: readRuntimePackages,
        spawn: engine.spawn,
      ),
      settle: false,
    );
    await pumpUntilSpawned(tester, engine);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('About'),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Third-party licenses lists the notices next to the bundled '
      'Python', (tester) async {
    final python = tempFolder();
    final separator = Platform.pathSeparator;
    File('${python.path}${separator}third-party-notices.json')
        .writeAsStringSync(
          jsonEncode({
            'notices': [
              {'name': 'Python', 'text': 'PSF license text'},
              {'name': 'libffi', 'text': 'libffi license text'},
              {'name': 'numpy', 'text': 'numpy license text'},
            ],
          }),
        );
    await pumpAboutWithPython(tester, '${python.path}${separator}python.exe');

    await openThirdPartyLicenses(tester);

    for (final (name, text) in [
      ('Python', 'PSF license text'),
      ('libffi', 'libffi license text'),
      ('numpy', 'numpy license text'),
    ]) {
      await tester.tap(find.text(name));
      await letLicensesLoad(tester);
      expect(find.textContaining(text), findsOneWidget, reason: name);
    }
  });

  for (final (problem, content) in [
    ('missing', null),
    ('malformed', '{not json'),
    ('without notices', '{"notices": []}'),
  ]) {
    testWidgets('with the bundled Python’s notices file $problem, Python is '
        'listed as unavailable', (tester) async {
      final python = tempFolder();
      final separator = Platform.pathSeparator;
      if (content != null) {
        File('${python.path}${separator}third-party-notices.json')
            .writeAsStringSync(content);
      }
      await pumpAboutWithPython(tester, '${python.path}${separator}python.exe');

      await openThirdPartyLicenses(tester);

      await tester.tap(find.text('Python'));
      await letLicensesLoad(tester);
      expect(find.text('License file unavailable.'), findsOneWidget);
    });
  }

  testWidgets('Third-party licenses lists each installed Package’s license', (
    tester,
  ) async {
    final folder = tempFolder();
    final ncnnLicense = File('${folder.path}${Platform.pathSeparator}ncnn.txt')
      ..writeAsStringSync('Tencent ncnn license text');
    final modelLicense = File(
      '${folder.path}${Platform.pathSeparator}realesrgan.txt',
    )..writeAsStringSync('Real-ESRGAN license text');
    await pumpAbout(
      tester,
      models: [
        {
          ...defaultModel,
          'license': {
            'id': 'BSD-3-Clause',
            'files': [modelLicense.path],
          },
        },
      ],
      packages: [
        {
          'id': 'ncnn',
          'version': '1.0.20250503',
          'kind': 'runtime',
          'license': {
            'id': 'BSD-3-Clause',
            'files': [ncnnLicense.path],
          },
          'status': 'ok',
        },
        {
          'id': 'realesrgan-x4plus',
          'version': '1.0.0',
          'kind': 'model',
          'license': {
            'id': 'BSD-3-Clause',
            'files': [modelLicense.path],
          },
          'status': 'ok',
        },
      ],
    );

    await openThirdPartyLicenses(tester);

    expect(find.text('ncnn'), findsOneWidget);
    expect(find.text('realesrgan-x4plus'), findsOneWidget);
    // Each Model's own license, under its id.
    expect(find.text('RealESRGAN_x4plus'), findsOneWidget);

    await tester.tap(find.text('ncnn'));
    await letLicensesLoad(tester);
    expect(find.textContaining('Tencent ncnn license text'), findsOneWidget);
  });

  testWidgets('with the ncnn Runtime package\'s copy of Microsoft\'s terms, '
      'the Microsoft Visual C++ runtime is listed once', (tester) async {
    // The ncnn Runtime package carries Microsoft's terms for the Visual C++
    // runtime DLLs it bundles, in the same text as the App's notice.
    final folder = tempFolder();
    final ncnnLicense = File('${folder.path}${Platform.pathSeparator}ncnn.txt')
      ..writeAsStringSync('Tencent ncnn license text');
    final microsoftTerms =
        File('${folder.path}${Platform.pathSeparator}Microsoft-VC-Redist.txt')
          ..writeAsBytesSync(
            File('assets/licenses/Microsoft-VC-Redist.txt').readAsBytesSync(),
          );
    await pumpAbout(
      tester,
      packages: [
        {
          'id': 'ncnn',
          'version': '1.0.20261020',
          'kind': 'runtime',
          'license': {
            'id':
                'BSD-3-Clause AND BSD-2-Clause AND Zlib AND '
                'LicenseRef-Microsoft-VC-Redist',
            'files': [ncnnLicense.path, microsoftTerms.path],
          },
          'status': 'ok',
        },
      ],
    );

    await openThirdPartyLicenses(tester);

    expect(find.text('Microsoft Visual C++ runtime'), findsOneWidget);
    expect(find.text('ncnn'), findsOneWidget);
    await tester.tap(find.text('ncnn'));
    await letLicensesLoad(tester);
    expect(find.textContaining('Tencent ncnn license text'), findsOneWidget);
    expect(
      find.textContaining('MintMancer redistributes these files'),
      findsOneWidget,
    );
    // Each file and each clause of Microsoft's terms is a paragraph of its own.
    expect(find.text('vcruntime140_1.dll'), findsOneWidget);
    expect(find.text('MICROSOFT SOFTWARE LICENSE TERMS'), findsOneWidget);
  });

  testWidgets('a broken installed Package is still listed, its license '
      'unavailable', (tester) async {
    await pumpAbout(
      tester,
      packages: [
        {
          'id': 'span-nomos8k-otf-medium',
          'version': '1.0.0',
          'status': 'broken',
          'reason': {'code': 'invalid_manifest', 'params': <String, Object?>{}},
        },
      ],
    );

    await openThirdPartyLicenses(tester);
    await tester.tap(find.text('span-nomos8k-otf-medium'));
    await letLicensesLoad(tester);

    expect(find.text('License file unavailable.'), findsOneWidget);
  });

  testWidgets('with no Engine running, lists the licenses of the Packages in '
      'the packages folder', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final packagesFolder = tempFolder();
    final separator = Platform.pathSeparator;
    final ncnn = installPackage(
      packagesFolder,
      runtimeManifest('ncnn', '1.0.0'),
    );
    File('${ncnn.path}${separator}LICENSE.txt')
        .writeAsStringSync('Tencent ncnn license text');
    final model = installPackage(
      packagesFolder,
      modelManifest('realesrgan-x4plus', '1.0.0'),
    );
    File('${model.path}${separator}LICENSE.txt').deleteSync();
    installManifestText(packagesFolder, 'unreadable', '1.0.0', '{not json');
    File('${packagesFolder.path}${separator}secret.txt')
        .writeAsStringSync('Not a license');
    installManifestText(
      packagesFolder,
      'escaping',
      '1.0.0',
      jsonEncode({
        ...modelManifest('escaping', '1.0.0'),
        'license': {
          'id': 'MIT',
          'files': ['../../secret.txt'],
        },
        'models': <Object?>[],
      }),
    );
    await pumpApp(
      tester,
      engineProcessStarter(
        environment: {
          'LOCALAPPDATA': tempFolder().path,
          'MINTMANCER_PACKAGES_DIR': packagesFolder.path,
          'MINTMANCER_ENGINE_PYTHON':
              '${tempFolder().path}${separator}missing${separator}python.exe',
        },
        release: false,
        readRuntimePackages: readRuntimePackages,
      ),
      settle: false,
      // Tall enough for the license page to build every Package's entry.
      windowSize: const Size(1280, 1600),
    );
    // Starting a process is real I/O, outside the test's fake clock.
    const failed =
        'MintMancer could not start its processing engine. '
        'Please reinstall MintMancer.';
    for (var i = 0; i < 200 && find.text(failed).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.text(failed), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('About'),
      ),
    );
    await tester.pumpAndSettle();

    await openThirdPartyLicenses(tester);

    for (final package in [
      'ncnn',
      'realesrgan-x4plus',
      'RealESRGAN_x4plus',
      'unreadable',
      'escaping',
    ]) {
      expect(find.text(package), findsOneWidget, reason: package);
    }
    await tester.tap(find.text('ncnn'));
    await letLicensesLoad(tester);
    expect(find.textContaining('Tencent ncnn license text'), findsOneWidget);
    for (final package in [
      'realesrgan-x4plus',
      'RealESRGAN_x4plus',
      'unreadable',
      'escaping',
    ]) {
      await tester.tap(find.text(package));
      await letLicensesLoad(tester);
      expect(
        find.text('License file unavailable.'),
        findsOneWidget,
        reason: package,
      );
    }
    expect(find.textContaining('Not a license'), findsNothing);
  });

  /// Installs a sound runtime Package [id] 1.0.0 in [packagesFolder] whose
  /// license file says [text].
  void installLicensedPackage(
    Directory packagesFolder,
    String id,
    String text,
  ) {
    final folder = installPackage(packagesFolder, runtimeManifest(id, '1.0.0'));
    File('${folder.path}${Platform.pathSeparator}LICENSE.txt')
        .writeAsStringSync(text);
  }

  /// Starts the App with the real Engine starter on [packagesFolder], with
  /// [engine] as the Engine's process, and opens About once the starter has
  /// spawned it.
  Future<void> pumpWithPackagesFolder(
    WidgetTester tester,
    Directory packagesFolder,
    FakeEngine engine,
  ) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpApp(
      tester,
      engineProcessStarter(
        environment: {
          'LOCALAPPDATA': tempFolder().path,
          'MINTMANCER_PACKAGES_DIR': packagesFolder.path,
        },
        release: false,
        readRuntimePackages: readRuntimePackages,
        spawn: engine.spawn,
      ),
      settle: false,
    );
    // Reading the packages folder is real I/O, outside the test's fake clock.
    for (var i = 0; i < 200 && engine.executable == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(engine.executable, isNotNull);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('About'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('while the first Engine is starting, lists the licenses of the '
      'Packages in the packages folder', (tester) async {
    final packagesFolder = tempFolder();
    installLicensedPackage(packagesFolder, 'ncnn', 'Tencent ncnn license text');
    await pumpWithPackagesFolder(
      tester,
      packagesFolder,
      FakeEngine(hello: helloResult(), hangsOnHello: true),
    );

    await openThirdPartyLicenses(tester);
    await tester.tap(find.text('ncnn'));
    await letLicensesLoad(tester);

    expect(find.textContaining('Tencent ncnn license text'), findsOneWidget);
  });

  testWidgets('a license reached through a junction out of its Package is '
      'unavailable', (tester) async {
    final packagesFolder = tempFolder();
    final separator = Platform.pathSeparator;
    // A whole Package folder that is a junction to a folder elsewhere.
    final elsewhere = tempFolder();
    installLicensedPackage(elsewhere, 'linked', 'Outside license one');
    Directory('${packagesFolder.path}${separator}linked').createSync();
    // A folder inside a Package that is a junction to a folder elsewhere.
    final inner = installPackage(
      packagesFolder,
      runtimeManifest('inner', '1.0.0'),
    );
    final outside = tempFolder();
    File('${outside.path}${separator}LICENSE.txt')
        .writeAsStringSync('Outside license two');
    final manifest = File('${inner.path}${separator}package.json');
    final json =
        jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
    manifest.writeAsStringSync(
      jsonEncode({
        ...json,
        'license': {
          'id': 'MIT',
          'files': ['docs/LICENSE.txt'],
        },
      }),
    );
    for (final (link, target) in [
      (
        '${packagesFolder.path}${separator}linked${separator}1.0.0',
        '${elsewhere.path}${separator}linked${separator}1.0.0',
      ),
      ('${inner.path}${separator}docs', outside.path),
    ]) {
      final made = Process.runSync('cmd', ['/c', 'mklink', '/J', link, target]);
      expect(made.exitCode, 0, reason: '${made.stdout}${made.stderr}');
    }
    await pumpWithPackagesFolder(
      tester,
      packagesFolder,
      FakeEngine(hello: helloResult(), hangsOnHello: true),
    );

    await openThirdPartyLicenses(tester);
    for (final package in ['linked', 'inner']) {
      await tester.tap(find.text(package));
      await letLicensesLoad(tester);
      expect(
        find.text('License file unavailable.'),
        findsOneWidget,
        reason: package,
      );
    }
    expect(find.textContaining('Outside license'), findsNothing);
  });
}
