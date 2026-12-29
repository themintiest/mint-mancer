import 'package:flutter/material.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/catalog_service.dart';
import 'package:mintmancer/src/services/catalog_source.dart';
import 'package:mintmancer/src/services/diagnostics_service.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';
import 'package:mintmancer/src/services/package_installer.dart';
import 'package:mintmancer/src/services/runtime_packages.dart';
import 'package:mintmancer/src/services/settings_service.dart';
import 'package:mintmancer/src/state/diagnostics_cubit.dart';
import 'package:mintmancer/src/services/working_folder.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/state/job_queue_cubit.dart';
import 'package:mintmancer/src/state/package_catalog_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';
import 'package:mintmancer/src/ui/shell/mintmancer_app.dart';

Future<void> main() async {
  final settingsCubit = await SettingsCubit.load(
    SettingsService(SettingsService.defaultFile()),
  );
  final supervisor = EngineSupervisor(
    engineProcessStarter(readRuntimePackages: readRuntimePackages),
  );
  final engineCubit = EngineCubit(supervisor);
  final diagnostics = DiagnosticsService(
    logFolder: DiagnosticsService.defaultLogFolder(),
    homeFolder: DiagnosticsService.defaultHomeFolder(),
    homeFolderShortForm: DiagnosticsService.defaultHomeFolderShortForm(),
    windowsVersion: DiagnosticsService.defaultWindowsVersion(),
  );
  final catalogService = CatalogService(
    CatalogSource.ofThisApp(),
    acceptedFile: CatalogService.defaultAcceptedFile(),
  );
  final workingFolder = WorkingFolder(WorkingFolder.defaultDirectory());
  runApp(
    MintMancerApp(
      engineCubit: engineCubit,
      jobQueueCubit: JobQueueCubit(
        engineCubit,
        supervisor,
        workingFolder,
        settingsCubit,
      ),
      packageCatalogCubit: PackageCatalogCubit(
        engineCubit,
        catalogService,
        PackageInstaller(supervisor, catalogService, workingFolder),
      ),
      settingsCubit: settingsCubit,
      diagnosticsCubit: DiagnosticsCubit(diagnostics, engineCubit),
    ),
  );
}
