import 'package:mintmancer/src/services/protocol_types.dart';

/// Why Jobs run on the processor (CPU) when the App chose the Device itself.
enum CpuFallback {
  /// No GPU was found (`no_gpu`).
  noGpu,

  /// The NVIDIA driver is too old (`driver_too_old`); see
  /// [DeviceChoice.driverFound] and [DeviceChoice.driverRequired].
  driverTooOld,

  /// Detecting the GPUs failed (`detection_failed`).
  detectionFailed,

  /// No GPU can be used, for a reason this App doesn't recognize, or for none
  /// reported.
  unknown,
}

/// The Device Jobs run on, and what the user should know about the choice.
class DeviceChoice {
  const DeviceChoice({
    required this.device,
    this.chosenInSettings = false,
    this.overrideUnavailable = false,
    this.cpuFallback,
    this.driverFound,
    this.driverRequired,
    this.gpuOffForSession = false,
    this.settingsChoiceSetAside = false,
  });

  /// The Device, or null when none is usable.
  final Device? device;

  /// Whether [device] is the one the user chose in Settings.
  final bool chosenInSettings;

  /// Whether the user chose a Device in Settings that is missing or unusable,
  /// so the App chose automatically instead.
  final bool overrideUnavailable;

  /// Why the App chose the CPU, which is much slower; null when it chose a
  /// GPU, or when the user chose the CPU.
  final CpuFallback? cpuFallback;

  /// The driver version found and the one required, for
  /// [CpuFallback.driverTooOld].
  final String? driverFound;
  final String? driverRequired;

  /// Whether the GPU is off for the rest of the session after repeated GPU
  /// crashes, so that [device] is the CPU, or null when the CPU can't be
  /// used either.
  final bool gpuOffForSession;

  /// Whether the user chose a usable GPU in Settings that is set aside for
  /// the rest of the session, under [gpuOffForSession].
  final bool settingsChoiceSetAside;
}

/// Chooses the Device Jobs run on: the one with id [chosen] when it is set
/// and usable, otherwise the first usable GPU, otherwise the first usable
/// Device (the CPU).
///
/// With [cpuOnly], after repeated GPU crashes in the session, it is the CPU
/// whatever was [chosen].
DeviceChoice chooseDevice(
  List<Device> devices,
  String? chosen, {
  bool cpuOnly = false,
}) {
  if (cpuOnly) {
    final cpu = devices
        .where((d) => d.usable && d.kind == DeviceKind.cpu)
        .firstOrNull;
    final chosenInSettings = cpu != null && cpu.id == chosen;
    final setAside =
        !chosenInSettings && devices.any((d) => d.id == chosen && d.usable);
    return DeviceChoice(
      device: cpu,
      chosenInSettings: chosenInSettings,
      overrideUnavailable: chosen != null && !chosenInSettings && !setAside,
      gpuOffForSession: true,
      settingsChoiceSetAside: setAside,
    );
  }
  if (chosen != null) {
    final device = devices.where((d) => d.id == chosen && d.usable).firstOrNull;
    if (device != null) {
      return DeviceChoice(device: device, chosenInSettings: true);
    }
  }
  final overrideUnavailable = chosen != null;
  final gpu = devices
      .where((d) => d.usable && d.kind == DeviceKind.gpu)
      .firstOrNull;
  if (gpu != null) {
    return DeviceChoice(device: gpu, overrideUnavailable: overrideUnavailable);
  }
  final device = devices.where((d) => d.usable).firstOrNull;
  final reason = devices
      .where((d) => d.kind != DeviceKind.cpu)
      .map((d) => d.reason)
      .nonNulls
      .firstOrNull;
  final found = reason?.params['found'];
  final required = reason?.params['required'];
  final fallback = switch (reason?.code) {
    'no_gpu' => CpuFallback.noGpu,
    'driver_too_old' when found != null && required != null =>
      CpuFallback.driverTooOld,
    'detection_failed' => CpuFallback.detectionFailed,
    _ => CpuFallback.unknown,
  };
  return DeviceChoice(
    device: device,
    overrideUnavailable: overrideUnavailable,
    cpuFallback: device?.kind == DeviceKind.cpu ? fallback : null,
    driverFound: fallback == CpuFallback.driverTooOld ? found : null,
    driverRequired: fallback == CpuFallback.driverTooOld ? required : null,
  );
}
