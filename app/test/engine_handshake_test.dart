import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

void main() {
  test('the App speaks the protocol version in the schema', () {
    expect(protocolVersion, protocolSchema['x-protocol-version']);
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
    expect(find.byKey(const ValueKey('device-card')), findsNothing);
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
      ({required readAgain}) async =>
          throw const OSError('The system cannot find the file'),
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
