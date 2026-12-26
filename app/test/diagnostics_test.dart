import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/diagnostics_service.dart';
import 'package:mintmancer/src/services/engine_event_record.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';
import 'package:mintmancer/src/services/windows_path_forms.dart';

import 'support/app.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';
import 'support/packages.dart';

/// An unexpected failure as the Engine logs it.
const crash = '''
2026-12-10 10:00:00,000 ERROR mintmancer_engine.jobs [job-job-1] Job job-1 failed
Traceback (most recent call last):
  File "~\\AppData\\Local\\MintMancer\\engine\\jobs\\__init__.py", line 151, in _outcome
RuntimeError: CUDA error: an illegal memory access was encountered''';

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

  /// A log folder holding `engine.log` with [log], and `engine.log.1` with
  /// [rotated] when given.
  Directory logFolderWith(String log, {String? rotated}) {
    final folder = tempFolder();
    File('${folder.path}/engine.log').writeAsStringSync(log);
    if (rotated != null) {
      File('${folder.path}/engine.log.1').writeAsStringSync(rotated);
    }
    return folder;
  }

  Future<void> openAbout(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('navigation-rail')),
        matching: find.text('About'),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<String> copyFromAbout(
    WidgetTester tester, {
    EngineStarter? engine,
    Directory? logFolder,
    String homeFolder = testHomeFolder,
    String? homeFolderShortForm,
    String windowsVersion = testWindowsVersion,
  }) async {
    final clipboard = mockClipboard(tester);
    await pumpApp(
      tester,
      engine ?? FakeEngine(hello: helloResult()).start,
      logFolder: logFolder,
      homeFolder: homeFolder,
      homeFolderShortForm: homeFolderShortForm,
      windowsVersion: windowsVersion,
    );
    await openAbout(tester);
    return copyDiagnostics(tester, clipboard);
  }

  testWidgets('About has a help card with Copy diagnostics', (tester) async {
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
    await openAbout(tester);

    expect(
      find.text(
        'Reporting a problem? Copy diagnostics and paste them into your '
        'report.',
      ),
      findsOneWidget,
    );
    expect(find.text('Copy diagnostics'), findsOneWidget);
  });

  group("the Engine's log is read from", () {
    /// The diagnostics' log lines when `%LOCALAPPDATA%` in the App's
    /// environment is [localAppData] and the temporary folder is
    /// [temporaryFolder].
    Future<String> copyWith(
      WidgetTester tester, {
      required Map<String, String> localAppData,
      required Directory temporaryFolder,
    }) => copyFromAbout(
      tester,
      logFolder: DiagnosticsService.defaultLogFolder(
        environment: localAppData,
        temporaryFolder: temporaryFolder,
      ),
    );

    void writeLog(Directory base, String line) {
      File('${base.path}\\MintMancer\\logs\\engine.log')
        ..createSync(recursive: true)
        ..writeAsStringSync('$line\n');
    }

    testWidgets('%LOCALAPPDATA%\\MintMancer\\logs', (tester) async {
      final local = tempFolder();
      final temporary = tempFolder();
      writeLog(local, 'from LOCALAPPDATA');
      writeLog(temporary, 'from the temporary folder');

      final copied = await copyWith(
        tester,
        localAppData: {'LOCALAPPDATA': local.path},
        temporaryFolder: temporary,
      );

      expect(copied, contains('from LOCALAPPDATA'));
      expect(copied, isNot(contains('from the temporary folder')));
    });

    for (final MapEntry(key: what, value: localAppData) in {
      'missing': <String, String>{},
      'empty': {'LOCALAPPDATA': ''},
      'relative': {'LOCALAPPDATA': 'MintMancer'},
    }.entries) {
      testWidgets("the temporary folder's MintMancer\\logs when "
          '%LOCALAPPDATA% is $what, as the Engine writes it', (tester) async {
        final temporary = tempFolder();
        writeLog(temporary, 'from the temporary folder');

        final copied = await copyWith(
          tester,
          localAppData: localAppData,
          temporaryFolder: temporary,
        );

        expect(copied, contains('from the temporary folder'));
      });
    }
  });

  testWidgets('copies the App version, the Devices and the end of the log', (
    tester,
  ) async {
    final copied = await copyFromAbout(
      tester,
      logFolder: logFolderWith('first line\nlast line\n'),
    );

    expect(copied, contains('App version: 1.0.0'));
    expect(copied, contains('Engine: ready'));
    expect(
      copied,
      contains(
        '$gpuId: gpu (discrete), NVIDIA GeForce RTX 5070, 12.0 GB, driver 621.40; usable',
      ),
    );
    expect(
      copied,
      contains('cpu: cpu, AMD Ryzen 5 7500F 6-Core Processor; usable'),
    );
    expect(copied, endsWith('first line\nlast line\n'));
    expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
  });

  group('App events', () {
    /// A timestamp in UTC, as diagnostics write it.
    const at = r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z';

    /// A Job id the App made.
    const job = r'job-\d+-\d+';

    /// Runs the image's Job again (Try again after a failure, Upscale after a
    /// cancel), or starts the first one on a new image, and returns the
    /// Device its `job.run` named.
    Future<String> runJob(WidgetTester tester, FakeEngines engines) async {
      final tryAgain = find.text('Try again');
      if (tryAgain.evaluate().isNotEmpty) {
        await tester.tap(tryAgain);
      } else {
        if (find.text('Upscaling cancelled.').evaluate().isEmpty) {
          final images = ImageFiles(tempFolder());
          await dropFiles(tester, [images.png('beach.png', 1200, 800)]);
        }
        await tester.tap(find.widgetWithText(FilledButton, 'Upscale'));
      }
      await tester.pumpAndSettle();
      expect(engines.current.runningJob, isNotNull);
      return engines.current.jobRuns.last['device']! as String;
    }

    /// Crashes the Engine during two GPU Jobs in a row, so that Jobs run on
    /// the CPU for the session.
    Future<void> crashTwiceOnGpu(
      WidgetTester tester,
      FakeEngines engines,
    ) async {
      for (var i = 0; i < 2; i++) {
        expect(await runJob(tester, engines), gpuId);
        engines.current.crash();
        await tester.pumpAndSettle();
      }
    }

    /// Runs a Job on an Engine that never stops a cancelled one, cancels it
    /// and lets the App end the Engine.
    Future<void> cancelStuckJob(
      WidgetTester tester,
      FakeEngines engines,
    ) async {
      await runJob(tester, engines);
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('Upscaling cancelled.'), findsOneWidget);
    }

    testWidgets('says when there are none', (tester) async {
      final copied = await copyFromAbout(tester);

      expect(copied, contains('\nApp events:\n  (none)\n'));
    });

    testWidgets('the switch to the CPU and an Engine ended after a cancel: '
        'when, the Job and its Device, and no path', (tester) async {
      final clipboard = mockClipboard(tester);
      final engines = FakeEngines(
        () => FakeEngine(hello: helloResult(), hangsOnCancel: true),
      );
      await pumpApp(tester, engines.start);

      await crashTwiceOnGpu(tester, engines);
      await cancelStuckJob(tester, engines);
      await openAbout(tester);
      final copied = await copyDiagnostics(tester, clipboard);

      expect(
        copied,
        contains(
          'Engine: ready; Jobs on the CPU for this session after repeated '
          'GPU crashes\n',
        ),
      );
      expect(
        copied,
        matches(
          RegExp(
            '\nApp events:\n'
            '  $at switched Jobs to the CPU for the session after repeated '
            'GPU crashes; Job $job on $gpuId \\(NVIDIA GeForce RTX 5070\\)\n'
            '  $at ended the Engine: a cancelled Job didn’t stop; Job $job on '
            'cpu \\(AMD Ryzen 5 7500F 6-Core Processor\\)\n\n',
          ),
        ),
      );
      expect(copied, isNot(contains('beach.png')));
    });

    testWidgets('are still copied after the Engine failed', (tester) async {
      final clipboard = mockClipboard(tester);
      final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
      await pumpApp(tester, engines.start);

      await crashTwiceOnGpu(tester, engines);
      // A restarted Engine that stops before any Job: the App gives up.
      engines.current.crash();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('could not start its processing engine'),
        findsOneWidget,
      );
      final copied = await copyDiagnostics(tester, clipboard);

      expect(copied, contains('Engine: failed to start\n'));
      expect(
        copied,
        matches(
          RegExp(
            '\nApp events:\n  $at switched Jobs to the CPU for the session',
          ),
        ),
      );
    });

    testWidgets('past the most kept, says how many were dropped', (
      tester,
    ) async {
      final clipboard = mockClipboard(tester);
      final engines = FakeEngines(
        () => FakeEngine(hello: helloResult(), hangsOnCancel: true),
      );
      await pumpApp(tester, engines.start);

      for (var i = 0; i < EngineEventRecord.defaultCapacity + 2; i++) {
        await cancelStuckJob(tester, engines);
      }
      await openAbout(tester);
      final copied = await copyDiagnostics(tester, clipboard);

      final section = copied.split('\nApp events:\n')[1].split('\n\n')[0];
      final lines = section.split('\n');
      expect(lines.first, '  (2 earlier events dropped)');
      expect(lines.skip(1), hasLength(EngineEventRecord.defaultCapacity));
      expect(
        lines.skip(1),
        everyElement(contains('ended the Engine: a cancelled Job')),
      );
    });
  });

  group('the Windows line', () {
    testWidgets('names Windows 11, which Windows still calls Windows 10', (
      tester,
    ) async {
      final copied = await copyFromAbout(
        tester,
        windowsVersion: '"Windows 10 Pro" 10.0 (Build 26300)',
      );

      expect(
        copied,
        contains('\nWindows: "Windows 11 Pro" 10.0 (Build 26300)\n'),
      );
    });

    testWidgets('Windows 11 starts at build 22000', (tester) async {
      final copied = await copyFromAbout(
        tester,
        windowsVersion: '"Windows 10 Home" 10.0 (Build 22000)',
      );

      expect(
        copied,
        contains('\nWindows: "Windows 11 Home" 10.0 (Build 22000)\n'),
      );
    });

    testWidgets('keeps Windows 10 below build 22000', (tester) async {
      final copied = await copyFromAbout(
        tester,
        windowsVersion: '"Windows 10 Pro" 10.0 (Build 19045)',
      );

      expect(
        copied,
        contains('\nWindows: "Windows 10 Pro" 10.0 (Build 19045)\n'),
      );
    });

    testWidgets('copies a version in another shape as it is', (tester) async {
      final copied = await copyFromAbout(
        tester,
        windowsVersion: '"Windows 10 Pro" (Build 26300)',
      );

      expect(copied, contains('\nWindows: "Windows 10 Pro" (Build 26300)\n'));
    });

    testWidgets('copies a build number too long to read as it is', (
      tester,
    ) async {
      const version = '"Windows 10 Pro" 10.0 (Build 99999999999999999999)';

      final copied = await copyFromAbout(tester, windowsVersion: version);

      expect(copied, contains('\nWindows: $version\n'));
    });
  });

  testWidgets('says why a Device is unusable, as codes', (tester) async {
    final copied = await copyFromAbout(
      tester,
      engine: FakeEngine(
        hello: helloResult(
          devices: [
            {
              ...usableGpu,
              'status': 'unusable',
              'reason': {
                'code': 'driver_too_old',
                'params': {'found': '531.18', 'required': '570.65'},
              },
            },
            cpu,
          ],
        ),
      ).start,
    );

    expect(
      copied,
      contains('unusable: driver_too_old found=531.18 required=570.65'),
    );
  });

  testWidgets('lists the Runtimes, Models and Packages, with reason codes', (
    tester,
  ) async {
    final copied = await copyFromAbout(
      tester,
      engine: FakeEngine(
        hello: helloResult(
          runtimes: [
            {
              'id': 'torch',
              'status': 'unavailable',
              'reason': {
                'code': 'import_failed',
                'params': <String, Object?>{},
              },
            },
          ],
          models: [unusable(defaultModel, 'runtime_unavailable')],
          packages: [
            defaultModelPackage,
            {
              'id': 'swinir-models',
              'version': '2.1.0',
              'status': 'broken',
              'reason': {
                'code': 'invalid_manifest',
                'params': <String, Object?>{},
              },
            },
          ],
        ),
      ).start,
    );

    expect(
      copied,
      contains('Runtimes:\n  torch: unavailable: import_failed\n'),
    );
    expect(
      copied,
      contains(
        'Models:\n  RealESRGAN_x4plus: realesrgan on torch, ncnn, from '
        'realesrgan-x4plus; unusable: runtime_unavailable\n',
      ),
    );
    expect(
      copied,
      contains(
        'Packages:\n'
        '  realesrgan-x4plus 1.0.0: model; ok\n'
        '  swinir-models 2.1.0: broken: invalid_manifest\n',
      ),
    );
  });

  testWidgets('lists a usable Model and an available Runtime', (tester) async {
    final copied = await copyFromAbout(tester);

    expect(copied, contains('  torch: available\n'));
    expect(
      copied,
      contains(
        '  RealESRGAN_x4plus: realesrgan on torch, ncnn, from realesrgan-x4plus; '
        'usable\n',
      ),
    );
  });

  testWidgets('the no-Model card copies them too', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpApp(
      tester,
      FakeEngine(
        hello: helloResult(models: [], packages: []),
      ).start,
    );

    final copied = await copyDiagnostics(tester, clipboard);

    expect(copied, contains('Models:\n  (none reported)\n'));
    expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
  });

  testWidgets('ends with the last 200 lines, across a rotation', (
    tester,
  ) async {
    final copied = await copyFromAbout(
      tester,
      logFolder: logFolderWith(
        [for (var i = 1; i <= 150; i++) 'new $i'].join('\n'),
        rotated: [for (var i = 1; i <= 150; i++) 'old $i'].join('\n'),
      ),
    );

    final log = copied.split('Engine log (last 200 lines):\n').last;
    expect(log.trim().split('\n'), [
      for (var i = 101; i <= 150; i++) 'old $i',
      for (var i = 1; i <= 150; i++) 'new $i',
    ]);
  });

  testWidgets('says when there is no log yet', (tester) async {
    final copied = await copyFromAbout(tester);

    expect(copied, contains('(no log found)'));
  });

  testWidgets('never contains the home folder', (tester) async {
    final copied = await copyFromAbout(
      tester,
      logFolder: logFolderWith(
        'Job: C:\\Users\\Test\\Pictures\\a.png\n'
        'Native: c:/users/test/AppData/lib.dll\n'
        'Other user: C:\\Users\\Tester\\b.png\n',
      ),
    );

    expect(copied.toLowerCase(), isNot(contains(r'c:\users\test\')));
    expect(copied.toLowerCase(), isNot(contains('c:/users/test/')));
    expect(copied, contains(r'Job: ~\Pictures\a.png'));
    expect(copied, contains('Native: ~/AppData/lib.dll'));
    expect(copied, contains(r'Other user: C:\Users\Tester\b.png'));
  });

  testWidgets("never contains the home folder's short form", (tester) async {
    final copied = await copyFromAbout(
      tester,
      homeFolder: r'C:\Users\Test User',
      homeFolderShortForm: r'C:\Users\TESTUS~1',
      logFolder: logFolderWith(
        'Job: C:\\Users\\TESTUS~1\\a.png\n'
        'Native: c:/users/testus~1/b.png\n'
        'Other user: C:\\Users\\TESTUS~12\\c.png\n',
      ),
    );

    expect(copied, contains(r'Job: ~\a.png'));
    expect(copied, contains('Native: ~/b.png'));
    expect(copied, contains(r'Other user: C:\Users\TESTUS~12\c.png'));
  });

  testWidgets('never contains the home folder in a mix of its long and short '
      'forms', (tester) async {
    // Windows shortens every long part of the path, the parent folder too.
    final copied = await copyFromAbout(
      tester,
      homeFolder: r'D:\Long Profiles\Test User',
      homeFolderShortForm: r'D:\LONGPR~1\TESTUS~1',
      logFolder: logFolderWith('Job: D:\\Long Profiles\\TESTUS~1\\x.png\n'),
    );

    expect(copied, contains(r'Job: ~\x.png'));
  });

  testWidgets('never contains the home folder in its long form when '
      '%USERPROFILE% names it by its short form', (tester) async {
    final folder = Directory('${tempFolder().path}\\Home Of Test User')
      ..createSync();
    final longForm = folder.resolveSymbolicLinksSync();
    final shortForm = windowsShortForm(folder.path)!;
    final environment = {'USERPROFILE': shortForm};

    final copied = await copyFromAbout(
      tester,
      homeFolder: DiagnosticsService.defaultHomeFolder(
        environment: environment,
      )!,
      homeFolderShortForm: DiagnosticsService.defaultHomeFolderShortForm(
        environment: environment,
      ),
      logFolder: logFolderWith(
        'Job: $longForm\\a.png\n'
        'Native: ${shortForm.toLowerCase().replaceAll(r'\', '/')}/b.png\n',
      ),
    );

    expect(copied, contains(r'Job: ~\a.png'));
    expect(copied, contains('Native: ~/b.png'));
    for (final spelling in [longForm, shortForm]) {
      final lower = spelling.toLowerCase();
      expect(copied.toLowerCase(), isNot(contains(lower)));
      expect(
        copied.toLowerCase(),
        isNot(contains(lower.replaceAll(r'\', '/'))),
      );
    }
  });

  /// [path], on a drive of this machine, through the drive's administrative
  /// share: `C:\Users` is `\\localhost\C$\Users`.
  String throughTheShare(String path) =>
      '\\\\localhost\\${path[0]}\$${path.substring(2)}';

  /// Whether the drive of the temporary folder is shared on this machine.
  final tempDriveShared = Directory(throughTheShare(Directory.systemTemp.path))
      .existsSync();

  /// [path] with the `\\?\` prefix, which is `\\?\UNC\` on a share.
  String withThePathLimitPrefix(String path) => path.startsWith(r'\\')
      ? '\\\\?\\UNC\\${path.substring(2)}'
      : '\\\\?\\$path';

  for (final spelling in [
    r'with \',
    'with /',
    'with a .. part',
    'on a share',
  ]) {
    testWidgets('never contains the home folder in its short form when its '
        'long form is past the path limit, %USERPROFILE% $spelling', (
      tester,
    ) async {
      // %USERPROFILE% names the home folder in a mix of short parent folders
      // and its long last part. Its long form is past Windows' path limit of
      // 260 characters, which only the `\\?\` prefix lifts unless long paths
      // are turned on.
      const lastPart = 'Long Folder Name 8 Of The Home';
      final top = '${tempFolder().path}\\Long Folder Name 0 Of The Home';
      final longForm = [
        top,
        for (var n = 1; n <= 7; n++) 'Long Folder Name $n Of The Home',
        lastPart,
      ].join('\\');
      Directory('\\\\?\\$longForm').createSync(recursive: true);
      addTearDown(() => Directory('\\\\?\\$top').delete(recursive: true));
      var shortForm = windowsShortForm('\\\\?\\$longForm')!
          .replaceFirst('\\\\?\\', '');
      if (spelling == 'on a share') shortForm = throughTheShare(shortForm);
      final parent = shortForm.substring(0, shortForm.lastIndexOf('\\'));
      final grandparent = parent.substring(0, parent.lastIndexOf('\\'));
      final parentName = parent.substring(grandparent.length + 1);
      final given = switch (spelling) {
        'with /' => '$parent\\$lastPart'.replaceAll(r'\', '/'),
        'with a .. part' =>
          '$grandparent\\Elsewhere\\..\\$parentName\\$lastPart',
        _ => '$parent\\$lastPart',
      };
      final environment = {'USERPROFILE': given};

      final copied = await copyFromAbout(
        tester,
        homeFolder: DiagnosticsService.defaultHomeFolder(
          environment: environment,
        )!,
        homeFolderShortForm: DiagnosticsService.defaultHomeFolderShortForm(
          environment: environment,
        ),
        logFolder: logFolderWith(
          'Job: $shortForm\\a.png\n'
          'Native: ${shortForm.toLowerCase().replaceAll(r'\', '/')}/b.png\n',
        ),
      );

      expect(copied, contains(r'Job: ~\a.png'));
      expect(copied, contains('Native: ~/b.png'));
    }, skip: spelling == 'on a share' && !tempDriveShared);
  }

  for (final onAShare in [false, true]) {
    for (final slash in [r'\', '/']) {
      testWidgets(r'never contains the home folder when %USERPROFILE% carries '
          r'the \\?\ prefix, '
          '${onAShare ? 'on a share' : 'on a drive'}, with $slash', (
        tester,
      ) async {
        final folder = Directory('${tempFolder().path}\\Home Of Test User')
          ..createSync();
        var longForm = folder.resolveSymbolicLinksSync();
        if (onAShare) longForm = throughTheShare(longForm);
        final shortForm = windowsShortForm(longForm)!;
        final environment = {
          'USERPROFILE': withThePathLimitPrefix(longForm)
              .replaceAll(r'\', slash),
        };

        final copied = await copyFromAbout(
          tester,
          homeFolder: DiagnosticsService.defaultHomeFolder(
            environment: environment,
          )!,
          homeFolderShortForm: DiagnosticsService.defaultHomeFolderShortForm(
            environment: environment,
          ),
          logFolder: logFolderWith(
            'Job: $longForm\\a.png\n'
            'Native: ${shortForm.toLowerCase().replaceAll(r'\', '/')}/b.png\n',
          ),
        );

        expect(copied, contains(r'Job: ~\a.png'));
        expect(copied, contains('Native: ~/b.png'));
      }, skip: onAShare && !tempDriveShared);
    }
  }

  group('the short form Windows gives a folder', () {
    test('names a folder with a long name, in other words', () {
      final folder = Directory('${tempFolder().path}\\Home Of Test User')
        ..createSync();

      final shortForm = windowsShortForm(folder.path);

      expect(shortForm, isNotNull);
      expect(shortForm!.toLowerCase(), isNot(folder.path.toLowerCase()));
      expect(FileSystemEntity.identicalSync(folder.path, shortForm), isTrue);
    });

    test('is none for a folder that does not exist', () {
      final folder = '${tempFolder().path}\\Missing Home Of Test User';

      expect(windowsShortForm(folder), isNull);
    });
  });

  test('the long form Windows gives a folder that does not exist is none', () {
    final folder = '${tempFolder().path}\\Missing Home Of Test User';

    expect(windowsLongForm(folder), isNull);
  });

  group('the default home folder', () {
    test('is none without %USERPROFILE%', () {
      const environment = <String, String>{};

      expect(
        DiagnosticsService.defaultHomeFolder(environment: environment),
        isNull,
      );
      expect(
        DiagnosticsService.defaultHomeFolderShortForm(environment: environment),
        isNull,
      );
    });

    test('is %USERPROFILE% as it is, with no short form, when the folder '
        'does not exist', () {
      final missing = '${tempFolder().path}\\Missing Home Of Test User';
      final environment = {'USERPROFILE': missing};

      expect(
        DiagnosticsService.defaultHomeFolder(environment: environment),
        missing,
      );
      expect(
        DiagnosticsService.defaultHomeFolderShortForm(environment: environment),
        isNull,
      );
    });
  });

  testWidgets(
    'when the Engine fails to start, its crash is copied but never shown',
    (tester) async {
      final clipboard = mockClipboard(tester);
      await pumpApp(
        tester,
        FakeEngine().start,
        logFolder: logFolderWith('$crash\n'),
      );

      expect(
        find.text(
          'MintMancer could not start its processing engine. Please '
          'reinstall MintMancer.',
        ),
        findsOneWidget,
      );
      final copied = await copyDiagnostics(tester, clipboard);

      expect(copied, contains('Engine: failed to start'));
      expect(copied, contains('Devices:\n  (none reported)'));
      expect(copied, contains(crash));
      expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
      expect(find.textContaining('Traceback'), findsNothing);
      expect(find.textContaining('RuntimeError'), findsNothing);
    },
  );

  group('why the Engine failed to start', () {
    const failureMessage =
        'MintMancer could not start its processing engine. Please reinstall '
        'MintMancer.';
    const missingPython =
        r'C:\Users\Test\mintmancer\engine\.venv\Scripts\missing-python.exe';

    /// Starts the App with the real Engine starter, in a debug build unless
    /// [release], and copies the diagnostics once the Engine has failed.
    Future<String> copyAfterRealStart(
      WidgetTester tester, {
      required Map<String, String> environment,
      required bool release,
    }) async {
      final clipboard = mockClipboard(tester);
      await pumpApp(
        tester,
        engineProcessStarter(
          environment: {'LOCALAPPDATA': tempFolder().path, ...environment},
          release: release,
          readRuntimePackages: readRuntimePackages,
        ),
        settle: false,
      );
      // Starting a process is real I/O, outside the test's fake clock.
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
      return copyDiagnostics(tester, clipboard);
    }

    void expectNoHomeFolder(String copied) {
      expect(copied.toLowerCase(), isNot(contains(r'c:\users\test')));
    }

    testWidgets('a debug build names the Python from the variable and the '
        'error', (tester) async {
      final copied = await copyAfterRealStart(
        tester,
        environment: {enginePythonVariable: missingPython},
        release: false,
      );

      expect(copied, contains('Engine: failed to start\n'));
      expect(
        copied,
        contains(
          r'  Python: ~\mintmancer\engine\.venv\Scripts\missing-python.exe',
        ),
      );
      expect(copied, contains('  Python from: MINTMANCER_ENGINE_PYTHON\n'));
      expect(
        copied,
        contains(
          "  Error: the Engine's Python doesn't exist: "
          r'~\mintmancer\engine\.venv\Scripts\missing-python.exe'
          ' (OS error 2)\n',
        ),
      );
      expect(copied, contains('  Stderr before the handshake:\n    (none)\n'));
      expectNoHomeFolder(copied);
    });

    testWidgets('a release build ignores the variable', (tester) async {
      final copied = await copyAfterRealStart(
        tester,
        environment: {enginePythonVariable: missingPython},
        release: true,
      );

      expect(copied, isNot(contains('missing-python.exe')));
      expect(
        copied,
        contains(RegExp(r'  Python: .*\\engine\\python\\python\.exe\n')),
      );
      expect(
        copied,
        contains(
          '  Python from: the installed layout (MINTMANCER_ENGINE_PYTHON is '
          'ignored in a release build)\n',
        ),
      );
      expect(
        copied,
        contains(
          RegExp(
            r"  Error: the Engine's Python doesn't exist: \S.* \(OS error 2\)\n",
          ),
        ),
      );
      expectNoHomeFolder(copied);
    });

    testWidgets('leaves a Python name not found on PATH to Windows to look '
        'for', (tester) async {
      final copied = await copyAfterRealStart(
        tester,
        environment: {
          enginePythonVariable: 'mintmancer-no-such-python',
          'PATH': tempFolder().path,
        },
        release: false,
      );

      expect(copied, contains('  Python: mintmancer-no-such-python\n'));
      expect(copied, contains(RegExp(r'  Error: \S.*\(OS error 2\)\n')));
      expect(copied, isNot(contains("doesn't exist")));
    });

    testWidgets('names the error of a Python that exists but cannot start', (
      tester,
    ) async {
      final python = File('${tempFolder().path}\\python.exe')
        ..writeAsStringSync('not a program');

      final copied = await copyAfterRealStart(
        tester,
        environment: {enginePythonVariable: python.path},
        release: false,
      );

      expect(copied, contains(RegExp(r'  Error: \S.*\(OS error \d+\)\n')));
      expect(copied, isNot(contains('(OS error 267)')));
    });

    testWidgets('says when the variable is not set', (tester) async {
      final copied = await copyAfterRealStart(
        tester,
        environment: const {},
        release: false,
      );

      expect(
        copied,
        contains(RegExp(r'  Python: .*\\engine\\python\\python\.exe\n')),
      );
      expect(
        copied,
        contains(
          '  Python from: the installed layout (MINTMANCER_ENGINE_PYTHON is '
          'not set)\n',
        ),
      );
    });

    testWidgets('copies the exit code and stderr of an Engine that stops '
        'before the handshake, never showing them', (tester) async {
      const traceback =
          'Traceback (most recent call last):\n'
          '  File "C:\\Users\\Test\\mintmancer\\engine\\run.py", line 1\n'
          "ModuleNotFoundError: No module named 'torch'\n";
      final clipboard = mockClipboard(tester);
      await pumpApp(
        tester,
        FakeEngine(stderrText: traceback, exitCodeWithoutHello: 3).start,
      );
      expect(find.text(failureMessage), findsOneWidget);

      final copied = await copyDiagnostics(tester, clipboard);

      expect(
        copied,
        contains(
          'Engine: failed to start\n'
          r'  Python: ~\mintmancer\engine\.venv\Scripts\python.exe'
          '\n'
          '  Python from: MINTMANCER_ENGINE_PYTHON\n'
          r'  Packages folder: ~\mintmancer\engine\.dev-packages'
          '\n'
          '  Packages folder from: MINTMANCER_PACKAGES_DIR\n'
          '  Runtime packages:\n'
          '    (none)\n'
          '  Exit code: 3\n'
          '  Stderr before the handshake:\n'
          '    Traceback (most recent call last):\n'
          '      File "~\\mintmancer\\engine\\run.py", line 1\n'
          "    ModuleNotFoundError: No module named 'torch'\n",
        ),
      );
      expect(copied, isNot(contains('  Error:')));
      expectNoHomeFolder(copied);
      expect(find.textContaining('ModuleNotFoundError'), findsNothing);
    });

    testWidgets('keeps only the start of a long stderr', (tester) async {
      final clipboard = mockClipboard(tester);
      await pumpApp(
        tester,
        FakeEngine(
          stderrText: [for (var i = 1; i <= 1000; i++) 'stderr line $i']
              .join('\n'),
        ).start,
      );

      final copied = await copyDiagnostics(tester, clipboard);

      expect(copied, contains('    stderr line 1\n'));
      expect(copied, isNot(contains('stderr line 1000')));
      final stderr = copied
          .split('Stderr before the handshake:\n')
          .last
          .split('\n\nDevices:')
          .first;
      expect(stderr.length, lessThan(6 * 1024));
    });
  });

  group('the packages folder', () {
    /// Starts the App with its real Engine starter, in a debug build unless
    /// [release], reading its environment variables from [environment], with
    /// [home] as the home folder and a fake Engine in place of the Engine's
    /// process, and copies the diagnostics from About.
    Future<String> copyAfterStart(
      WidgetTester tester, {
      required Map<String, String> environment,
      required Directory home,
      bool release = false,
    }) async {
      final clipboard = mockClipboard(tester);
      final engine = FakeEngine(hello: helloResult());
      await pumpApp(
        tester,
        engineProcessStarter(
          environment: environment,
          release: release,
          readRuntimePackages: readRuntimePackages,
          spawn: engine.spawn,
        ),
        homeFolder: home.path,
        settle: false,
      );
      await pumpUntilSpawned(tester, engine);
      await openAbout(tester);
      return copyDiagnostics(tester, clipboard);
    }

    void expectNoHomeFolder(String copied, Directory home) {
      expect(copied.toLowerCase(), isNot(contains(home.path.toLowerCase())));
    }

    testWidgets('names the folder from MINTMANCER_PACKAGES_DIR', (
      tester,
    ) async {
      final home = tempFolder();

      final copied = await copyAfterStart(
        tester,
        home: home,
        environment: {
          enginePythonVariable:
              '${home.path}\\mintmancer\\engine\\.venv\\Scripts\\python.exe',
          packagesFolderVariable:
              '${home.path}\\mintmancer\\engine\\.dev-packages',
          'LOCALAPPDATA': '${home.path}\\AppData\\Local',
        },
      );

      expect(
        copied,
        contains(
          'Engine: ready\n'
          r'  Python: ~\mintmancer\engine\.venv\Scripts\python.exe'
          '\n'
          '  Python from: MINTMANCER_ENGINE_PYTHON\n'
          r'  Packages folder: ~\mintmancer\engine\.dev-packages'
          '\n'
          '  Packages folder from: MINTMANCER_PACKAGES_DIR\n'
          '  Runtime packages:\n'
          '    (none)\n'
          '\n'
          'Devices:\n',
        ),
      );
      expectNoHomeFolder(copied, home);
    });

    testWidgets('names the default folder', (tester) async {
      final home = tempFolder();

      final copied = await copyAfterStart(
        tester,
        home: home,
        environment: {'LOCALAPPDATA': '${home.path}\\AppData\\Local'},
      );

      expect(
        copied,
        contains(
          r'  Packages folder: ~\AppData\Local\MintMancer\packages'
          '\n'
          '  Packages folder from: the default folder '
          '(MINTMANCER_PACKAGES_DIR is not set)\n',
        ),
      );
      expectNoHomeFolder(copied, home);
    });

    testWidgets('says that a release build ignored MINTMANCER_PACKAGES_DIR', (
      tester,
    ) async {
      final home = tempFolder();

      final copied = await copyAfterStart(
        tester,
        home: home,
        environment: {
          packagesFolderVariable:
              '${home.path}\\mintmancer\\engine\\.dev-packages',
          'LOCALAPPDATA': '${home.path}\\AppData\\Local',
        },
        release: true,
      );

      expect(
        copied,
        contains(
          r'  Packages folder: ~\AppData\Local\MintMancer\packages'
          '\n'
          '  Packages folder from: the default folder '
          '(MINTMANCER_PACKAGES_DIR is ignored in a release build)\n',
        ),
      );
      expect(copied, isNot(contains('.dev-packages')));
      expectNoHomeFolder(copied, home);
    });

    testWidgets('lists the Runtime packages on the import path and those '
        'skipped, with why', (tester) async {
      final home = tempFolder();
      final packages = Directory('${home.path}\\packages');
      installPackage(packages, runtimeManifest('torch-cuda', '2.5.1'));
      installPackage(
        packages,
        runtimeManifest(
          'torch-cuda',
          '2.6.0',
          importPaths: ['${home.path.replaceAll(r'\', '/')}/torch'],
        ),
        valid: false,
      );
      installManifestText(packages, 'ncnn-vulkan', '1.0.0', 'not JSON');
      installPackage(packages, modelManifest('realesrgan-x4plus', '1.0.0'));

      final copied = await copyAfterStart(
        tester,
        home: home,
        environment: {
          packagesFolderVariable: packages.path,
          'LOCALAPPDATA': '${home.path}\\AppData\\Local',
        },
      );

      expect(
        copied,
        contains(
          '  Runtime packages:\n'
          '    ncnn-vulkan 1.0.0: skipped: package.json is not JSON\n'
          '    torch-cuda 2.6.0: skipped: an import path breaks the '
          'RelativePath rule: "~/torch"\n'
          '    torch-cuda 2.5.1: on the import path\n'
          '\n',
        ),
      );
      expectNoHomeFolder(copied, home);
    });
  });

  testWidgets('the reinstall screen copies diagnostics too', (tester) async {
    final clipboard = mockClipboard(tester);
    await pumpApp(
      tester,
      FakeEngine(
        hello: helloResult(protocolVersion: 0),
        validateResponses: false,
      ).start,
    );

    final copied = await copyDiagnostics(tester, clipboard);

    expect(
      copied,
      contains('Engine: incompatible (protocol 0, App expects 2)'),
    );
    expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
  });

  testWidgets('diagnostics are in English whatever the App language', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = [const Locale('vi', 'VN')];
    final clipboard = mockClipboard(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
    await tester.tap(find.text('Giới thiệu'));
    await tester.pumpAndSettle();

    final copied = await copyDiagnostics(
      tester,
      clipboard,
      label: 'Sao chép thông tin chẩn đoán',
    );

    expect(copied, startsWith('MintMancer diagnostics\nApp version: 1.0.0'));
    expect(
      find.text('Đã sao chép thông tin chẩn đoán vào bộ nhớ tạm.'),
      findsOneWidget,
    );
  });
}
