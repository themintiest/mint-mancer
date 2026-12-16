import 'package:mintmancer/src/services/protocol_types.dart';

/// Why an Engine ended.
enum EngineEndCause {
  /// The App stopped it on purpose, to change something or because it is
  /// closing.
  deliberate,

  /// The App ended it because a cancelled Job didn't stop in time.
  cancelTimedOut,

  /// It stopped on its own, or broke the protocol, after its handshake.
  crash,

  /// It couldn't be started, or stopped before it answered its handshake.
  startFailure,
}

/// What to do after an Engine ended.
enum RestartDecision {
  /// Nothing: whoever ended it on purpose carries on.
  none,

  /// Start a new Engine.
  restart,

  /// Start a new Engine, and run Jobs on the CPU for the rest of the session.
  restartCpuOnly,

  /// Start no new Engine: it has failed.
  giveUp,
}

/// Decides what happens when the Engine ends, from what happened to it so
/// far in the session. It does no IO: it is fed events and answers each end
/// with a [RestartDecision].
///
/// - A restarted Engine that ends within [quickStop] of its handshake,
///   before a Job started on it, has failed: [RestartDecision.giveUp].
/// - When the Engine crashes during a Job on a GPU for the second time in a
///   row, with no GPU Job making progress and finishing in between, however
///   long apart, the session runs Jobs on the CPU from then on: [cpuOnly].
///   Crashes during other Jobs or between Jobs neither count nor reset the
///   count, nor do ends the App caused.
class EngineRestartPolicy {
  /// [stopwatch] times how long each Engine has run since its handshake.
  EngineRestartPolicy({
    required this.quickStop,
    Stopwatch Function() stopwatch = Stopwatch.new,
  }) : _newStopwatch = stopwatch;

  /// How soon after its handshake a restarted Engine that ends before any
  /// Job counts as failing to start, rather than as ending after it ran
  /// fine.
  final Duration quickStop;

  final Stopwatch Function() _newStopwatch;

  /// Whether the session runs Jobs on the CPU only, after repeated GPU
  /// crashes. Once set, it holds for the rest of the session.
  bool get cpuOnly => _cpuOnly;
  var _cpuOnly = false;

  /// Crashes in a row during a GPU Job.
  var _gpuCrashes = 0;

  /// Whether the next [started] starts an Engine after a restart decision.
  var _restartNext = false;

  /// Whether the current Engine was started after a restart decision.
  var _restarted = false;

  /// Since the current Engine's handshake; null before it.
  Stopwatch? _sinceReady;

  /// Whether a Job started on the current Engine.
  var _ranJob = false;

  /// The kind of Device of the Job running now, or null.
  DeviceKind? _runningJob;

  /// An Engine is starting.
  void started() {
    _restarted = _restartNext;
    _restartNext = false;
    _sinceReady = null;
    _ranJob = false;
    _runningJob = null;
  }

  /// The Engine's handshake succeeded.
  void ready() => _sinceReady = _newStopwatch()..start();

  /// A Job was sent to the Engine, to run on a Device of kind [device].
  void jobStarted(DeviceKind device) {
    _ranJob = true;
    _runningJob = device;
  }

  /// The Engine answered a Job on a Device of kind [device], whatever the
  /// answer. [progressed] says whether it reported any progress during it:
  /// only then does the Job show that the Device works.
  void jobFinished(DeviceKind device, {required bool progressed}) {
    _runningJob = null;
    if (device == DeviceKind.gpu && progressed) _gpuCrashes = 0;
  }

  /// The Engine ended, for [cause]; returns what to do next.
  RestartDecision ended(EngineEndCause cause) {
    final runningJob = _runningJob;
    _runningJob = null;
    switch (cause) {
      case EngineEndCause.deliberate:
        // Whoever ended it starts the next Engine afresh, even after an
        // earlier end had asked for a restart.
        _restartNext = false;
        return RestartDecision.none;
      case EngineEndCause.startFailure:
        return RestartDecision.giveUp;
      case EngineEndCause.cancelTimedOut:
        _restartNext = true;
        return RestartDecision.restart;
      case EngineEndCause.crash:
        if (!_cpuOnly && runningJob == DeviceKind.gpu && ++_gpuCrashes >= 2) {
          _cpuOnly = true;
          _restartNext = true;
          return RestartDecision.restartCpuOnly;
        }
        if (_endedQuickly) return RestartDecision.giveUp;
        _restartNext = true;
        return RestartDecision.restart;
    }
  }

  /// A planned restart's Engine didn't come back. It counts toward neither
  /// rule: the next Engine starts afresh.
  void plannedRestartFailed() {
    _restartNext = false;
    _runningJob = null;
  }

  /// Whether the current Engine, a restarted one, ended before any Job and
  /// before its handshake or within [quickStop] of it.
  bool get _endedQuickly {
    if (!_restarted || _ranJob) return false;
    final sinceReady = _sinceReady?.elapsed;
    return sinceReady == null || sinceReady < quickStop;
  }
}
