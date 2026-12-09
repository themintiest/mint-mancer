import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';

final _windows = TargetPlatformVariant.only(TargetPlatform.windows);

void main() {
  // A load cached by an earlier test never completes under a later test's
  // fake clock.
  setUp(rootBundle.clear);

  testWidgets('a Device name and its reason can be dragged across and copied', (
    tester,
  ) async {
    final clipboard = _mockClipboard(tester);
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
    await pumpApp(tester, engine.start);

    const name = 'NVIDIA GeForce RTX 5070';
    const reason =
        'NVIDIA driver 531.18 is too old; version 570.65 or newer is needed';
    await _drag(tester, _start(tester, name), _end(tester, reason));
    await _pressCtrlC(tester);

    expect(clipboard.text, allOf(startsWith(name), endsWith(reason)));
  }, variant: _windows);

  testWidgets('the Engine failure message can be copied', (tester) async {
    final clipboard = _mockClipboard(tester);
    await pumpApp(tester, FakeEngine().start);

    const message =
        'MintMancer could not start its processing engine. '
        'Please reinstall MintMancer.';
    await _drag(tester, _start(tester, message), _end(tester, message));
    await _pressCtrlC(tester);

    expect(clipboard.text, message);
  }, variant: _windows);

  testWidgets('the reinstall screen can be copied', (tester) async {
    final clipboard = _mockClipboard(tester);
    final engine = FakeEngine(
      hello: helloResult(protocolVersion: 0),
      validateResponses: false,
    );
    await pumpApp(tester, engine.start);

    const body =
        'Some of MintMancer’s parts don’t match each other. Reinstall '
        'MintMancer to fix this. Your images are not affected.';
    await _drag(tester, _start(tester, body), _end(tester, body));
    await _pressCtrlC(tester);

    expect(clipboard.text, body);
  }, variant: _windows);

  testWidgets('a dialog body can be copied', (tester) async {
    final clipboard = _mockClipboard(tester);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
    await _openLicense(tester);

    final license = find.textContaining('GNU GENERAL PUBLIC LICENSE');
    const heading = 'GNU GENERAL PUBLIC LICENSE';
    final at = tester.widget<Text>(license).data!.indexOf(heading);
    await _drag(
      tester,
      _caret(tester, license, at),
      _caret(tester, license, at + heading.length),
    );
    await _pressCtrlC(tester);

    expect(clipboard.text, heading);
  }, variant: _windows);

  for (final (language, copy, selectAll) in [
    (LanguagePreference.english, 'Copy', 'Select all'),
    (LanguagePreference.vietnamese, 'Sao chép', 'Chọn tất cả'),
  ]) {
    testWidgets('right-clicking selected text offers $copy and $selectAll', (
      tester,
    ) async {
      final settings = await pumpApp(
        tester,
        FakeEngine(hello: helloResult()).start,
      );
      await setLanguage(tester, settings, language);

      const name = 'NVIDIA GeForce RTX 5070';
      await _drag(tester, _start(tester, name), _end(tester, name));
      // Windows opens the menu when the button is released.
      final rightClick = await tester.startGesture(
        _caret(tester, find.text(name), 3),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await rightClick.up();
      await tester.pumpAndSettle();
      await rightClick.removePointer();

      expect(find.text(copy), findsOneWidget);
      expect(find.text(selectAll), findsOneWidget);
    }, variant: _windows);
  }

  testWidgets('clicking outside a dialog still closes it', (tester) async {
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);
    await _openLicense(tester);
    final license = find.textContaining('GNU GENERAL PUBLIC LICENSE');
    await _drag(
      tester,
      _caret(tester, license, 0),
      _caret(tester, license, 40),
    );

    await tester.tapAt(const Offset(20, 20), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
  }, variant: _windows);

  testWidgets('Ctrl+O still opens an image while text is selected', (
    tester,
  ) async {
    final openCalls = answerOpenDialog(tester, null);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    const name = 'NVIDIA GeForce RTX 5070';
    await _drag(tester, _start(tester, name), _end(tester, name));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(openCalls, hasLength(1));
  }, variant: _windows);

  testWidgets('dragging on the rail and on controls selects nothing', (
    tester,
  ) async {
    final clipboard = _mockClipboard(tester);
    final openCalls = answerOpenDialog(tester, null);
    await pumpApp(tester, FakeEngine(hello: helloResult()).start);

    Future<void> dragAndCopy(Finder target, {String near = 'Devices'}) async {
      // Clicking readable text first gives its selectable area focus, so
      // Ctrl+C would copy whatever the drag selected.
      await tester.tapAt(_start(tester, near), kind: PointerDeviceKind.mouse);
      await tester.pump(kDoubleTapTimeout);
      final box = tester.getRect(target);
      await _drag(tester, box.centerLeft, box.centerRight);
      await _pressCtrlC(tester);
      expect(clipboard.text, anyOf(isNull, isEmpty), reason: '$target');
    }

    await dragAndCopy(find.text('Image'));
    await dragAndCopy(find.text('Choose an image…'));

    await tester.tap(find.text('Choose an image…'));
    await tester.pumpAndSettle();
    expect(openCalls, hasLength(1));

    await dropFiles(tester, ['a.png', 'b.png']);
    await dragAndCopy(
      find.text(
        'MintMancer works on one image at a time. Drop a single image.',
      ),
      near: 'Drop an image here',
    );

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await dragAndCopy(find.text('Dark'), near: 'Language');
    await dragAndCopy(find.text('System default').first, near: 'Language');
  }, variant: _windows);
}

/// Opens About's license dialog and waits for its text to load.
Future<void> _openLicense(WidgetTester tester) async {
  await tester.tap(find.text('About'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('View license'));
  await tester.pump();
  // The license loads from the asset bundle, outside the test's fake clock.
  while (find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

class _Clipboard {
  String? text;
}

/// Stands in for the Windows clipboard.
_Clipboard _mockClipboard(WidgetTester tester) {
  final clipboard = _Clipboard();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        clipboard.text = (call.arguments as Map)['text'] as String?;
      case 'Clipboard.getData':
        return {'text': clipboard.text};
      case 'Clipboard.hasStrings':
        return {'value': clipboard.text != null};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}

/// The window position of the caret before character [offset] of the text
/// [finder] shows, halfway down its line.
Offset _caret(WidgetTester tester, Finder finder, int offset) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: finder, matching: find.byType(RichText)).first,
  );
  final position = TextPosition(offset: offset);
  final caret = paragraph.getOffsetForCaret(position, Rect.zero);
  final height = paragraph.getFullHeightForCaret(position);
  return paragraph.localToGlobal(caret + Offset(0, height / 2));
}

Offset _start(WidgetTester tester, String text) =>
    _caret(tester, find.text(text), 0);

Offset _end(WidgetTester tester, String text) =>
    _caret(tester, find.text(text), text.length);

/// Drags the mouse from [from] to [to], as when selecting text.
Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveTo(to);
  await tester.pump();
  await gesture.up();
  await gesture.removePointer();
  await tester.pumpAndSettle();
}

Future<void> _pressCtrlC(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}
