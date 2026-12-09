import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/ui/shell/mintmancer_app.dart';

import 'support/fake_engine.dart';

Future<void> pumpApp(WidgetTester tester, EngineStarter start) async {
  await tester.pumpWidget(
    MintMancerApp(engineCubit: EngineCubit(EngineService(start))),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('the App speaks the protocol version in the schema', () {
    expect(protocolVersion, protocolSchema['x-protocol-version']);
  });

  testWidgets('shows the detected Devices after the handshake', (tester) async {
    final engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start);

    expect(engine.requests, hasLength(1));
    expect(find.text('NVIDIA GeForce RTX 5070'), findsOneWidget);
    expect(find.text('Ready · 12.0 GB'), findsOneWidget);
    expect(
      find.text('CPU: AMD Ryzen 5 7500F 6-Core Processor'),
      findsOneWidget,
    );
  });

  testWidgets('explains that there is no NVIDIA GPU', (tester) async {
    final engine = FakeEngine(
      hello: helloResult(
        devices: [
          {
            'id': 'cuda',
            'kind': 'cuda',
            'status': 'unusable',
            'reason': {'code': 'no_nvidia_gpu', 'params': <String, Object?>{}},
          },
          cpu,
        ],
      ),
    );
    await pumpApp(tester, engine.start);

    expect(find.text('No NVIDIA graphics card found'), findsOneWidget);
    expect(find.text('Ready · slow'), findsOneWidget);
  });

  testWidgets('explains that the NVIDIA driver is too old', (tester) async {
    final engine = FakeEngine(
      hello: helloResult(
        devices: [
          {
            ...usableGpu,
            'driver_version': '531.18',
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
    await pumpApp(tester, engine.start);

    expect(
      find.text(
        'NVIDIA driver 531.18 is too old; version 570.65 or newer is needed',
      ),
      findsOneWidget,
    );
  });

  testWidgets('explains that the NVIDIA GPU could not be checked', (
    tester,
  ) async {
    final engine = FakeEngine(
      hello: helloResult(
        devices: [
          {
            'id': 'cuda',
            'kind': 'cuda',
            'status': 'unusable',
            'reason': {
              'code': 'detection_failed',
              'params': <String, Object?>{},
            },
          },
          cpu,
        ],
      ),
    );
    await pumpApp(tester, engine.start);

    expect(
      find.text('The NVIDIA graphics card could not be checked'),
      findsOneWidget,
    );
  });

  testWidgets('tells the user to reinstall on a protocol version mismatch', (
    tester,
  ) async {
    final engine = FakeEngine(
      hello: helloResult(protocolVersion: protocolVersion + 1),
      validateResponses: false,
    );
    await pumpApp(tester, engine.start);

    expect(find.textContaining('Please reinstall MintMancer'), findsOneWidget);
    expect(find.text('NVIDIA GeForce RTX 5070'), findsNothing);
    expect(engine.killed, isTrue);
  });

  testWidgets('tells the user when the Engine stops during the handshake', (
    tester,
  ) async {
    final engine = FakeEngine();
    await pumpApp(tester, engine.start);

    expect(
      find.textContaining('could not start its processing engine'),
      findsOneWidget,
    );
  });

  testWidgets('tells the user when the Engine cannot be started', (
    tester,
  ) async {
    await pumpApp(
      tester,
      () async => throw const OSError('The system cannot find the file'),
    );

    expect(
      find.textContaining('could not start its processing engine'),
      findsOneWidget,
    );
  });

  testWidgets('stops the Engine when the App goes away', (tester) async {
    final engine = FakeEngine(hello: helloResult());
    await pumpApp(tester, engine.start);
    expect(engine.killed, isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    expect(engine.killed, isTrue);
  });
}
