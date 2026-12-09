// The screens in Vietnamese, whose strings run longer than English, at the
// App's minimum window size. Any overflow fails the test. Add each new screen
// and state here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

/// The smallest the App's window can be.
const minimumWindowSize = Size(900, 600);

void main() {
  final screens = <String, EngineStarter Function()>{
    'Engine starting': () => silentEngine,
    // The rest settle; the spinner above never does.
    'Devices: usable GPU': () => FakeEngine(hello: helloResult()).start,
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
      tester.view.physicalSize = minimumWindowSize;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.localesTestValue = [const Locale('vi', 'VN')];
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);

      await pumpApp(tester, engine(), settle: screen != 'Engine starting');

      expect(
        Localizations.localeOf(tester.element(find.byType(Scaffold))),
        const Locale('vi'),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
