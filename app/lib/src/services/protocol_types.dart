/// The kind of a [Device]: a GPU, the CPU, or a kind this App doesn't know.
enum DeviceKind { gpu, cpu, other }

/// Why a [Device] can't be used: a code from the protocol schema, and its
/// parameters. Codes this App doesn't know are kept as they are.
class DeviceReason {
  const DeviceReason(this.code, [this.params = const {}]);

  final String code;
  final Map<String, String> params;
}

/// A GPU's Vulkan device type. [other] is also any type this App doesn't
/// know.
enum GpuType { discrete, integrated, virtual, other }

/// A Device the Engine detected: one GPU, or the CPU.
///
/// [id] is opaque: pass it back to the Engine unchanged. A GPU with no [name]
/// stands for the absence of GPUs, and [reason] says why there is none.
class Device {
  const Device({
    required this.id,
    required this.kind,
    this.name,
    this.memoryBytes,
    this.vendorId,
    this.deviceId,
    this.gpuType,
    this.driverVersion,
    this.reason,
  });

  final String id;
  final DeviceKind kind;
  final String? name;
  final int? memoryBytes;

  /// A GPU's PCI vendor and device ids, as Vulkan reports them.
  final int? vendorId;
  final int? deviceId;

  /// A GPU's device type, as Vulkan reports it; null when the Engine didn't
  /// report one, or for the CPU.
  final GpuType? gpuType;

  /// An NVIDIA GPU's driver version.
  final String? driverVersion;

  /// Why the Device can't be used, or null when it can.
  final DeviceReason? reason;

  bool get usable => reason == null;
}

/// Why a Package, Runtime or Model can't be used: a code from the protocol
/// schema, and its parameters. Codes this App doesn't know are kept as they
/// are.
class Unavailability {
  const Unavailability(this.code, [this.params = const {}]);

  final String code;
  final Map<String, String> params;
}

/// A Model from an installed Model package, as the Engine reports it.
class Model {
  const Model({
    required this.id,
    required this.architecture,
    required this.runtimes,
    this.devices,
    this.package = '',
    this.license,
    this.reason,
  });

  final String id;
  final String architecture;

  /// The Runtimes it has weights for, in its Model package's order of
  /// preference.
  final List<String> runtimes;

  /// The ids of the usable Devices it can run on; null when the Engine
  /// didn't say.
  final List<String>? devices;

  /// The id of its Model package.
  final String package;

  /// Its own license, which may differ from its Model package's.
  final PackageLicense? license;

  /// Why the Model can't run a Job, or null when it can.
  final Unavailability? reason;

  bool get usable => reason == null;

  /// Whether it can run a Job on [device]; with none, whether it is usable at
  /// all.
  bool runsOn(Device? device) =>
      usable && (device == null || (devices?.contains(device.id) ?? true));
}

/// A Runtime the Engine supports, and whether it works on this machine.
class Runtime {
  const Runtime({required this.id, this.reason});

  final String id;

  /// Why the Runtime is unavailable, or null when it is available.
  final Unavailability? reason;

  bool get available => reason == null;
}

/// A Package's or a Model's license: its identifier (SPDX where one exists)
/// and the absolute paths of its text files.
class PackageLicense {
  const PackageLicense({required this.id, required this.files});

  final String id;
  final List<String> files;
}

/// An installed Package, sound or broken.
class InstalledPackage {
  const InstalledPackage({
    required this.id,
    required this.version,
    this.kind,
    this.license,
    this.reason,
  });

  final String id;
  final String version;

  /// `runtime` or `model`; null when its manifest can't be read.
  final String? kind;

  /// Its license; null when its manifest can't be read.
  final PackageLicense? license;

  /// Why the Package is broken, or null when it is sound.
  final Unavailability? reason;
}

/// What the Engine reported in its handshake.
class EngineInfo {
  const EngineInfo({
    required this.engineVersion,
    required this.devices,
    this.models = const [],
    this.runtimes = const [],
    this.packages = const [],
  });

  final String engineVersion;
  final List<Device> devices;

  /// Every Model of the installed Model packages, usable or not.
  final List<Model> models;
  final List<Runtime> runtimes;
  final List<InstalledPackage> packages;
}

/// What one Job asks of the Engine, in the shape of `job.run`.
class JobRequest {
  const JobRequest({
    required this.jobId,
    required this.task,
    required this.inputPath,
    required this.outputPath,
    required this.model,
    required this.device,
    required this.params,
  });

  final String jobId;

  /// The Task id, such as `image_upscaling`.
  final String task;
  final String inputPath;
  final String outputPath;

  /// A Model id from the handshake.
  final String model;

  /// A usable Device id from the handshake, passed back unchanged.
  final String device;

  /// The Task's own parameters.
  final Map<String, Object?> params;
}

/// The files a finished Job left.
class JobOutput {
  const JobOutput({required this.outputPath, required this.previewPath});

  final String outputPath;

  /// An image of the output for display; it may be the output itself.
  final String previewPath;
}
