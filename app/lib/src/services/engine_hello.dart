import 'package:mintmancer/src/services/protocol_types.dart';

/// What the Engine reported in its answer to `engine.hello`. Anything that
/// doesn't have the expected shape or type is left out or read as missing,
/// so that no answer can break the App.
EngineInfo readEngineHello(Map<String, Object?> result) => EngineInfo(
  engineVersion: _string(result['engine_version']) ?? '',
  devices: [for (final device in _objects(result['devices'])) _device(device)],
  models: [
    for (final model in _objects(result['models']))
      Model(
        id: _string(model['id']) ?? '',
        architecture: _string(model['architecture']) ?? '',
        runtimes: [
          if (model['runtimes'] case final List<Object?> runtimes)
            ...runtimes.whereType<String>(),
        ],
        devices: switch (model['devices']) {
          final List<Object?> devices => devices.whereType<String>().toList(),
          _ => null,
        },
        package: _string(model['package']) ?? '',
        license: _license(model['license']),
        reason: _unavailability(model, ok: 'usable'),
      ),
  ],
  runtimes: [
    for (final runtime in _objects(result['runtimes']))
      Runtime(
        id: _string(runtime['id']) ?? '',
        reason: _unavailability(runtime, ok: 'available'),
      ),
  ],
  packages: [
    for (final package in _objects(result['packages']))
      InstalledPackage(
        id: _string(package['id']) ?? '',
        version: _string(package['version']) ?? '',
        kind: _string(package['kind']),
        license: _license(package['license']),
        reason: _unavailability(package, ok: 'ok'),
      ),
  ],
);

/// The objects in a list from the handshake; anything else is skipped.
Iterable<Map<String, Object?>> _objects(Object? list) =>
    (list is List<Object?> ? list : const <Object?>[])
        .whereType<Map<String, Object?>>();

String? _string(Object? value) => value is String ? value : null;

PackageLicense? _license(Object? license) => switch (license) {
  {'id': final String id, 'files': final List<Object?> files} => PackageLicense(
    id: id,
    files: files.whereType<String>().toList(),
  ),
  _ => null,
};

int? _int(Object? value) => value is int ? value : null;

/// A reason's code and its parameters, each as text; null when [reason]
/// isn't an object.
(String, Map<String, String>)? _reason(Object? reason) {
  if (reason is! Map<String, Object?>) return null;
  return (
    _string(reason['code']) ?? '',
    {
      if (reason['params'] case final Map<String, Object?> params)
        for (final MapEntry(:key, :value) in params.entries) key: '$value',
    },
  );
}

/// Null when [json]'s `status` is [ok]; otherwise its `reason`. A status
/// this App doesn't know counts as unusable, with an empty code.
Unavailability? _unavailability(
  Map<String, Object?> json, {
  required String ok,
}) {
  if (json['status'] == ok) return null;
  final (code, params) =
      _reason(json['reason']) ?? ('', const <String, String>{});
  return Unavailability(code, params);
}

Device _device(Map<String, Object?> json) {
  final reason = _reason(json['reason']);
  return Device(
    id: _string(json['id']) ?? '',
    kind: switch (json['kind']) {
      'gpu' => DeviceKind.gpu,
      'cpu' => DeviceKind.cpu,
      _ => DeviceKind.other,
    },
    name: _string(json['name']),
    memoryBytes: _int(json['memory_bytes']),
    vendorId: _int(json['vendor_id']),
    deviceId: _int(json['device_id']),
    gpuType: switch (json['gpu_type']) {
      'discrete' => GpuType.discrete,
      'integrated' => GpuType.integrated,
      'virtual' => GpuType.virtual,
      null => null,
      _ => GpuType.other,
    },
    driverVersion: _string(json['driver_version']),
    reason: json['status'] == 'usable'
        ? null
        : switch (reason) {
            (final code, final params) => DeviceReason(code, params),
            null => const DeviceReason(''),
          },
  );
}
