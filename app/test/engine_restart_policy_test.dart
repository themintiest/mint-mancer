import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/engine_restart_policy.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

const quickStop = Duration(seconds: 30);

/// One event fed to the policy, or time passing on its clock.
class Step {
  const Step(this.name, this.apply);

  final String name;

  /// Feeds the event; returns the decision when the event is an end.
  final RestartDecision? Function(EngineRestartPolicy policy, FakeTime time)
  apply;

  @override
  String toString() => name;
}

class FakeTime {
  var now = DateTime(2026, 12, 14);
}

/// An Engine starts and completes its handshake.
final boot = Step('boot', (policy, _) {
  policy
    ..started()
    ..ready();
  return null;
});

/// An Engine starts and ends before its handshake has been seen.
final startOnly = Step('start', (policy, _) {
  policy.started();
  return null;
});

Step jobStarted(DeviceKind device) => Step('$device Job starts', (policy, _) {
  policy.jobStarted(device);
  return null;
});

Step jobFinished(DeviceKind device, {required bool progressed}) => Step(
  '$device Job finishes${progressed ? '' : ' with no progress'}',
  (policy, _) {
    policy.jobFinished(device, progressed: progressed);
    return null;
  },
);

/// A Job on [device] that the Engine answered, after it made progress.
Step jobRan(DeviceKind device) => Step('$device Job runs', (policy, _) {
  policy
    ..jobStarted(device)
    ..jobFinished(device, progressed: true);
  return null;
});

Step ended(EngineEndCause cause) => Step('ends: ${cause.name}', (policy, _) {
  return policy.ended(cause);
});

final crash = ended(EngineEndCause.crash);

Step wait(Duration duration) => Step('wait $duration', (_, time) {
  time.now = time.now.add(duration);
  return null;
});

final plannedRestartFailed = Step('planned restart fails', (policy, _) {
  policy.plannedRestartFailed();
  return null;
});

/// Starts an Engine, runs a Job on [device] and crashes during it.
List<Step> crashDuring(DeviceKind device) => [boot, jobStarted(device), crash];

const gpu = DeviceKind.gpu;
const cpu = DeviceKind.cpu;
const none = RestartDecision.none;
const restart = RestartDecision.restart;
const restartCpuOnly = RestartDecision.restartCpuOnly;
const giveUp = RestartDecision.giveUp;

