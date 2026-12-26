import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the App put on the clipboard.
class MockClipboard {
  String? text;
}

/// Stands in for the Windows clipboard.
MockClipboard mockClipboard(WidgetTester tester) {
  final clipboard = MockClipboard();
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

/// Taps **Copy diagnostics** and waits until the diagnostics, which read the
/// log outside the test's fake clock, are on [clipboard].
Future<String> copyDiagnostics(
  WidgetTester tester,
  MockClipboard clipboard, {
  String label = 'Copy diagnostics',
}) async {
  clipboard.text = null;
  // It can be below the visible part of the page at the minimum window size.
  await tester.ensureVisible(find.text(label));
  await tester.pump();
  await tester.tap(find.text(label));
  for (var i = 0; i < 100 && clipboard.text == null; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
  return clipboard.text!;
}
