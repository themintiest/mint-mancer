import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';

import 'support/app.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';
import 'support/packages.dart';

/// The Python a debug build starts the Engine with in these tests. The fake
/// Engine stands in for it: nothing runs it.
const python = r'C:\Users\Test\mintmancer\engine\.venv\Scripts\python.exe';

void main() {
  setUp(() {
    // English, whatever the machine's language.
    TestWidgetsFlutterBinding.instance.platformDispatcher.localesTestValue = [
      const Locale('en', 'US'),
    ];
  });
  tearDown(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher
        .clearLocalesTestValue();
  });

  /// Starts the App with its real Engine starter, in a debug build unless
  /// [release], reading its environment variables from [environment], with
  /// a fake Engine in place of the Engine's process. Returns the fake once the
  /// handshake is done.
  Future<FakeEngine> startApp(
    WidgetTester tester, {
    required Map<String, String> environment,
    bool release = false,
  }) async {
    final engine = FakeEngine(hello: helloResult());
    await pumpApp(
      tester,
      engineProcessStarter(
        environment: environment,
        release: release,
        readRuntimePackages: readRuntimePackages,
        spawn: engine.spawn,
      ),
      settle: false,
    );
    await pumpUntilSpawned(tester, engine);
    return engine;
  }

  /// Starts the App in a debug build with [packages] in
  /// `MINTMANCER_PACKAGES_DIR`, and returns the fake Engine.
  Future<FakeEngine> startWith(WidgetTester tester, Directory packages) =>
      startApp(
        tester,
        environment: {
          enginePythonVariable: python,
          packagesFolderVariable: packages.path,
        },
      );

  /// The Engine's arguments when it is started with [packages] and the
  /// import-path folders [importPaths].
  List<String> argumentsWith(
    Directory packages, [
    List<String> importPaths = const [],
  ]) => [
    '-I',
    '-m',
    'mintmancer_engine',
    '--packages-dir',
    packages.path,
    for (final folder in importPaths) ...['--import-path', folder],
  ];

  /// The import-path folders the App started [engine] with, in order.
  List<String> importPathsOf(FakeEngine engine) {
    final arguments = engine.arguments!;
    return [
      for (var i = 0; i < arguments.length - 1; i++)
        if (arguments[i] == '--import-path') arguments[i + 1],
    ];
  }

  group('the App starts the Engine with', () {
    testWidgets('the packages folder and nothing on the import path when no '
        'Package is installed', (tester) async {
      final packages = tempFolder();

      final engine = await startWith(tester, packages);

      expect(engine.executable, python);
      expect(engine.arguments, argumentsWith(packages));
      expect(engine.environment, isNot(contains('PYTHONPATH')));
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
    });

    testWidgets('a packages folder that is missing, and starts normally', (
      tester,
    ) async {
      final packages = Directory('${tempFolder().path}\\packages');

      final engine = await startWith(tester, packages);

      expect(engine.arguments, argumentsWith(packages));
      expect(importPathsOf(engine), isEmpty);
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
    });

    testWidgets("a Runtime package's import-path folders, in the order of its "
        'manifest', (tester) async {
      final packages = tempFolder();
      installPackage(
        packages,
        runtimeManifest(
          'torch-cuda',
          '2.5.1',
          importPaths: ['Lib/site-packages', 'DLLs', '.pth-files'],
        ),
      );
      installPackage(packages, modelManifest('realesrgan-x4plus', '1.0.0'));

      final engine = await startWith(tester, packages);

      expect(
        engine.arguments,
        argumentsWith(packages, [
          importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
          importPath(packages, 'torch-cuda', '2.5.1', 'DLLs'),
          importPath(packages, 'torch-cuda', '2.5.1', '.pth-files'),
        ]),
      );
      expect(engine.environment, isNot(contains('PYTHONPATH')));
    });

    testWidgets('several Runtime packages in the order of their ids', (
      tester,
    ) async {
      final packages = tempFolder();
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
      installPackage(packages, runtimeManifest('onnxruntime-dml', '1.20.0'));

      final engine = await startWith(tester, packages);

      expect(
        engine.arguments,
        argumentsWith(packages, [
          importPath(
            packages,
            'onnxruntime-dml',
            '1.20.0',
            'Lib/site-packages',
          ),
          importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
        ]),
      );
    });

    testWidgets("a Runtime package whose import path holds ';', as one "
        'folder', (tester) async {
      final packages = tempFolder();
      installPackage(
        packages,
        runtimeManifest(
          'torch-cuda',
          '2.6.0',
          importPaths: ['Lib/site-packages;outside'],
        ),
      );

      final engine = await startWith(tester, packages);

      expect(
        engine.arguments,
        argumentsWith(packages, [
          importPath(
            packages,
            'torch-cuda',
            '2.6.0',
            'Lib/site-packages;outside',
          ),
        ]),
      );
    });

    testWidgets('a Python named without a folder, found on PATH, with its '
        'folder as the working directory', (tester) async {
      final notThere = '${tempFolder().path}\\not-there';
      final bin = tempFolder();
      // Windows adds `.exe` to a name without an extension, so a file named
      // just `python`, such as a shell script, is never the one it starts.
      File('${bin.path}\\python').writeAsStringSync('');
      File('${bin.path}\\python.exe').writeAsStringSync('');

      final engine = await startApp(
        tester,
        environment: {
          enginePythonVariable: 'python',
          packagesFolderVariable: tempFolder().path,
          'PATH': '$notThere;${bin.path}',
        },
      );

      expect(engine.executable, '${bin.path}\\python.exe');
      expect(engine.workingDirectory, bin.path);
    });

    testWidgets('a Python found in a quoted PATH folder, as Windows finds '
        'it', (tester) async {
      final bin = tempFolder();
      File('${bin.path}\\python.exe').writeAsStringSync('');

      final engine = await startApp(
        tester,
        environment: {
          enginePythonVariable: 'python',
          packagesFolderVariable: tempFolder().path,
          'PATH': '"${bin.path}"',
        },
      );

      expect(engine.executable, '${bin.path}\\python.exe');
      expect(engine.workingDirectory, bin.path);
    });

    testWidgets("the Python's own folder as its working directory", (
      tester,
    ) async {
      final engine = await startWith(tester, tempFolder());

      expect(
        engine.workingDirectory,
        r'C:\Users\Test\mintmancer\engine\.venv\Scripts',
      );
    });

    testWidgets('the folder of the installed Python as its working directory '
        'in the installed layout', (tester) async {
      final local = tempFolder();

      final engine = await startApp(
        tester,
        environment: {'LOCALAPPDATA': local.path},
        release: true,
      );

      final installed =
          '${File(Platform.resolvedExecutable).parent.path}\\engine\\python';
      expect(engine.executable, '$installed\\python.exe');
      expect(engine.workingDirectory, installed);
    });

    testWidgets('nothing for a Runtime package with an executable', (
      tester,
    ) async {
      final packages = tempFolder();
      installPackage(packages, {
        ...runtimeManifest('ncnn-vulkan', '1.0.0'),
        'files': [
          for (final path in ['LICENSE.txt', 'bin/upscaler.exe'])
            {'path': path, 'sha256': '0' * 64},
        ],
        'runtime': {'id': 'ncnn', 'executable': 'bin/upscaler.exe'},
      });

      final engine = await startWith(tester, packages);

      expect(importPathsOf(engine), isEmpty);
    });

    testWidgets('only the newest version of a Runtime package, with versions '
        'compared number by number', (tester) async {
      final packages = tempFolder();
      for (final version in ['2.5.1', '2.10.0', '2.9', '2.09.1']) {
        installPackage(packages, runtimeManifest('torch-cuda', version));
      }

      final engine = await startWith(tester, packages);

      expect(importPathsOf(engine), [
        importPath(packages, 'torch-cuda', '2.10.0', 'Lib/site-packages'),
      ]);
    });

    testWidgets('the newest version whose manifest it can read', (
      tester,
    ) async {
      final packages = tempFolder();
      installPackage(packages, runtimeManifest('torch-cuda', '2.4.0'));
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
      installManifestText(packages, 'torch-cuda', '2.6.0', '{"format": 1,');

      final engine = await startWith(tester, packages);

      expect(importPathsOf(engine), [
        importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
      ]);
    });

    testWidgets('no Runtime package whose only version has a malformed '
        'manifest, and starts normally', (tester) async {
      final packages = tempFolder();
      installManifestText(packages, 'ncnn-vulkan', '1.0.0', 'not JSON');
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));

      final engine = await startWith(tester, packages);

      expect(importPathsOf(engine), [
        importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
      ]);
      expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
    });

    group('no Runtime package whose manifest is malformed:', () {
      final runtime = runtimeManifest('torch-cuda', '2.5.1');
      final malformed = <String, String>{
        'empty': '',
        'not JSON': '{"format": 2,',
        'not an object': jsonEncode([runtime]),
        'an unknown format': jsonEncode({...runtime, 'format': 3}),
        'format 1': jsonEncode({...runtime, 'format': 1}),
        'an id that is not its folder': jsonEncode({
          ...runtime,
          'id': 'torch-cpu',
        }),
        'a version that is not its folder': jsonEncode({
          ...runtime,
          'version': '2.5.2',
        }),
        'an unknown kind': jsonEncode({...runtime, 'kind': 'plugin'}),
        'no runtime': jsonEncode({...runtime}..remove('runtime')),
        'import paths that are not a list': jsonEncode({
          ...runtime,
          'runtime': {'id': 'torch', 'import_paths': 'Lib/site-packages'},
        }),
        'no import paths': jsonEncode({
          ...runtime,
          'runtime': {'id': 'torch', 'import_paths': <String>[]},
        }),
        'an import path that is not text': jsonEncode({
          ...runtime,
          'runtime': {
            'id': 'torch',
            'import_paths': ['Lib/site-packages', 7],
          },
        }),
        'both import paths and an executable': jsonEncode({
          ...runtime,
          'runtime': {
            'id': 'torch',
            'import_paths': ['Lib/site-packages'],
            'executable': 'LICENSE.txt',
          },
        }),
        'import paths and an executable that is null': jsonEncode({
          ...runtime,
          'runtime': {
            'id': 'torch',
            'import_paths': ['Lib/site-packages'],
            'executable': null,
          },
        }),
        'neither import paths nor an executable': jsonEncode({
          ...runtime,
          'runtime': {'id': 'torch'},
        }),
      };
      for (final MapEntry(key: what, value: text) in malformed.entries) {
        testWidgets(what, (tester) async {
          final packages = tempFolder();
          installManifestText(packages, 'torch-cuda', '2.5.1', text);

          final engine = await startWith(tester, packages);

          expect(importPathsOf(engine), isEmpty);
          expect(find.text('NVIDIA GeForce RTX 5070 · 12 GB'), findsOneWidget);
        });
      }

      testWidgets('not UTF-8', (tester) async {
        final packages = tempFolder();
        final folder = installManifestText(packages, 'torch-cuda', '2.5.1', '');
        File('${folder.path}\\package.json')
            .writeAsBytesSync([...utf8.encode('{"id": "'), 0xff, 0xfe]);

        final engine = await startWith(tester, packages);

        expect(importPathsOf(engine), isEmpty);
      });
    });

    group('no Runtime package with an import path that breaks the '
        'RelativePath rule:', () {
      const brokenPaths = {
        'absolute with a drive': 'C:/Python/Lib/site-packages',
        'a drive without a slash': 'C:site-packages',
        'from the root of the drive': '/Lib/site-packages',
        'a UNC path': '//server/share/site-packages',
        'a backslash': r'Lib\site-packages',
        'a parent part': '../torch-cpu/2.5.1/Lib/site-packages',
        'a parent part inside': 'Lib/../../../torch',
        'a current part': './Lib/site-packages',
        'a current part at the end': 'Lib/site-packages/.',
        'an empty part': 'Lib//site-packages',
        'a slash at the end': 'Lib/site-packages/',
        'empty': '',
      };
      for (final MapEntry(key: what, value: path) in brokenPaths.entries) {
        testWidgets(what, (tester) async {
          final packages = tempFolder();
          installPackage(
            packages,
            runtimeManifest(
              'torch-cuda',
              '2.6.0',
              importPaths: ['Lib/site-packages', path],
            ),
            valid: false,
          );
          installPackage(
            packages,
            runtimeManifest('onnxruntime-dml', '1.20.0'),
          );

          final engine = await startWith(tester, packages);

          expect(importPathsOf(engine), [
            importPath(
              packages,
              'onnxruntime-dml',
              '1.20.0',
              'Lib/site-packages',
            ),
          ]);
        });
      }

      const controlCharacters = {
        'a NUL': 'Lib/site-packages\u0000x',
        'a tab': 'Lib/site-packages\tx',
        'a line break': 'Lib\nsite-packages',
        'a unit separator': 'Lib/site-packages\u001fx',
      };
      for (final MapEntry(key: what, value: path)
          in controlCharacters.entries) {
        testWidgets('$what, which the rule allows but no folder name can hold, '
            'and which must not cut off the folders after it', (tester) async {
          final packages = tempFolder();
          final manifest = runtimeManifest(
            'onnxruntime-dml',
            '1.20.0',
            importPaths: [path],
          );
          expect(packageSchema.validate(manifest).isValid, isTrue);
          installManifestText(
            packages,
            'onnxruntime-dml',
            '1.20.0',
            jsonEncode(manifest),
          );
          installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));

          final engine = await startWith(tester, packages);

          expect(importPathsOf(engine), [
            importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
          ]);
        });
      }

      testWidgets('an older version that keeps the rule is used instead', (
        tester,
      ) async {
        final packages = tempFolder();
        installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
        installPackage(
          packages,
          runtimeManifest(
            'torch-cuda',
            '2.6.0',
            importPaths: ['C:/Python/Lib/site-packages'],
          ),
          valid: false,
        );

        final engine = await startWith(tester, packages);

        expect(importPathsOf(engine), [
          importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
        ]);
      });
    });
  });

  group('MINTMANCER_PACKAGES_DIR', () {
    /// A temporary `%LOCALAPPDATA%` holding the default packages folder,
    /// with one Runtime package installed there.
    Directory localAppData() {
      final local = tempFolder();
      installPackage(
        Directory('${local.path}\\MintMancer\\packages'),
        runtimeManifest('torch-cuda', '2.4.0'),
      );
      return local;
    }

    testWidgets('a debug build starts the Engine with it', (tester) async {
      final local = localAppData();
      final packages = tempFolder();
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));

      final engine = await startApp(
        tester,
        environment: {
          'LOCALAPPDATA': local.path,
          packagesFolderVariable: packages.path,
        },
      );

      expect(
        engine.arguments,
        argumentsWith(packages, [
          importPath(packages, 'torch-cuda', '2.5.1', 'Lib/site-packages'),
        ]),
      );
    });

    testWidgets('a release build ignores it and starts the Engine with the '
        'default folder', (tester) async {
      final local = localAppData();
      final packages = tempFolder();
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
      final defaultFolder = Directory('${local.path}\\MintMancer\\packages');

      final engine = await startApp(
        tester,
        environment: {
          'LOCALAPPDATA': local.path,
          packagesFolderVariable: packages.path,
        },
        release: true,
      );

      expect(
        engine.arguments,
        argumentsWith(defaultFolder, [
          importPath(defaultFolder, 'torch-cuda', '2.4.0', 'Lib/site-packages'),
        ]),
      );
    });

    testWidgets('without it, a debug build starts the Engine with the default '
        'folder', (tester) async {
      final local = localAppData();
      final defaultFolder = Directory('${local.path}\\MintMancer\\packages');

      final engine = await startApp(
        tester,
        environment: {'LOCALAPPDATA': local.path},
      );

      expect(
        engine.arguments,
        argumentsWith(defaultFolder, [
          importPath(defaultFolder, 'torch-cuda', '2.4.0', 'Lib/site-packages'),
        ]),
      );
    });
  });

  group('%LOCALAPPDATA%', () {
    const unusable = {
      'missing': <String, String>{},
      'empty': {'LOCALAPPDATA': ''},
      'relative': {'LOCALAPPDATA': 'MintMancer'},
    };
    const failureMessage =
        'MintMancer could not start its processing engine. Please reinstall '
        'MintMancer.';

    for (final MapEntry(key: what, value: environment) in unusable.entries) {
      testWidgets('$what: a release build never starts the Engine, and the '
          'diagnostics name LOCALAPPDATA', (tester) async {
        final clipboard = mockClipboard(tester);
        final engine = FakeEngine(hello: helloResult());
        await pumpApp(
          tester,
          engineProcessStarter(
            environment: environment,
            release: true,
            readRuntimePackages: readRuntimePackages,
            spawn: engine.spawn,
          ),
          settle: false,
        );
        for (
          var i = 0;
          i < 200 && find.text(failureMessage).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(find.text(failureMessage), findsOneWidget);

        final copied = await copyDiagnostics(tester, clipboard);

        expect(engine.arguments, isNull);
        expect(copied, contains('Engine: failed to start\n'));
        expect(copied, contains(RegExp(r'\n  Error: .*LOCALAPPDATA.*\n')));
      });

      testWidgets('$what: a debug build with MINTMANCER_PACKAGES_DIR starts '
          'the Engine', (tester) async {
        final packages = tempFolder();

        final engine = await startApp(
          tester,
          environment: {
            ...environment,
            enginePythonVariable: python,
            packagesFolderVariable: packages.path,
          },
        );

        expect(engine.arguments, argumentsWith(packages));
      });
    }
  });

  group('the Vulkan driver variables', () {
    /// The variables that make ncnn load a Vulkan driver DLL itself instead of
    /// going through the Vulkan loader, in the case the App's environment has
    /// them in: Windows' variable names ignore case.
    const driverVariables = {
      'VK_ICD_FILENAMES': r'C:\elsewhere\icd.json',
      'vk_driver_files': r'C:\elsewhere\icd.json',
      'Ncnn_Vulkan_Driver': r'C:\elsewhere\driver.dll',
    };

    testWidgets('are removed from the Engine\'s environment, which keeps every '
        'other variable of the App\'s', (tester) async {
      final engine = await startApp(
        tester,
        environment: {
          enginePythonVariable: python,
          packagesFolderVariable: tempFolder().path,
          'SystemRoot': r'C:\Windows',
          ...driverVariables,
        },
      );

      final names = engine.environment!.keys.map((k) => k.toUpperCase());
      expect(names, isNot(contains('VK_ICD_FILENAMES')));
      expect(names, isNot(contains('VK_DRIVER_FILES')));
      expect(names, isNot(contains('NCNN_VULKAN_DRIVER')));
      expect(engine.environment, containsPair('SystemRoot', r'C:\Windows'));
      expect(engine.environment, containsPair(enginePythonVariable, python));
    });

    test('never reach the started process, which gets exactly the '
        'environment the App chose for it', () async {
      // cmd.exe stands in for the Engine's Python: it ignores the Engine's
      // arguments and runs `set` from stdin, listing its environment.
      final systemRoot = Platform.environment['SystemRoot']!;
      final launch = EngineLaunch(
        python: '$systemRoot\\System32\\cmd.exe',
        pythonSource: LaunchSource.variable,
        packagesFolder: tempFolder().path,
        packagesSource: LaunchSource.variable,
        appEnvironment: {
          'SystemRoot': systemRoot,
          'MINTMANCER_TEST_MARKER': 'kept',
          ...driverVariables,
        },
      );

      final process = await spawnEngineProcess(launch);
      process.stdin.add(utf8.encode('set\r\nexit\r\n'));
      await process.stdin.close();
      final output = await process.stdout.transform(utf8.decoder).join();
      await process.exitCode;

      final names = [
        for (final line in const LineSplitter().convert(output))
          if (line.contains('=')) line.split('=').first.toUpperCase(),
      ];
      expect(names, contains('MINTMANCER_TEST_MARKER'));
      expect(names, isNot(contains('VK_ICD_FILENAMES')));
      expect(names, isNot(contains('VK_DRIVER_FILES')));
      expect(names, isNot(contains('NCNN_VULKAN_DRIVER')));
      // Nothing else of the test's own environment is inherited.
      expect(Platform.environment.keys, contains('USERNAME'));
      expect(names, isNot(contains('USERNAME')));
    });
  });
}
