import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/services/settings_service.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/mintmancer_app.dart';

/// A settings file in a new temporary folder, deleted after the test. The
/// file itself doesn't exist yet, nor does its parent folder.
File tempSettingsFile() {
  final dir = Directory.systemTemp.createTempSync('mintmancer_test_');
  addTearDown(() => dir.delete(recursive: true));
  return File('${dir.path}/MintMancer/settings.json');
}

/// An Engine that starts but never answers, so the App stays in "starting".
Future<EngineProcess> silentEngine() => Completer<EngineProcess>().future;

/// Pumps the whole App, loading its settings from [settingsFile] (a new
/// temporary one by default), and returns its [SettingsCubit].
///
/// Pass `settle: false` when the screen animates without end, such as a
/// spinner.
Future<SettingsCubit> pumpApp(
  WidgetTester tester,
  EngineStarter start, {
  File? settingsFile,
  bool settle = true,
}) async {
  final service = SettingsService(settingsFile ?? tempSettingsFile());
  final settings = (await tester.runAsync(() => SettingsCubit.load(service)))!;
  await tester.pumpWidget(
    MintMancerApp(
      engineCubit: EngineCubit(EngineService(start)),
      settingsCubit: settings,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  return settings;
}

/// Changes the language as the Settings screen does, waits for the settings
/// file to be written, and lets the App rebuild.
Future<void> setLanguage(
  WidgetTester tester,
  SettingsCubit settings,
  LanguagePreference language,
) async {
  await tester.runAsync(() => settings.setLanguage(language));
  await tester.pumpAndSettle();
}

/// Changes the color scheme as the Settings screen does, waits for the
/// settings file to be written, and lets the App rebuild.
Future<void> setColorScheme(
  WidgetTester tester,
  SettingsCubit settings,
  ColorSchemePreference colorScheme,
) async {
  await tester.runAsync(() => settings.setColorScheme(colorScheme));
  await tester.pumpAndSettle();
}

/// Removes the App, as when it exits, so that it can be pumped again.
Future<void> closeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}
