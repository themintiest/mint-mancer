import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/engine_service.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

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

    expect(find.text('MintMancer needs to be reinstalled'), findsOneWidget);
    expect(
      find.text(
        'Some of MintMancer’s parts don’t match each other. Reinstall '
        'MintMancer to fix this. Your images are not affected.',
      ),
      findsOneWidget,
    );
    expect(find.widgetWithText(FilledButton, 'Close'), findsOneWidget);
    expect(find.byKey(const ValueKey('navigation-rail')), findsNothing);
    expect(find.text('Drop an image here'), findsNothing);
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

    await closeApp(tester);

    expect(engine.killed, isTrue);
  });
}
