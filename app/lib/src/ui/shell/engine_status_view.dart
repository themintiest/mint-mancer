import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/state/engine_cubit.dart';

/// The Engine's handshake outcome and the detected Devices.
///
/// The English text here is temporary until localization arrives, and the
/// widgets use the default theme only.
class EngineStatusView extends StatelessWidget {
  const EngineStatusView({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<EngineCubit>().state;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: switch (state) {
          EngineStarting() => const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Starting MintMancer…'),
            ],
          ),
          EngineReady(:final devices) => _DeviceList(devices),
          EngineIncompatible() => const _Message(
            'MintMancer is not installed correctly. '
            'Please reinstall MintMancer.',
          ),
          EngineFailed() => const _Message(
            'MintMancer could not start its processing engine. '
            'Please reinstall MintMancer.',
          ),
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(text, textAlign: TextAlign.center),
  );
}

class _DeviceList extends StatelessWidget {
  const _DeviceList(this.devices);

  final List<Device> devices;

  @override
  Widget build(BuildContext context) {
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.all(24),
      children: [
        Text('Devices', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        for (final device in devices)
          ListTile(
            leading: Icon(
              device.kind == DeviceKind.cpu
                  ? Icons.memory
                  : Icons.developer_board,
            ),
            title: Text(_title(device)),
            subtitle: Text(_subtitle(device)),
          ),
      ],
    );
  }

  static String _title(Device device) => switch (device.kind) {
    DeviceKind.cpu => 'CPU: ${device.name ?? 'Processor'}',
    DeviceKind.cuda => device.name ?? 'NVIDIA GPU',
    DeviceKind.other => device.name ?? 'Device',
  };

  static String _subtitle(Device device) {
    final reason = device.reason;
    if (reason != null) return _reasonText(reason);
    final memory = device.memoryBytes;
    return [
      'Ready',
      if (memory != null) _gigabytes(memory),
      if (device.kind == DeviceKind.cpu) 'slow',
    ].join(' · ');
  }

  static String _reasonText(DeviceReason reason) => switch (reason.code) {
    'no_nvidia_gpu' => 'No NVIDIA graphics card found',
    'driver_too_old' =>
      'NVIDIA driver ${reason.params['found'] ?? '?'} is too old; '
          'version ${reason.params['required'] ?? '?'} or newer is needed',
    'detection_failed' => 'The NVIDIA graphics card could not be checked',
    _ => 'This Device can’t be used',
  };

  static String _gigabytes(int bytes) =>
      '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}
