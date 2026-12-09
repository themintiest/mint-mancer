import 'package:mintmancer/src/engine_client/engine_connection.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';

/// The protocol version this App speaks. Must equal `x-protocol-version` in
/// protocol/protocol.schema.json.
const protocolVersion = 1;

/// The kind of a [Device].
enum DeviceKind { cuda, cpu, other }

/// Why a [Device] can't be used: a code from the protocol schema, and its
/// parameters. Codes this App doesn't know are kept as they are.
class DeviceReason {
  const DeviceReason(this.code, [this.params = const {}]);

  final String code;
  final Map<String, String> params;
}

/// A Device the Engine detected.
///
/// [id] is opaque: pass it back to the Engine unchanged.
class Device {
  const Device({
    required this.id,
    required this.kind,
    this.name,
    this.memoryBytes,
    this.driverVersion,
    this.reason,
  });

  final String id;
  final DeviceKind kind;
  final String? name;
  final int? memoryBytes;
  final String? driverVersion;

  /// Why the Device can't be used, or null when it can.
  final DeviceReason? reason;

  bool get usable => reason == null;
}

/// What the Engine reported in its handshake.
class EngineInfo {
  const EngineInfo({required this.engineVersion, required this.devices});

  final String engineVersion;
  final List<Device> devices;
}

/// The Engine speaks a different protocol version than this App.
class ProtocolMismatchException implements Exception {
  ProtocolMismatchException({required this.found, required this.expected});

  final int found;
  final int expected;

  @override
  String toString() =>
      'ProtocolMismatchException(found $found, expected $expected)';
}

/// Starts the Engine, runs the handshake and stops the Engine.
class EngineService {
  EngineService(this._start);

  final EngineStarter _start;
  EngineConnection? _connection;

  /// Starts the Engine and runs `engine.hello`.
  ///
  /// Throws [ProtocolMismatchException] if the Engine speaks another protocol
  /// version, and [EngineConnectionException] if it stops or misbehaves.
  Future<EngineInfo> connect() async {
    final connection = await EngineConnection.start(_start);
    _connection = connection;
    final result = await connection.call('engine.hello');
    final found = result['protocol_version'];
    if (found is! int || found != protocolVersion) {
      await stop();
      throw ProtocolMismatchException(
        found: found is int ? found : 0,
        expected: protocolVersion,
      );
    }
    return EngineInfo(
      engineVersion: result['engine_version'] as String? ?? '',
      devices: [
        for (final device in result['devices'] as List<Object?>? ?? const [])
          if (device is Map<String, Object?>) _device(device),
      ],
    );
  }

  /// Stops the Engine.
  Future<void> stop() async {
    final connection = _connection;
    _connection = null;
    await connection?.close();
  }

  static Device _device(Map<String, Object?> json) {
    final reason = json['reason'];
    return Device(
      id: json['id'] as String? ?? '',
      kind: switch (json['kind']) {
        'cuda' => DeviceKind.cuda,
        'cpu' => DeviceKind.cpu,
        _ => DeviceKind.other,
      },
      name: json['name'] as String?,
      memoryBytes: json['memory_bytes'] as int?,
      driverVersion: json['driver_version'] as String?,
      reason: json['status'] == 'usable'
          ? null
          : reason is Map<String, Object?>
          ? DeviceReason(reason['code'] as String? ?? '', {
              for (final MapEntry(:key, :value)
                  in (reason['params'] as Map<String, Object?>? ?? const {})
                      .entries)
                key: '$value',
            })
          : const DeviceReason(''),
    );
  }
}
