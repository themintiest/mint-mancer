import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/services/engine_service.dart';

export 'package:mintmancer/src/services/engine_service.dart'
    show Device, DeviceKind, DeviceReason;

/// The Engine's state as the App sees it.
sealed class EngineState {
  const EngineState();
}

/// The Engine is starting, or the handshake hasn't finished.
class EngineStarting extends EngineState {
  const EngineStarting();
}

/// The handshake succeeded.
class EngineReady extends EngineState {
  const EngineReady(this.devices);

  final List<Device> devices;
}

/// The Engine speaks another protocol version: the installation is broken.
class EngineIncompatible extends EngineState {
  const EngineIncompatible({required this.found, required this.expected});

  final int found;
  final int expected;
}

/// The Engine couldn't be started, or stopped during the handshake.
class EngineFailed extends EngineState {
  const EngineFailed();
}

/// Starts the Engine and holds what its handshake reported. Closing the Cubit
/// stops the Engine.
class EngineCubit extends Cubit<EngineState> {
  EngineCubit(this._service) : super(const EngineStarting());

  final EngineService _service;

  /// Starts the Engine and runs the handshake.
  Future<void> start() async {
    try {
      final info = await _service.connect();
      if (!isClosed) emit(EngineReady(info.devices));
    } on ProtocolMismatchException catch (e) {
      if (!isClosed) {
        emit(EngineIncompatible(found: e.found, expected: e.expected));
      }
    } on Exception {
      await _service.stop();
      if (!isClosed) emit(const EngineFailed());
    }
  }

  @override
  Future<void> close() async {
    await _service.stop();
    return super.close();
  }
}
