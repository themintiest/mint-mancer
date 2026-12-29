import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/settings_service.dart';

/// Why no GPU can run Jobs, so that they run on the processor (CPU), or on
/// no Device at all, when the App chose the Device itself.
enum CpuFallback {
  /// No GPU was found (`no_gpu`).
  noGpu,

  /// No Vulkan driver is installed, or none that supports the GPU
  /// (`no_vulkan_driver`).
  noVulkanDriver,

  /// Detecting the GPUs failed (`detection_failed`).
  detectionFailed,

  /// No Runtime is available, so no Device can be used
  /// (`runtime_unavailable`).
  runtimeUnavailable,

  /// The GPU lacks the FP16 support ncnn needs (`no_fp16`).
  noFp16,

  /// PyTorch can't use the GPU (`no_cuda`).
  noCuda,

  /// The NVIDIA driver is too old for PyTorch (`driver_too_old`); see
  /// [DeviceChoice.driverFound] and [DeviceChoice.driverRequired].
  driverTooOld,

  /// A discrete GPU can be used, but no installed Model runs on it.
  noModel,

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
    this.integratedGpuPassedOver = false,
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

  /// Why the App chose the CPU, which is much slower than a discrete GPU, or
  /// why no Device can be used. Null when it chose a GPU, when the user chose
  /// the CPU, or when a GPU is usable but the CPU goes before it and no
  /// discrete GPU was refused.
  final CpuFallback? cpuFallback;

  /// Whether the App chose the CPU although an integrated GPU is usable, since
  /// that can be much slower.
  final bool integratedGpuPassedOver;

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

/// The Device the user [chosen] in Settings: the one with its id, or else,
/// since a GPU's id can change, the only GPU with its PCI vendor id, device
/// id and name. Null for Automatic, or when no Device matches, or when
/// several identical GPUs do and none can be told apart.
Device? savedDevice(List<Device> devices, SavedDevice? chosen) {
  if (chosen == null) return null;
  final byId = devices.where((d) => d.id == chosen.id).firstOrNull;
  if (byId != null) return byId;
  if (chosen case SavedDevice(
    vendorId: final int vendorId,
    deviceId: final int deviceId,
    name: final String name,
  )) {
    final matches = devices.where(
      (d) =>
          d.kind == DeviceKind.gpu &&
          d.vendorId == vendorId &&
          d.deviceId == deviceId &&
          d.name == name,
    );
    if (matches.length == 1) return matches.single;
  }
  return null;
}

/// Chooses the Device Jobs run on: the one the user [chosen] in Settings
/// (see [savedDevice]) when it is set and usable, otherwise the first usable
/// discrete GPU, otherwise the CPU, otherwise the first usable GPU of another
/// type: an integrated GPU can be many times slower than the CPU. The App
/// passes over a Device that none of [models] can run on, unless they can run
/// on none at all.
///
/// With [cpuOnly], after repeated GPU crashes in the session, it is the CPU
/// whatever was [chosen].
DeviceChoice chooseDevice(
  List<Device> devices,
  SavedDevice? saved, {
  List<Model> models = const [],
  bool cpuOnly = false,
}) {
  final chosen = saved == null
      ? null
      : savedDevice(devices, saved)?.id ?? saved.id;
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
  final usable = devices.where((d) => d.usable);
  final withModel = usable.where((d) => models.any((m) => m.runsOn(d)));
  final candidates = withModel.isEmpty ? usable : withModel;
  final device =
      candidates.where((d) => d.gpuType == GpuType.discrete).firstOrNull ??
      candidates.where((d) => d.kind == DeviceKind.cpu).firstOrNull ??
      candidates.firstOrNull;
  if (device != null && device.kind != DeviceKind.cpu) {
    return DeviceChoice(
      device: device,
      overrideUnavailable: overrideUnavailable,
    );
  }
  final usableGpus = usable.where((d) => d.kind == DeviceKind.gpu);
  final integratedGpuPassedOver = candidates.any(
    (d) => d.gpuType == GpuType.integrated,
  );
  if (usableGpus.any((d) => d.gpuType == GpuType.discrete)) {
    return DeviceChoice(
      device: device,
      overrideUnavailable: overrideUnavailable,
      cpuFallback: CpuFallback.noModel,
      integratedGpuPassedOver: integratedGpuPassedOver,
    );
  }
  // With a usable GPU, only a refused discrete one would have been chosen.
  if (usableGpus.isNotEmpty &&
      !devices.any((d) => !d.usable && d.gpuType == GpuType.discrete)) {
    return DeviceChoice(
      device: device,
      overrideUnavailable: overrideUnavailable,
      integratedGpuPassedOver: integratedGpuPassedOver,
    );
  }
  // With no Runtime available, nothing can use any Device, the CPU included.
  final reason =
      devices
          .map((d) => d.reason)
          .nonNulls
          .where((r) => r.code == 'runtime_unavailable')
          .firstOrNull ??
      devices
          .where(
            (d) =>
                d.kind != DeviceKind.cpu &&
                (usableGpus.isEmpty || d.gpuType == GpuType.discrete),
          )
          .map((d) => d.reason)
          .nonNulls
          .firstOrNull;
  final found = reason?.params['found'];
  final required = reason?.params['required'];
  final fallback = switch (reason?.code) {
    'no_gpu' => CpuFallback.noGpu,
    'no_vulkan_driver' => CpuFallback.noVulkanDriver,
    'detection_failed' => CpuFallback.detectionFailed,
    'runtime_unavailable' => CpuFallback.runtimeUnavailable,
    'no_fp16' => CpuFallback.noFp16,
    'no_cuda' => CpuFallback.noCuda,
    'driver_too_old' when found != null && required != null =>
      CpuFallback.driverTooOld,
    _ => CpuFallback.unknown,
  };
  return DeviceChoice(
    device: device,
    overrideUnavailable: overrideUnavailable,
    cpuFallback: fallback,
    integratedGpuPassedOver: integratedGpuPassedOver,
    driverFound: fallback == CpuFallback.driverTooOld ? found : null,
    driverRequired: fallback == CpuFallback.driverTooOld ? required : null,
  );
}
