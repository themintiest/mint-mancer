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

  testWidgets('a Model that can’t run on the Device isn’t offered or used', (
    tester,
  ) async {
    final engine = engineWith([
      {
        ...defaultModel,
        'devices': [gpuId, 'cpu'],
      },
      {
        ...fastModel,
        'devices': ['cpu'],
      },
    ]);
    await pumpApp(tester, engine.start, settingsFile: savedModel(fastModelId));

    expect(find.textContaining('The Model you chose can’t'), findsOneWidget);
    final offered = tester.widget<DropdownButton<String>>(setting).items!;
    expect(offered.map((item) => item.value), ['RealESRGAN_x4plus']);
    await tester.tap(find.text('Models'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Can’t run on the device'), findsOneWidget);
    await tester.tap(find.text('Image'));
    await tester.pumpAndSettle();
    expect(await modelOfJob(tester, engine), 'RealESRGAN_x4plus');
  });

  testWidgets('choosing another Model clears the error about the last one', (
    tester,
  ) async {
    final engine = engineWith([defaultModel, fastModel]);
    await pumpApp(tester, engine.start, settingsFile: savedModel(fastModelId));
    await modelOfJob(tester, engine);
    engine.fail('model_unavailable');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('error-card')), findsOneWidget);

    await tester.tap(setting);
    await tester.pumpAndSettle();
    await tester.tap(find.text('High quality').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('error-card')), findsNothing);
  });

  testWidgets('Automatic passes over a graphics card no Model runs on', (
    tester,
  ) async {
    final engine = engineWith([
      {
        ...defaultModel,
        'devices': ['cpu'],
      },
    ]);
    await pumpApp(tester, engine.start);

    expect(
      find.textContaining('No installed Model can run on your graphics card'),
      findsOneWidget,
    );
    expect(await modelOfJob(tester, engine), 'RealESRGAN_x4plus');
    expect(engine.jobRuns.single['device'], 'cpu');
  });

  testWidgets('without a Model for the Device chosen in Settings, no Job can '
      'start, and the App says why', (tester) async {
    final engine = engineWith([
      {
        ...defaultModel,
        'devices': ['cpu'],
      },
    ]);
    final settings = tempSettingsFile()
      ..createSync(recursive: true)
      ..writeAsStringSync('{"device": "$gpuId"}');
    await pumpApp(tester, engine.start, settingsFile: settings);
    await dropFiles(tester, [ImageFiles(tempFolder()).png('a.png', 40, 30)]);

    expect(find.byKey(const ValueKey('no-model-card')), findsOneWidget);
    expect(find.textContaining('Copy diagnostics and include'), findsNothing);
    final upscale = find.widgetWithText(FilledButton, 'Upscale');
    expect(tester.widget<FilledButton>(upscale).onPressed, isNull);
    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Processing device').hitTestable(), findsOneWidget);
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
