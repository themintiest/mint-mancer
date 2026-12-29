// The screens in Vietnamese, whose strings run longer than English, at the
// App's minimum window size. Any overflow fails the test. Add each new screen
// and state here.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/catalog_source.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';

import 'support/app.dart';
import 'support/catalog_server.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';
import 'support/model_download.dart';

const picture = r'C:\Users\Test\Pictures\ảnh_bãi_biển_hoàng_hôn_rất_dài.jpg';

Future<void> openRailEntry(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(const ValueKey('navigation-rail')),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

/// A readable image with a long Vietnamese name, [width] × [height] px.
String longNamedImage(int width, int height) =>
    ImageFiles(tempFolder())
        .png('ảnh_bãi_biển_hoàng_hôn_rất_dài.png', width, height);

/// Chooses a readable image and starts upscaling it.
Future<void> startJob(WidgetTester tester) async {
  await dropFiles(tester, [longNamedImage(1200, 800)]);
  await tester.tap(find.widgetWithText(FilledButton, 'Phóng to ảnh'));
  await tester.pumpAndSettle();
}

/// Screens reached by acting on the App once it has started with a usable
/// GPU, each checked after the action.
final actions = <String, Future<void> Function(WidgetTester, FakeEngine)>{
  'Image chosen, unreadable': (tester, _) => dropFiles(tester, [picture]),
  'Several files dropped': (tester, _) => dropFiles(tester, [picture, picture]),
  'Replace the current image?': (tester, _) async {
    await dropFiles(tester, [picture]);
    await dropFiles(tester, [picture]);
  },
  'Files dragged over the window': (tester, _) async {
    await dragFilesOver(tester);
    await tester.pumpAndSettle();
  },
  'Image chosen, readable': (tester, _) =>
      dropFiles(tester, [longNamedImage(1200, 800)]),
  'Size refusal: use a smaller scale': (tester, _) =>
      dropFiles(tester, [longNamedImage(5000, 3000)]),
  'Size refusal: too large': (tester, _) =>
      dropFiles(tester, [longNamedImage(9000, 6000)]),
  'Job running': (tester, engine) async {
    await startJob(tester);
    await tester.pump(const Duration(seconds: 30));
    engine.progress(42, 100);
    await tester.pumpAndSettle();
  },
  'Job finished': (tester, engine) async {
    await startJob(tester);
    engine.succeed();
    await tester.pumpAndSettle();
  },
  'Job finished, Preview at 1:1': (tester, engine) async {
    await startJob(tester);
    engine.succeed();
    await tester.pumpAndSettle();
    await tester.tap(find.text('1:1'));
    await tester.pumpAndSettle();
    expect(find.text('Độ phân giải đầy đủ'), findsOneWidget);
  },
  'Job finished and Exported': (tester, engine) async {
    answerFileDialogs(
      tester,
      save: '${tempFolder().path}${Platform.pathSeparator}a.png',
    );
    await startJob(tester);
    engine.succeed();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Xuất ảnh…'));
    await pumpUntilFound(tester, find.text('Đã xuất'));
    expect(find.text('Đã xuất'), findsOneWidget);
  },
  'Discard the result?': (tester, engine) async {
    await startJob(tester);
    engine.succeed();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đổi cài đặt'));
    await tester.pumpAndSettle();
    expect(find.text('Bỏ kết quả?'), findsOneWidget);
  },
  'Close MintMancer?': (tester, engine) async {
    await startJob(tester);
    engine.succeed();
    await tester.pumpAndSettle();
    unawaited(tester.binding.handleRequestAppExit());
    await tester.pumpAndSettle();
    expect(find.text('Đóng MintMancer?'), findsOneWidget);
  },
  'Export failed': (tester, engine) async {
    answerFileDialogs(
      tester,
      save: [
        tempFolder().path,
        'missing',
        'a.png',
      ].join(Platform.pathSeparator),
    );
    await startJob(tester);
    engine.succeed();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Xuất ảnh…'));
    await pumpUntilFound(
      tester,
      find.textContaining('không thể xuất ảnh vào vị trí đó'),
    );
  },
  'Job cancelled': (tester, engine) async {
    await startJob(tester);
    await tester.tap(find.text('Hủy'));
    await tester.pumpAndSettle();
  },
  for (final code in [
    'out_of_memory',
    'out_of_ram',
    'unsupported_input',
    'model_unavailable',
    'internal',
  ])
    'Error: $code': (tester, engine) async {
      await startJob(tester);
      engine.fail(code);
      await tester.pumpAndSettle();
    },
  'Result too large for WebP': (tester, _) async {
    final folder = tempFolder();
    await dropFiles(tester, [ImageFiles(folder).webp('anh.webp', 4096, 3072)]);
    await tester.ensureVisible(find.text('Giống ảnh gốc'));
    await tester.tap(find.text('Giống ảnh gốc'));
    await tester.pumpAndSettle();
    expect(find.text('Lưu dạng PNG'), findsOneWidget);
  },
  'Error card and size refusal together': (tester, engine) async {
    await startJob(tester);
    engine.fail('out_of_memory');
    await tester.pumpAndSettle();
    await dropFiles(tester, [longNamedImage(5000, 3000)]);
    await tester.tap(find.widgetWithText(FilledButton, 'Thay ảnh'));
    await tester.pumpAndSettle();
  },
  'Job on the CPU for this image only': (tester, engine) async {
    await startJob(tester);
    engine.fail('out_of_memory');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Dùng bộ xử lý (CPU)'));
    await tester.tap(find.text('Dùng bộ xử lý (CPU)'));
    await tester.pumpAndSettle();
    expect(find.text('Chỉ dùng cho ảnh này'), findsOneWidget);
  },
  'Models': (tester, _) => openRailEntry(tester, 'Mô hình'),
  'Settings': (tester, _) => openRailEntry(tester, 'Cài đặt'),
  'About': (tester, _) => openRailEntry(tester, 'Giới thiệu'),
  'Diagnostics copied': (tester, _) async {
    await openRailEntry(tester, 'Giới thiệu');
    await copyDiagnostics(
      tester,
      mockClipboard(tester),
      label: 'Sao chép thông tin chẩn đoán',
    );
  },
  'View license': (tester, _) async {
    await openRailEntry(tester, 'Giới thiệu');
    await tester.tap(find.text('Xem giấy phép'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  },
};

void setVietnamese(WidgetTester tester) {
  tester.platformDispatcher.localesTestValue = [const Locale('vi', 'VN')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
}

void main() {
  final screens = <String, EngineStarter Function()>{
    'Engine starting': () => silentEngine,
    // The rest settle; the spinner above never does.
    'Image Workspace, empty, usable GPU': () =>
        FakeEngine(hello: helloResult()).start,
    'Device card: NVIDIA driver too old for PyTorch': () => FakeEngine(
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
    'Device card: no GPU, unnamed CPU': () => FakeEngine(
      hello: helloResult(
        devices: [
          {
            'id': 'gpu',
            'kind': 'gpu',
            'status': 'unusable',
            'reason': {'code': 'no_gpu', 'params': <String, Object?>{}},
          },
          {'id': 'cpu', 'kind': 'cpu', 'status': 'usable'},
        ],
      ),
    ).start,
    'Device card: GPUs not checked': () => FakeEngine(
      hello: helloResult(
        devices: [
          {
            'id': 'gpu',
            'kind': 'gpu',
            'status': 'unusable',
            'reason': {
              'code': 'detection_failed',
              'params': <String, Object?>{},
            },
          },
          cpu,
        ],
      ),
    ).start,
    for (final code in ['no_fp16', 'no_cuda'])
      'Device card: GPU refused, $code': () => FakeEngine(
        hello: helloResult(
          devices: [
            {
              ...usableGpu,
              'status': 'unusable',
              'reason': {'code': code, 'params': <String, Object?>{}},
            },
            cpu,
          ],
        ),
      ).start,
    'Device card: no Vulkan driver': () => FakeEngine(
      hello: helloResult(
        devices: [
          {
            'id': 'gpu',
            'kind': 'gpu',
            'status': 'unusable',
            'reason': {
              'code': 'no_vulkan_driver',
              'params': <String, Object?>{},
            },
          },
          cpu,
        ],
      ),
    ).start,
    'Device card: no Runtime available': () => FakeEngine(
      hello: helloResult(
        devices: [
          for (final device in [usableGpu, cpu])
            {
              ...device,
              'status': 'unusable',
              'reason': {
                'code': 'runtime_unavailable',
                'params': <String, Object?>{},
              },
            },
        ],
      ),
    ).start,
    'Device card: a reason the App does not know': () => FakeEngine(
      hello: helloResult(
        devices: [
          {
            ...usableGpu,
            'status': 'unusable',
            'reason': {'code': 'gpu_on_fire', 'params': <String, Object?>{}},
          },
          cpu,
        ],
      ),
      validateResponses: false,
    ).start,
    'Device card: integrated GPU, not used': () =>
        FakeEngine(hello: helloResult(devices: [integratedGpu, cpu])).start,
    'Device card: integrated GPU, and a discrete one refused': () => FakeEngine(
      hello: helloResult(
        devices: [
          {
            ...usableGpu,
            'status': 'unusable',
            'reason': {'code': 'no_fp16', 'params': <String, Object?>{}},
          },
          integratedGpu,
          cpu,
        ],
      ),
    ).start,
    'Reinstall needed': () => FakeEngine(
      hello: helloResult(protocolVersion: 0),
      validateResponses: false,
    ).start,
    'Engine failed': () => FakeEngine().start,
    'No usable Model': () => FakeEngine(
      hello: helloResult(models: [], packages: []),
    ).start,
  };

  for (final MapEntry(key: screen, value: engine) in screens.entries) {
    testWidgets('$screen fits in Vietnamese at the minimum size', (
      tester,
    ) async {
      setVietnamese(tester);

      await pumpApp(
        tester,
        engine(),
        settle: screen != 'Engine starting',
        windowSize: minimumWindowSize,
      );

      expect(
        Localizations.localeOf(tester.element(find.byType(Scaffold).first)),
        const Locale('vi'),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Device card: integrated GPU chosen fits in Vietnamese at the '
      'minimum size', (tester) async {
    setVietnamese(tester);
    await pumpApp(
      tester,
      FakeEngine(hello: helloResult(devices: [integratedGpu, cpu])).start,
      windowSize: minimumWindowSize,
    );
    await openRailEntry(tester, 'Cài đặt');
    await tester.ensureVisible(find.byKey(const ValueKey('device-override')));
    await tester.tap(find.byKey(const ValueKey('device-override')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('AMD Radeon(TM) Graphics').last);
    await tester.pumpAndSettle();
    await openRailEntry(tester, 'Hình ảnh');

    expect(find.textContaining('Đồ họa tích hợp có thể'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Engine failed after a change fits in Vietnamese at the '
      'minimum size', (tester) async {
    setVietnamese(tester);
    late final FakeEngines engines;
    engines = FakeEngines(
      () => engines.started.isEmpty
          ? FakeEngine(hello: helloResult())
          : FakeEngine(),
    );
    late EngineSupervisor supervisor;
    await pumpApp(
      tester,
      engines.start,
      windowSize: minimumWindowSize,
      onSupervisor: (created) => supervisor = created,
    );

    unawaited(supervisor.withEngineStopped(() async {}));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('không khởi động lại được sau khi thay đổi'),
      findsOneWidget,
    );
    expect(find.text('Thử lại'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final MapEntry(key: screen, value: act) in actions.entries) {
    testWidgets('$screen fits in Vietnamese at the minimum size', (
      tester,
    ) async {
      setVietnamese(tester);
      final engine = FakeEngine(hello: helloResult());
      await pumpApp(tester, engine.start, windowSize: minimumWindowSize);

      await act(tester, engine);

      expect(
        Localizations.localeOf(tester.element(find.byType(Scaffold).first)),
        const Locale('vi'),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Error: engine_crashed fits in Vietnamese at the minimum size', (
    tester,
  ) async {
    setVietnamese(tester);
    final engines = FakeEngines(() => FakeEngine(hello: helloResult()));
    await pumpApp(tester, engines.start, windowSize: minimumWindowSize);
    await startJob(tester);

    engines.current.crash();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('error-card')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (situation, chosen, devices) in [
    ('GPU chosen in Settings', gpuId, [usableGpu, cpu]),
    (
      'no usable CPU',
      null,
      [
        usableGpu,
        {
          ...cpu,
          'status': 'unusable',
          'reason': {
            'code': 'runtime_unavailable',
            'params': <String, Object?>{},
          },
        },
      ],
    ),
  ]) {
    testWidgets('GPU off after two crashes, $situation, fits in Vietnamese at '
        'the minimum size', (tester) async {
      setVietnamese(tester);
      final file = tempSettingsFile();
      if (chosen != null) {
        await tester.runAsync(() async {
          await file.parent.create(recursive: true);
          await file.writeAsString('{"device": "$chosen"}');
        });
      }
      final engines = FakeEngines(
        () => FakeEngine(hello: helloResult(devices: devices)),
      );
      await pumpApp(
        tester,
        engines.start,
        settingsFile: file,
        windowSize: minimumWindowSize,
      );

      await startJob(tester);
      engines.current.crash();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Thử lại'));
      await tester.pumpAndSettle();
      expect(engines.current.jobRuns.single['device'], gpuId);
      engines.current.crash();
      await tester.pumpAndSettle();

      expect(
        find.textContaining('gặp sự cố hai lần khi phóng to ảnh'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('No usable Model, image chosen fits in Vietnamese at the minimum '
      'size', (tester) async {
    setVietnamese(tester);
    final engine = FakeEngine(
      hello: helloResult(models: [], packages: []),
    );
    await pumpApp(tester, engine.start, windowSize: minimumWindowSize);

    await dropFiles(tester, [longNamedImage(5000, 3000)]);

    expect(find.byKey(const ValueKey('no-model-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('size-card')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final chosen in [null, gpuId]) {
    testWidgets('No Model for the GPU, Device in Settings: $chosen, fits in '
        'Vietnamese at the minimum size', (tester) async {
      setVietnamese(tester);
      final settings = tempSettingsFile()..createSync(recursive: true);
      settings.writeAsStringSync(
        chosen == null ? '{}' : '{"device": "$chosen"}',
      );
      final engine = FakeEngine(
        hello: helloResult(
          models: [
            {
              ...defaultModel,
              'devices': ['cpu'],
            },
          ],
        ),
      );
      await pumpApp(
        tester,
        engine.start,
        settingsFile: settings,
        windowSize: minimumWindowSize,
      );
      await dropFiles(tester, [longNamedImage(5000, 3000)]);
      expect(
        find.byKey(const ValueKey('no-model-card')),
        chosen == null ? findsNothing : findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final (situation, chosen, devices) in [
    ('Device chosen in Settings', 'cpu', [usableGpu, cpu]),
    (
      'Device chosen in Settings unavailable, driver too old',
      gpuId,
      [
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
  ]) {
    testWidgets('$situation, image chosen fits in Vietnamese at the minimum '
        'size', (tester) async {
      setVietnamese(tester);
      final file = tempSettingsFile();
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsString('{"device": "$chosen"}');
      });
      final engine = FakeEngine(hello: helloResult(devices: devices));
      await pumpApp(
        tester,
        engine.start,
        settingsFile: file,
        windowSize: minimumWindowSize,
      );

      await dropFiles(tester, [longNamedImage(5000, 3000)]);

      expect(find.byKey(const ValueKey('size-card')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Processing device choices fit in Vietnamese at the minimum '
      'size', (tester) async {
    setVietnamese(tester);
    final engine = FakeEngine(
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
    );
    await pumpApp(tester, engine.start, windowSize: minimumWindowSize);
    await openRailEntry(tester, 'Cài đặt');

    await tester.tap(find.byKey(const ValueKey('device-override')));
    await tester.pumpAndSettle();

    expect(find.text('Tự động (khuyến nghị)'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('The choice of the Model fits in Vietnamese at the minimum '
      'size', (tester) async {
    setVietnamese(tester);
    final file = tempSettingsFile()
      ..createSync(recursive: true)
      ..writeAsStringSync('{"models": {"image_upscaling": "gone"}}');
    final engine = FakeEngine(
      hello: helloResult(models: [defaultModel, fastModel]),
    );
    await pumpApp(
      tester,
      engine.start,
      settingsFile: file,
      windowSize: minimumWindowSize,
    );
    expect(find.textContaining('mô hình bạn đã chọn'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('model-setting')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('A damaged Model fits in Vietnamese at the minimum '
      'size', (tester) async {
    setVietnamese(tester);
    final engine = FakeEngine(hello: helloResult());
    final key = (await tester.runAsync(() => SigningKey.of(1)))!;
    await pumpApp(
      tester,
      engine.start,
      windowSize: minimumWindowSize,
      catalogSource: CatalogSource(url: Uri(), trustedKeys: [key.trusted]),
    );
    await startJob(tester);
    engine.fail('model_unavailable');
    await tester.pumpAndSettle();
    expect(find.text('Mở trang Mô hình'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (installed, action) in [
    ('1.0.0', 'Tải lại…'),
    ('1.1.0', 'Thay bằng phiên bản 1.0.0…'),
  ]) {
    testWidgets('A listed Model with $installed installed fits in Vietnamese '
        'at the minimum size', (tester) async {
      setVietnamese(tester);
      final app = await ModelDownload.start(tester);
      Directory('${app.packages.path}/$fastModelId/$installed')
          .createSync(recursive: true);
      await app.publish((s) => s.publish([TestPackage(s)]));
      await app.openModels(label: 'Mô hình', windowSize: minimumWindowSize);
      await app.tap(find.text('Tìm mô hình'));
      await app.waitFor(find.text(action));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Downloading a Model fits in Vietnamese at the minimum size', (
    tester,
  ) async {
    setVietnamese(tester);
    final app = await ModelDownload.start(tester);
    final until = Completer<void>();
    app.server.waits[packageFile] = (after: 200, until: until);
    await app.publish((s) => s.publish([TestPackage(s)]));
    await app.openModels(label: 'Mô hình', windowSize: minimumWindowSize);
    await app.tap(find.text('Tìm mô hình'));
    await app.waitFor(find.text('Tải về…'));
    expect(find.text('Một mô hình nhỏ và nhanh.'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await app.tap(find.text('Tải về…'));
    await app.waitFor(find.textContaining(fastModelLicense.trim()));
    expect(tester.takeException(), isNull);

    // It downloads, then breaks off.
    await app.tap(find.widgetWithText(FilledButton, 'Tải về'));
    await app.waitFor(find.textContaining('MB /'));
    expect(tester.takeException(), isNull);
    await app.tap(find.text('Hủy'));
    await app.waitFor(find.text('Tải về…'));
    until.complete();
    app.server.waits.clear();

    app.server.cutOff[packageFile] = 300;
    await app.tap(find.text('Tải về…'));
    await app.waitFor(find.textContaining(fastModelLicense.trim()));
    await app.tap(find.widgetWithText(FilledButton, 'Tải về'));
    await app.waitFor(find.textContaining('không kết nối được'));
    expect(tester.takeException(), isNull);
  });
}
