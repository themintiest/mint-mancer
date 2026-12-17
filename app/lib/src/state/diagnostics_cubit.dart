import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/diagnostics_service.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';

export 'package:mintmancer/src/services/diagnostics_service.dart'
    show appVersion;

/// Whether diagnostics are being copied.
enum DiagnosticsStatus { idle, copying }

/// Copies diagnostics for a problem report to the clipboard: the App version,
/// the Engine's state, what it was started with, Devices, Runtimes, Models
/// and Packages, why it failed to start, the App's record of Engine events,
/// and the end of the Engine's log.
class DiagnosticsCubit extends Cubit<DiagnosticsStatus> {
  DiagnosticsCubit(this._service, this._engine) : super(DiagnosticsStatus.idle);

  final DiagnosticsService _service;
  final EngineCubit _engine;

  /// Puts the diagnostics on the clipboard.
  Future<void> copy() async {
    emit(DiagnosticsStatus.copying);
    try {
      final engine = _engine.state;
      final text = await _service.report(
        engine: switch (engine) {
          EngineStarting() => 'starting',
          EngineStopping() => 'stopped for a change',
          EngineReady(cpuOnly: false) => 'ready',
          EngineReady(cpuOnly: true) =>
            'ready; Jobs on the CPU for this session after repeated GPU '
                'crashes',
          EngineIncompatible(:final found, :final expected) =>
            'incompatible (protocol $found, App expects $expected)',
          EngineFailed(plannedRestart: false) => 'failed to start',
          EngineFailed(plannedRestart: true) =>
            'failed to start again after a change',
        },
        devices: engine is EngineReady ? engine.devices : const [],
        runtimes: engine is EngineReady ? engine.runtimes : const [],
        models: engine is EngineReady ? engine.models : const [],
        packages: engine is EngineReady ? engine.packages : const [],
        launch: engine.launch,
        startFailure: engine is EngineFailed ? engine.startFailure : null,
        events: _engine.events,
      );
      await Clipboard.setData(ClipboardData(text: text));
    } finally {
      if (!isClosed) emit(DiagnosticsStatus.idle);
    }
  }
}
