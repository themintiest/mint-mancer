import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/device_choice.dart';
import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/settings_service.dart';

const noFp16 = DeviceReason('no_fp16');

Device gpu(GpuType? type, {DeviceReason? reason}) => Device(
  id: type?.name ?? 'untyped',
  kind: DeviceKind.gpu,
  name: 'GPU',
  gpuType: type,
  reason: reason,
);

const cpu = Device(id: 'cpu', kind: DeviceKind.cpu);
const unusableCpu = Device(
  id: 'cpu',
  kind: DeviceKind.cpu,
  reason: DeviceReason('runtime_unavailable'),
);
const noGpu = Device(
  id: 'gpu',
  kind: DeviceKind.gpu,
  reason: DeviceReason('no_gpu'),
);

final discrete = gpu(GpuType.discrete);
final integrated = gpu(GpuType.integrated);
final refusedDiscrete = gpu(GpuType.discrete, reason: noFp16);

void main() {
  group('Automatic', () {
    for (final (situation, devices, chosen, fallback, passedOver)
        in <(String, List<Device>, String?, CpuFallback?, bool)>[
          ('discrete', [discrete, cpu], 'discrete', null, false),
          (
            'integrated listed before discrete',
            [integrated, discrete, cpu],
            'discrete',
            null,
            false,
          ),
          ('integrated only', [integrated, cpu], 'cpu', null, true),
          ('no GPU', [noGpu, cpu], 'cpu', CpuFallback.noGpu, false),
          (
            'unusable discrete, integrated',
            [refusedDiscrete, integrated, cpu],
            'cpu',
            CpuFallback.noFp16,
            true,
          ),
          (
            'unusable integrated',
            [gpu(GpuType.integrated, reason: noFp16), cpu],
            'cpu',
            CpuFallback.noFp16,
            false,
          ),
          (
            'integrated, unusable CPU',
            [integrated, unusableCpu],
            'integrated',
            null,
            false,
          ),
          ('virtual', [gpu(GpuType.virtual), cpu], 'cpu', null, false),
          ('other', [gpu(GpuType.other), cpu], 'cpu', null, false),
          ('no type reported', [gpu(null), cpu], 'cpu', null, false),
          (
            'nothing usable',
            [refusedDiscrete, unusableCpu],
            null,
            CpuFallback.runtimeUnavailable,
            false,
          ),
        ]) {
      test('$situation: ${chosen ?? 'no Device'}', () {
        final choice = chooseDevice(devices, null);

        expect(choice.device?.id, chosen);
        expect(choice.cpuFallback, fallback);
        expect(choice.integratedGpuPassedOver, passedOver);
        expect(choice.chosenInSettings, isFalse);
      });
    }
  });

  for (final device in [discrete, integrated, cpu]) {
    test('the ${device.id} Device chosen in Settings is used', () {
      final choice = chooseDevice([
        discrete,
        integrated,
        cpu,
      ], SavedDevice(device.id));

      expect(choice.device, device);
      expect(choice.chosenInSettings, isTrue);
      expect(choice.cpuFallback, isNull);
      expect(choice.integratedGpuPassedOver, isFalse);
    });
  }

  for (final (situation, devices, runsOn, chosen, fallback)
      in <(String, List<Device>, List<String>, String, CpuFallback?)>[
        ('the CPU', [discrete, cpu], ['cpu'], 'cpu', CpuFallback.noModel),
        (
          'a second discrete GPU',
          [
            discrete,
            const Device(
              id: 'second',
              kind: DeviceKind.gpu,
              gpuType: GpuType.discrete,
            ),
            cpu,
          ],
          ['second', 'cpu'],
          'second',
          null,
        ),
        ('integrated', [integrated, cpu], ['integrated'], 'integrated', null),
        ('nothing', [discrete, cpu], [], 'discrete', null),
      ]) {
    test('Automatic with a Model that runs only on $situation: $chosen', () {
      final model = Model(
        id: 'model',
        architecture: 'rrdbnet',
        runtimes: const ['ncnn'],
        devices: runsOn,
      );

      final choice = chooseDevice(devices, null, models: [model]);

      expect(choice.device?.id, chosen);
      expect(choice.cpuFallback, fallback);
    });
  }

  test('a missing choice in Settings doesn’t fall back to integrated', () {
    final choice = chooseDevice([
      integrated,
      cpu,
    ], const SavedDevice('missing'));

    expect(choice.device, cpu);
    expect(choice.overrideUnavailable, isTrue);
  });

  test('after repeated GPU crashes it is the CPU, not integrated', () {
    final choice = chooseDevice(
      [discrete, integrated, cpu],
      SavedDevice(integrated.id),
      cpuOnly: true,
    );

    expect(choice.device, cpu);
    expect(choice.settingsChoiceSetAside, isTrue);
  });
}
