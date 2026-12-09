import 'package:flutter/material.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/engine_service.dart';
import 'package:mintmancer/src/services/settings_service.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/theme/app_theme.dart';
import 'package:mintmancer/src/ui/shell/mintmancer_app.dart';

Future<void> main() async {
  registerFontLicense();
  final settingsCubit = await SettingsCubit.load(
    SettingsService(SettingsService.defaultFile()),
  );
  runApp(
    MintMancerApp(
      engineCubit: EngineCubit(EngineService(startEngineProcess)),
      settingsCubit: settingsCubit,
    ),
  );
}
