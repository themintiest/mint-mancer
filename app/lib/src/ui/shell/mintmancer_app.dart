import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/theme/app_theme.dart';
import 'package:mintmancer/src/ui/shell/app_shell.dart';
import 'package:mintmancer/src/ui/shell/exit_guard.dart';
import 'package:mintmancer/src/ui/shell/licenses.dart';

/// Root widget of the MintMancer App.
///
/// It owns [engineCubit], [jobQueueCubit], [packageCatalogCubit],
/// [settingsCubit] and [diagnosticsCubit]: it starts the Engine when shown,
/// and stops it when the App exits or this widget goes away.
class MintMancerApp extends StatefulWidget {
  const MintMancerApp({
    super.key,
    required this.engineCubit,
    required this.jobQueueCubit,
    required this.packageCatalogCubit,
    required this.settingsCubit,
    required this.diagnosticsCubit,
  });

  final EngineCubit engineCubit;

  /// The Job queue, which runs Jobs on [engineCubit]'s Engine.
  final JobQueueCubit jobQueueCubit;

  /// The Packages to download, which it installs with [engineCubit]'s Engine
  /// stopped.
  final PackageCatalogCubit packageCatalogCubit;
  final SettingsCubit settingsCubit;
  final DiagnosticsCubit diagnosticsCubit;

  @override
  State<MintMancerApp> createState() => _MintMancerAppState();
}

class _MintMancerAppState extends State<MintMancerApp> {
  late final AppLifecycleListener _lifecycle;
  late final _navigation = NavigationCubit(widget.settingsCubit);
  final _incomingFiles = IncomingFilesCubit();
  final _exitGuard = ExitGuard();

  @override
  void initState() {
    super.initState();
    registerLicenses();
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
    widget.jobQueueCubit.removeLeftovers();
    unawaited(widget.engineCubit.start());
  }

  /// Closes the App unless a Workspace keeps it open. Outputs that weren't
  /// Exported by then are deleted.
  Future<AppExitResponse> _onExitRequested() async {
    if (!await _exitGuard.mayExit()) return AppExitResponse.cancel;
    await widget.engineCubit.close();
    widget.jobQueueCubit.discardAll();
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(widget.jobQueueCubit.close());
    unawaited(widget.packageCatalogCubit.close());
    unawaited(widget.engineCubit.close());
    unawaited(_navigation.close());
    unawaited(_incomingFiles.close());
    unawaited(widget.settingsCubit.close());
    unawaited(widget.diagnosticsCubit.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepositoryProvider.value(value: _exitGuard, child: _providers());
  }

  Widget _providers() {
    return MultiBlocProvider(
      providers: [
        BlocProvider.value(value: widget.engineCubit),
        BlocProvider.value(value: widget.jobQueueCubit),
        BlocProvider.value(value: widget.packageCatalogCubit),
        BlocProvider.value(value: widget.settingsCubit),
        BlocProvider.value(value: widget.diagnosticsCubit),
        BlocProvider.value(value: _navigation),
        BlocProvider.value(value: _incomingFiles),
      ],
      child: BlocBuilder<SettingsCubit, Settings>(
        builder: (context, settings) => MaterialApp(
          title: 'MintMancer',
          theme: lightTheme,
          darkTheme: darkTheme,
          themeMode: _themeMode(settings.colorScheme),
          locale: _locale(settings.language),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const AppShell(),
        ),
      ),
    );
  }

  /// The locale for [language]; null follows Windows, and an unsupported
  /// Windows language resolves to the first supported locale, English.
  static Locale? _locale(LanguagePreference language) => switch (language) {
    LanguagePreference.system => null,
    LanguagePreference.english => const Locale('en'),
    LanguagePreference.vietnamese => const Locale('vi'),
  };

  static ThemeMode _themeMode(ColorSchemePreference colorScheme) =>
      switch (colorScheme) {
        ColorSchemePreference.system => ThemeMode.system,
        ColorSchemePreference.light => ThemeMode.light,
        ColorSchemePreference.dark => ThemeMode.dark,
      };
}
