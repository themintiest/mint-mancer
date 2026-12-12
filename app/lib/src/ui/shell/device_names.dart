import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';

/// How [device] is named to the user: "Processor (CPU)" for the CPU, and a
/// graphics card by its name and memory in whole gigabytes.
String deviceName(AppLocalizations l10n, Device device) {
  if (device.kind == DeviceKind.cpu) return l10n.deviceCpuName;
  final name =
      device.name ??
      switch (device.kind) {
        DeviceKind.cuda => l10n.deviceGpuUnnamed,
        _ => l10n.deviceUnnamed,
      };
  final memory = device.memoryBytes;
  return memory == null
      ? name
      : l10n.deviceNameWithMemory(name, (memory / (1 << 30)).round());
}
