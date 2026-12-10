// The screens in Vietnamese, whose strings run longer than English, at the
// App's minimum window size. Any overflow fails the test. Add each new screen
// and state here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';

import 'support/app.dart';
import 'support/clipboard.dart';
import 'support/fake_engine.dart';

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

/// Screens reached by acting on the App once it has started with a usable
/// GPU, each checked after the action.
final actions = <String, Future<void> Function(WidgetTester)>{
  'Image chosen': (tester) => dropFiles(tester, [picture]),
  'Several files dropped': (tester) => dropFiles(tester, [picture, picture]),
  'Replace the current image?': (tester) async {
    await dropFiles(tester, [picture]);
    await dropFiles(tester, [picture]);
  },
  'Files dragged over the window': (tester) async {
    await dragFilesOver(tester);
    await tester.pumpAndSettle();
  },
  'Settings': (tester) => openRailEntry(tester, 'Cài đặt'),
  'About': (tester) => openRailEntry(tester, 'Giới thiệu'),
  'Diagnostics copied': (tester) async {
    await openRailEntry(tester, 'Giới thiệu');
    await copyDiagnostics(
      tester,
      mockClipboard(tester),
      label: 'Sao chép thông tin chẩn đoán',
    );
  },
  'View license': (tester) async {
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
    'Devices: NVIDIA driver too old': () => FakeEngine(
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
    'Devices: no NVIDIA GPU, unnamed CPU': () => FakeEngine(
      hello: helloResult(
        devices: [
          {
            'id': 'cuda',
            'kind': 'cuda',
            'status': 'unusable',
            'reason': {'code': 'no_nvidia_gpu', 'params': <String, Object?>{}},
          },
          {'id': 'cpu', 'kind': 'cpu', 'status': 'usable'},
        ],
      ),
    ).start,
    'Reinstall needed': () => FakeEngine(
      hello: helloResult(protocolVersion: 0),
      validateResponses: false,
    ).start,
    'Engine failed': () => FakeEngine().start,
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

  for (final MapEntry(key: screen, value: act) in actions.entries) {
    testWidgets('$screen fits in Vietnamese at the minimum size', (
      tester,
    ) async {
      setVietnamese(tester);
      await pumpApp(
        tester,
        FakeEngine(hello: helloResult()).start,
        windowSize: minimumWindowSize,
      );

      await act(tester);

      expect(
        Localizations.localeOf(tester.element(find.byType(Scaffold).first)),
        const Locale('vi'),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