void main() {
  /// Each row: the steps, then the decision for each end in order, and
  /// whether the session runs Jobs on the CPU only afterwards.
  final rows = <(String, List<Step>, List<RestartDecision>, bool)>[
    // A deliberate end.
    ('a planned stop or dispose', [boot, ended(.deliberate)], [none], false),
    (
      'a deliberate end during a GPU Job',
      [boot, jobStarted(gpu), ended(.deliberate)],
      [none],
      false,
    ),

    // A start that fails.
    ('a start failure', [startOnly, ended(.startFailure)], [giveUp], false),
    (
      'a start failure after a restart',
      [boot, crash, startOnly, ended(.startFailure)],
      [restart, giveUp],
      false,
    ),

    // quickStop.
    ('the first Engine stops idle', [boot, crash], [restart], false),
    (
      'the first Engine stops before its handshake is seen',
      [startOnly, crash],
      [restart],
      false,
    ),
    (
      'a restarted Engine stops idle at once',
      [boot, crash, boot, crash],
      [restart, giveUp],
      false,
    ),
    (
      'a restarted Engine stops before its handshake is seen',
      [boot, crash, startOnly, crash],
      [restart, giveUp],
      false,
    ),
    (
      'a restarted Engine stops idle within quickStop',
      [boot, crash, boot, wait(const Duration(seconds: 29)), crash],
      [restart, giveUp],
      false,
    ),
    (
      'a restarted Engine stops idle at quickStop',
      [boot, crash, boot, wait(quickStop), crash],
      [restart, restart],
      false,
    ),
    (
      'a restarted Engine stops idle after quickStop',
      [boot, crash, boot, wait(const Duration(minutes: 10)), crash],
      [restart, restart],
      false,
    ),
    (
      'a restarted Engine stops idle soon after a Job ran on it',
      [boot, crash, boot, jobRan(cpu), crash],
      [restart, restart],
      false,
    ),
    (
      'a restarted Engine stops during a CPU Job',
      [boot, crash, ...crashDuring(cpu)],
      [restart, restart],
      false,
    ),
    (
      'quickStop is timed from the handshake, not the start',
      [
        boot,
        crash,
        startOnly,
        wait(const Duration(minutes: 10)),
        Step('handshake', (policy, _) {
          policy.ready();
          return null;
        }),
        crash,
      ],
      [restart, giveUp],
      false,
    ),

    // The GPU crash count.
    ('a crash during a GPU Job', crashDuring(gpu), [restart], false),
    (
      'the second crash in a row during a GPU Job',
      [...crashDuring(gpu), ...crashDuring(gpu)],
      [restart, restartCpuOnly],
      true,
    ),
    (
      'the second GPU crash, a day later',
      [...crashDuring(gpu), wait(const Duration(days: 1)), ...crashDuring(gpu)],
      [restart, restartCpuOnly],
      true,
    ),
    (
      'GPU crashes with a GPU Job that made progress in between',
      [...crashDuring(gpu), boot, jobRan(gpu), ...crashDuring(gpu)],
      [restart, restart],
      false,
    ),
    (
      'GPU crashes with a GPU Job that finished with no progress in between',
      [
        ...crashDuring(gpu),
        boot,
        jobStarted(gpu),
        jobFinished(gpu, progressed: false),
        ...crashDuring(gpu),
      ],
      [restart, restartCpuOnly],
      true,
    ),
    (
      'GPU crashes with a CPU Job in between',
      [...crashDuring(gpu), boot, jobRan(cpu), ...crashDuring(gpu)],
      [restart, restartCpuOnly],
      true,
    ),
    (
      'GPU crashes with a crash during a CPU Job in between',
      [...crashDuring(gpu), ...crashDuring(cpu), ...crashDuring(gpu)],
      [restart, restart, restartCpuOnly],
      true,
    ),
    (
      'GPU crashes with an idle crash in between',
      [
        ...crashDuring(gpu),
        boot,
        wait(const Duration(minutes: 1)),
        crash,
        ...crashDuring(gpu),
      ],
      [restart, restart, restartCpuOnly],
      true,
    ),
    (
      'a GPU crash after a GPU Job finished on the same Engine',
      [...crashDuring(gpu), boot, jobRan(gpu), jobStarted(gpu), crash],
      [restart, restart],
      false,
    ),

    // A cancel that timed out.
    (
      'a cancel that timed out on a GPU Job',
      [boot, jobStarted(gpu), ended(.cancelTimedOut)],
      [restart],
      false,
    ),
    (
      'cancels that timed out on GPU Jobs never count',
      [
        for (var i = 0; i < 3; i++) ...[
          boot,
          jobStarted(gpu),
          ended(.cancelTimedOut),
        ],
      ],
      [restart, restart, restart],
      false,
    ),
    (
      'a cancel that timed out between GPU crashes neither counts nor resets',
      [
        ...crashDuring(gpu),
        boot,
        jobStarted(gpu),
        ended(.cancelTimedOut),
        ...crashDuring(gpu),
      ],
      [restart, restart, restartCpuOnly],
      true,
    ),
    (
      'the Engine after a cancel that timed out counts as restarted',
      [boot, jobStarted(cpu), ended(.cancelTimedOut), boot, crash],
      [restart, giveUp],
      false,
    ),

    // CPU only, for the session.
    (
      'CPU only stays after further restarts and a GPU Job that made '
          'progress',
      [
        ...crashDuring(gpu),
        ...crashDuring(gpu),
        boot,
        jobRan(gpu),
        jobRan(cpu),
        wait(const Duration(days: 1)),
        crash,
      ],
      [restart, restartCpuOnly, restart],
      true,
    ),
    (
      'a crash while CPU only goes through quickStop: idle, at once',
      [...crashDuring(gpu), ...crashDuring(gpu), boot, crash],
      [restart, restartCpuOnly, giveUp],
      true,
    ),
    (
      'a crash while CPU only goes through quickStop: during a Job',
      [...crashDuring(gpu), ...crashDuring(gpu), ...crashDuring(cpu)],
      [restart, restartCpuOnly, restart],
      true,
    ),
    (
      'a crash during a GPU Job while CPU only is not counted again',
      [
        ...crashDuring(gpu),
        ...crashDuring(gpu),
        ...crashDuring(gpu),
        ...crashDuring(gpu),
      ],
      [restart, restartCpuOnly, restart, restart],
      true,
    ),
    (
      'CPU only stays after a deliberate end',
      [...crashDuring(gpu), ...crashDuring(gpu), boot, ended(.deliberate)],
      [restart, restartCpuOnly, none],
      true,
    ),

    // A planned restart whose Engine didn't come back.
    (
      'a failed planned restart counts toward neither rule',
      [
        ...crashDuring(gpu),
        boot,
        ended(.deliberate),
        startOnly,
        plannedRestartFailed,
        boot,
        crash,
        ...crashDuring(gpu),
      ],
      [restart, none, restart, restartCpuOnly],
      true,
    ),
    (
      'an Engine started after a planned stop is not a restart, even when '
          'the Engine crashed while the stop waited for its Job',
      [boot, jobStarted(gpu), crash, ended(.deliberate), boot, crash],
      [restart, none, restart],
      false,
    ),
    (
      'an Engine started after a planned stop is not a restart',
      [boot, crash, boot, jobRan(gpu), ended(.deliberate), boot, crash],
      [restart, none, restart],
      false,
    ),
  ];

  for (final (name, steps, decisions, cpuOnly) in rows) {
    test('$name: $decisions${cpuOnly ? ', then CPU only' : ''}', () {
      final time = FakeTime();
      final policy = EngineRestartPolicy(
        quickStop: quickStop,
        stopwatch: Clock(() => time.now).stopwatch,
      );
      final made = <RestartDecision>[];
      for (final step in steps) {
        final decision = step.apply(policy, time);
        if (decision != null) made.add(decision);
      }
      expect(made, decisions, reason: steps.join(', '));
      expect(policy.cpuOnly, cpuOnly);
    });
  }

  test('a new session starts with the GPU and no crashes', () {
    final policy = EngineRestartPolicy(quickStop: quickStop);
    expect(policy.cpuOnly, isFalse);
    for (final step in [...crashDuring(gpu), ...crashDuring(gpu)]) {
      step.apply(policy, FakeTime());
    }
    expect(policy.cpuOnly, isTrue);

    final next = EngineRestartPolicy(quickStop: quickStop);
    expect(next.cpuOnly, isFalse);
    for (final step in crashDuring(gpu)) {
      expect(step.apply(next, FakeTime()), anyOf(isNull, restart));
    }
  });
}
