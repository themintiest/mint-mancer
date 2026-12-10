import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';

import 'support/app.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';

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
  }) async {
    final clipboard = mockClipboard(tester);
    await pumpApp(
      tester,
      engine ?? FakeEngine(hello: helloResult()).start,
      logFolder: logFolder,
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
        'cuda:0: cuda, NVIDIA GeForce RTX 5070, 12.0 GB, driver 621.40; usable',
      ),
    );
    expect(
      copied,
      contains('cpu: cpu, AMD Ryzen 5 7500F 6-Core Processor; usable'),
    );
    expect(copied, endsWith('first line\nlast line\n'));
    expect(find.text('Diagnostics copied to the clipboard.'), findsOneWidget);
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
      contains('Engine: incompatible (protocol 0, App expects 1)'),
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
