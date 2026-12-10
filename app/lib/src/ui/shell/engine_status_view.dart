import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';
import 'package:mintmancer/src/ui/shell/copy_diagnostics_button.dart';

/// The Engine's handshake outcome and the detected Devices, at the top of a
/// Workspace's side panel.
class EngineStatusView extends StatelessWidget {
  const EngineStatusView({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<EngineCubit>().state;
    final l10n = AppLocalizations.of(context);
    return switch (state) {
      EngineStarting() => Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          spacing: 12,
          children: [
            const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            Expanded(child: Text(l10n.engineStarting)),
          ],
        ),
      ),
      EngineReady(:final devices) => _DeviceList(devices),
      // The App shows the reinstall screen instead of any Workspace.
      EngineIncompatible() => _Message(l10n.reinstallTitle),
      EngineFailed() => _Message(
        l10n.engineFailed,
        action: const CopyDiagnosticsButton(),
      ),
    };
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [Text(text), ?action],
    ),
  );
}

class _DeviceList extends StatelessWidget {
  const _DeviceList(this.devices);

  final List<Device> devices;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              l10n.devicesHeading,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 4),
          for (final device in devices)
            ListTile(
              leading: Icon(
                device.kind == DeviceKind.cpu
                    ? Icons.memory
                    : Icons.developer_board,
              ),
              title: Text(_title(l10n, device)),
              subtitle: Text(_subtitle(l10n, device)),
            ),
        ],
      ),
    );
  }

  static String _title(AppLocalizations l10n, Device device) =>
      switch (device.kind) {
        DeviceKind.cpu => l10n.deviceCpu(device.name ?? l10n.deviceCpuUnnamed),
        DeviceKind.cuda => device.name ?? l10n.deviceGpuUnnamed,
        DeviceKind.other => device.name ?? l10n.deviceUnnamed,
      };

  static String _subtitle(AppLocalizations l10n, Device device) {
    final reason = device.reason;
    if (reason != null) return _reasonText(l10n, reason);
    final memory = device.memoryBytes;
    return [
      l10n.deviceReady,
      if (memory != null) l10n.deviceMemory(memory / (1024 * 1024 * 1024)),
      if (device.kind == DeviceKind.cpu) l10n.deviceSlow,
    ].join(' · ');
  }

  static String _reasonText(AppLocalizations l10n, DeviceReason reason) =>
      switch (reason.code) {
        'no_nvidia_gpu' => l10n.deviceNoNvidiaGpu,
        'driver_too_old' => l10n.deviceDriverTooOld(
          reason.params['found'] ?? '?',
          reason.params['required'] ?? '?',
        ),
        'detection_failed' => l10n.deviceDetectionFailed,
        _ => l10n.deviceUnusable,
      };
}
