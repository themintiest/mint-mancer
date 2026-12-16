import 'package:mintmancer/src/services/protocol_types.dart';

/// What the Engine reported in its answer to `engine.hello`. Anything that
/// doesn't have the expected shape is left out or read as empty, so that a
/// newer Engine's additions never break the App.
EngineInfo readEngineHello(Map<String, Object?> result) => EngineInfo(
  engineVersion: result['engine_version'] as String? ?? '',
  devices: [
    for (final device in result['devices'] as List<Object?>? ?? const [])
      if (device is Map<String, Object?>) _device(device),
  ],
  models: [
    for (final model in _objects(result['models']))
      Model(
        id: model['id'] as String? ?? '',
        architecture: model['architecture'] as String? ?? '',
        runtimes: [
          for (final runtime in model['runtimes'] as List<Object?>? ?? [])
            if (runtime is String) runtime,
        ],
        package: model['package'] as String? ?? '',
        reason: _unavailability(model, ok: 'usable'),
      ),
  ],
  runtimes: [
    for (final runtime in _objects(result['runtimes']))
      Runtime(
        id: runtime['id'] as String? ?? '',
        reason: _unavailability(runtime, ok: 'available'),
      ),
  ],
  packages: [
    for (final package in _objects(result['packages']))
      InstalledPackage(
        id: package['id'] as String? ?? '',
        version: package['version'] as String? ?? '',
        kind: package['kind'] as String?,
        reason: _unavailability(package, ok: 'ok'),
      ),
  ],
);

/// The objects in a list from the handshake; anything else is skipped.
Iterable<Map<String, Object?>> _objects(Object? list) =>
    (list is List<Object?> ? list : const <Object?>[])
        .whereType<Map<String, Object?>>();

/// Null when [json]'s `status` is [ok]; otherwise its `reason`. A status
/// this App doesn't know counts as unusable, with an empty code.
Unavailability? _unavailability(
  Map<String, Object?> json, {
  required String ok,
}) {
  if (json['status'] == ok) return null;
  final reason = json['reason'];
  if (reason is! Map<String, Object?>) return const Unavailability('');
  return Unavailability(reason['code'] as String? ?? '', {
    for (final MapEntry(:key, :value)
        in (reason['params'] as Map<String, Object?>? ?? const {}).entries)
      key: '$value',
  });
}

Device _device(Map<String, Object?> json) {
  final reason = json['reason'];
  return Device(
    id: json['id'] as String? ?? '',
    kind: switch (json['kind']) {
      'gpu' => DeviceKind.gpu,
      'cpu' => DeviceKind.cpu,
      _ => DeviceKind.other,
    },
    name: json['name'] as String?,
    memoryBytes: json['memory_bytes'] as int?,
    vendorId: json['vendor_id'] as int?,
    deviceId: json['device_id'] as int?,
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
