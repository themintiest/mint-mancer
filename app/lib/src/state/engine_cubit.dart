import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/bundled_python_notices.dart';
import 'package:mintmancer/src/services/device_choice.dart';
import 'package:mintmancer/src/services/engine_supervisor.dart';
import 'package:mintmancer/src/services/model_choice.dart';
import 'package:mintmancer/src/services/package_licenses.dart';
import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/settings_service.dart';

export 'package:mintmancer/src/services/device_choice.dart'
    show CpuFallback, DeviceChoice, savedDevice;
export 'package:mintmancer/src/services/model_choice.dart' show ModelChoice;
export 'package:mintmancer/src/services/package_licenses.dart'
    show PackageLicenseText;
export 'package:mintmancer/src/services/protocol_types.dart'
    show
        Device,
        DeviceKind,
        DeviceReason,
        GpuType,
        InstalledPackage,
        Model,
        Runtime,
        Unavailability;

/// The Engine's state as the App sees it.
sealed class EngineState {
  const EngineState();

  /// Whether the Engine can take a Job: it is ready, with a usable Device,
  /// given the one the user [chosen] in Settings, and a Model that runs on it.
  bool canRunJobs(SavedDevice? chosen) => false;

  /// What the App started the Engine with, for diagnostics; null while it
  /// starts, or when that isn't known.
  EngineLaunch? get launch => null;
}

/// The Engine is starting, or the handshake hasn't finished.
class EngineStarting extends EngineState {
  const EngineStarting({this.launch});

  /// What the Engine was started with, once its process has started.
  @override
  final EngineLaunch? launch;
}

/// The Engine is stopped, or stopping, for a planned change, and is
/// started again afterwards. No Job is sent to it meanwhile.
class EngineStopping extends EngineState {
  const EngineStopping();
}

/// The handshake succeeded.
class EngineReady extends EngineState {
  const EngineReady(
    this.devices, {
    this.models = const [],
    this.runtimes = const [],
    this.packages = const [],
    this.launch,
    this.cpuOnly = false,
    this.engineVersion = '',
  });

  /// The Engine's own version.
  final String engineVersion;

  @override
  final EngineLaunch? launch;

  final List<Device> devices;

  /// Whether Jobs run on the CPU for the rest of the session, after repeated
  /// GPU crashes, whatever Device was chosen.
  final bool cpuOnly;

  /// Every Model of the installed Model packages, usable or not.
  final List<Model> models;
  final List<Runtime> runtimes;
  final List<InstalledPackage> packages;

  /// The Model a Job runs with on [device], given the id of the one the user
  /// [chosen] for its Task (null for none). See [chooseModel].
  ModelChoice modelChoice(String? chosen, Device? device) =>
      chooseModel(models, chosen, device: device);

  /// The Device Jobs run on, given the Device the user [chosen] in Settings
  /// (null for Automatic). See [chooseDevice].
  DeviceChoice deviceChoice(SavedDevice? chosen) =>
      chooseDevice(devices, chosen, models: models, cpuOnly: cpuOnly);

  /// The CPU, or null when it can't be used.
  Device? get usableCpu =>
      devices.where((d) => d.usable && d.kind == DeviceKind.cpu).firstOrNull;

  @override
  bool canRunJobs(SavedDevice? chosen) {
    final device = deviceChoice(chosen).device;
    return device != null && modelChoice(null, device).model != null;
  }
}

/// The Engine speaks another protocol version: the installation is broken.
class EngineIncompatible extends EngineState {
  const EngineIncompatible({
    required this.found,
    required this.expected,
    this.launch,
  });

  final int found;
  final int expected;

  @override
  final EngineLaunch? launch;
}

/// The Engine couldn't be started, or stopped during the handshake, or a
/// restarted Engine stopped again soon after it started, before it ran a Job
/// (see [EngineSupervisor]).
class EngineFailed extends EngineState {
  const EngineFailed([this.startFailure, this.plannedRestart = false]);

  /// Why, for diagnostics; null when nothing more is known.
  final EngineStartFailure? startFailure;

  /// Whether the Engine didn't come back after a planned change.
  final bool plannedRestart;

  @override
  EngineLaunch? get launch => startFailure?.launch;
}

/// Mirrors the Engine's status as [EngineSupervisor] reports it. Starting
/// the Cubit's Engine starts the supervisor's; closing the Cubit disposes it.
class EngineCubit extends Cubit<EngineState> {
  EngineCubit(this._supervisor) : super(_mirror(_supervisor.status)) {
    _packagesFolder = state.launch?.packagesFolder;
    _python = state.launch?.python;
    _statuses = _supervisor.statuses.listen((status) {
      if (isClosed) return;
      emit(_mirror(status));
      _packagesFolder = state.launch?.packagesFolder ?? _packagesFolder;
      _python = state.launch?.python ?? _python;
    });
  }

  /// The packages folder the App last started the Engine with, if any.
  String? _packagesFolder;

  /// The Python the App last started the Engine with, if any.
  String? _python;

  final EngineSupervisor _supervisor;
  late final StreamSubscription<EngineStatus> _statuses;

  /// The App's record of Engine events in this session, for diagnostics.
  EngineEventRecord get events => _supervisor.events;

  static EngineState _mirror(EngineStatus status) => switch (status) {
    EngineStatusStarting(:final launch) => EngineStarting(launch: launch),
    EngineStatusReady(:final info, :final launch, :final cpuOnly) =>
      EngineReady(
        info.devices,
        models: info.models,
        runtimes: info.runtimes,
        packages: info.packages,
        launch: launch,
        cpuOnly: cpuOnly,
        engineVersion: info.engineVersion,
      ),
    EngineStatusStopping() => const EngineStopping(),
    EngineStatusFailed(:final reason, :final plannedRestart) => EngineFailed(
      reason,
      plannedRestart,
    ),
    EngineStatusIncompatible(:final found, :final expected, :final launch) =>
      EngineIncompatible(found: found, expected: expected, launch: launch),
  };

  /// The license texts of the installed Packages, for About: those the
  /// Engine reported when it is ready, or else those the App reads from the
  /// manifests in the packages folder it last started the Engine with. None
  /// before it has known one.
  Future<List<PackageLicenseText>> packageLicenses() async =>
      switch ((state, _packagesFolder)) {
        (EngineReady(:final packages, :final models), _) => readPackageLicenses(
          packages,
          models,
        ),
        (_, final String folder) => readInstalledPackageLicenses(folder),
        _ => const [],
      };

  /// The notices for everything the bundled Python ships, for About: from
  /// the notices file next to the Python the App last started the Engine
  /// with. None before it has started one.
  Future<List<PackageLicenseText>> bundledPythonNotices() async =>
      switch (_python) {
        final String python => readBundledPythonNotices(python),
        null => const [],
      };

  /// Starts the Engine. See [EngineSupervisor.start].
  Future<void> start() => _supervisor.start();

  /// Starts a fresh Engine after it failed. See [EngineSupervisor.retry].
  Future<void> retry() => _supervisor.retry();

  @override
  Future<void> close() async {
    unawaited(_statuses.cancel());
    await _supervisor.dispose();
    return super.close();
  }
}
