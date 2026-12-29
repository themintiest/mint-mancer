// Choosing the Model that Image Upscaling Jobs run with, in the side panel.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app.dart';
import 'support/fake_engine.dart';
import 'support/image_files.dart';
import 'support/model_download.dart';

final setting = find.byKey(const ValueKey('model-setting'));

void main() {
  FakeEngine engineWith(List<Map<String, Object?>> models) =>
      FakeEngine(hello: helloResult(models: models));

  /// Starts a Job, and returns the Model it names.
  Future<Object?> modelOfJob(WidgetTester tester, FakeEngine engine) async {
    await dropFiles(tester, [ImageFiles(tempFolder()).png('a.png', 40, 30)]);
    await tester.tap(find.widgetWithText(FilledButton, 'Upscale'));
    await tester.pumpAndSettle();
    return engine.jobRuns.single['model'];
  }

  File savedModel(String id) => tempSettingsFile()
    ..createSync(recursive: true)
    ..writeAsStringSync('{"models": {"image_upscaling": "$id"}}');

  testWidgets('the chosen Model runs the Job and is remembered', (
    tester,
  ) async {
    final settings = tempSettingsFile();
    final engine = engineWith([defaultModel, fastModel]);
    await pumpApp(tester, engine.start, settingsFile: settings);

    expect(find.textContaining('The most detail'), findsOneWidget);
    await tester.tap(setting);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fast').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('Much faster'), findsOneWidget);
    expect(await modelOfJob(tester, engine), fastModelId);
    await pumpUntil(
      tester,
      settings.existsSync,
      reason: 'the settings were never saved',
    );
    expect(
      (jsonDecode(settings.readAsStringSync())
          as Map<String, Object?>)['models'],
      {'image_upscaling': fastModelId},
    );
  });

  testWidgets('without a choice, the high quality Model runs the Job', (
    tester,
  ) async {
    final engine = engineWith([fastModel, defaultModel]);
    await pumpApp(tester, engine.start);
    expect(await modelOfJob(tester, engine), 'RealESRGAN_x4plus');
  });

  testWidgets('a saved Model runs the Job', (tester) async {
    final engine = engineWith([defaultModel, fastModel]);
    await pumpApp(tester, engine.start, settingsFile: savedModel(fastModelId));
    expect(await modelOfJob(tester, engine), fastModelId);
  });

  testWidgets('a saved Model that is gone gives way to another, and the App '
      'says so', (tester) async {
    final engine = engineWith([defaultModel]);
    await pumpApp(tester, engine.start, settingsFile: savedModel(fastModelId));

    expect(find.textContaining('The Model you chose can’t'), findsOneWidget);
    expect(await modelOfJob(tester, engine), 'RealESRGAN_x4plus');
  });

  testWidgets('the Model can’t be changed while a Job runs', (tester) async {
    final engine = engineWith([defaultModel, fastModel]);
    await pumpApp(tester, engine.start);
    await modelOfJob(tester, engine);
    expect(tester.widget<DropdownButton<String>>(setting).onChanged, isNull);
  });

  testWidgets('one Model and no downloads leave nothing to choose', (
    tester,
  ) async {
    await pumpApp(tester, engineWith([defaultModel]).start);
    expect(setting, findsNothing);
  });

  testWidgets('the Models page lists what is installed', (tester) async {
    final engine = engineWith([
      defaultModel,
      unusable(fastModel, 'missing_files'),
    ]);
    await pumpApp(tester, engine.start);
    await tester.tap(find.text('Models'));
    await tester.pumpAndSettle();
    expect(find.text('RealESRGAN_x4plus'), findsOneWidget);
    expect(find.text('Can’t be used right now.'), findsOneWidget);
    expect(find.text('Find Models'), findsNothing);
  });
}
