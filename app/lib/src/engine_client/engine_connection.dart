import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:mintmancer/src/engine_client/engine_process.dart';

/// The Engine answered a request with a JSON-RPC error.
class EngineRpcException implements Exception {
  EngineRpcException(this.code, this.message, [this.data]);

  final int code;

  /// Technical text for logs, never shown to the user.
  final String message;

  /// The error's `data` object, such as why a Job failed; null when absent.
  final Map<String, Object?>? data;

  @override
  String toString() => 'EngineRpcException($code, $message, $data)';
}

/// The Engine stopped, or sent something that isn't the protocol.
class EngineConnectionException implements Exception {
  EngineConnectionException(this.message);

  final String message;

  @override
  String toString() => 'EngineConnectionException($message)';
}

/// How an Engine process ended, as [EngineConnection.ended] reports it.
class EngineEnd {
  const EngineEnd({
    required this.exitCode,
    required this.killed,
    required this.drained,
    required this.stderr,
    required this.exited,
    this.fault,
  });

  /// The process's exit code; null when it still hadn't exited when the
  /// App stopped waiting for it.
  final int? exitCode;

  /// Whether the App killed the process.
  final bool killed;

  /// Whether stdout and stderr both closed before the App stopped reading
  /// them. A child process can hold them open after the Engine has exited.
  final bool drained;

  /// The start of what the process wrote to stderr, at most
  /// [stderrCaptureBytes] of it.
  final String stderr;

  /// Why the App ended an Engine that broke the protocol; null when it
  /// didn't.
  final String? fault;

  /// Completes once the process has exited: already, when [exitCode] is
  /// set. Otherwise it may never complete, as for a process stuck in a
  /// driver call, so nothing should wait for it.
  final Future<void> exited;
}

/// JSON-RPC 2.0 with one Engine process: one UTF-8 JSON message per line.
class EngineConnection {
  EngineConnection._(
    this._process, {
    required this._exitGrace,
    required this._exitWait,
    required this._stderrQuiet,
  }) {
    _subscription = _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _onLine,
          onDone: () {
            _stdoutClosed = true;
            _onStdoutDone();
          },
          onError: _onStdoutError,
        );
    // Keeps the start of stderr for [EngineEnd.stderr] and drains the rest,
    // so that the Engine never blocks on a full pipe. The Engine's log holds
    // everything it writes there.
    _stderrSubscription = _process.stderr.listen(
      _onStderr,
      onDone: _stderrDone.complete,
      onError: (Object _) {},
      cancelOnError: false,
    );
    // Writing to an Engine that has just died fails through stdin's `done`.
    // The request then fails when the connection ends, so the error itself
    // is dropped here rather than left unhandled.
    unawaited(_process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
    // A child process can hold stdout open after the Engine has exited, so
    // the exit closes the connection too. [closed] completes at once, so
    // that no more requests are sent and the Engine is shown as stopping;
    // requests already sent get [_exitGrace] for stdout to deliver their
    // answers.
    unawaited(
      _process.exitCode.then((code) {
        _exitCode = code;
        if (_stopped) return;
        _close();
        _exitGraceTimer = Timer(_exitGrace, _onStdoutDone);
      }),
    );
  }

  /// Starts an Engine with [start] and connects to it, with the deadlines
  /// it waits for the process as it ends: [_exitGrace], [_exitWait] and
  /// [_stderrQuiet].
  static Future<EngineConnection> start(
    Future<EngineProcess> Function() start, {
    required Duration exitGrace,
    required Duration exitWait,
    required Duration stderrQuiet,
  }) async => EngineConnection._(
    await start(),
    exitGrace: exitGrace,
    exitWait: exitWait,
    stderrQuiet: stderrQuiet,
  );

  final EngineProcess _process;
  late final StreamSubscription<String> _subscription;
  late final StreamSubscription<List<int>> _stderrSubscription;
  final _stderr = BytesBuilder(copy: false);
  final _stderrDone = Completer<void>();
  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _notifications = StreamController<Map<String, Object?>>.broadcast();
  var _nextId = 1;

  /// How long after the process exits stdout may still deliver its last
  /// messages before the connection stops reading it.
  final Duration _exitGrace;

  Timer? _exitGraceTimer;

  /// Whether requests can still be sent: false from the moment [closed]
  /// completes.
  var _open = true;

  final _closed = Completer<void>.sync();

  /// Completes the moment the process exits, its stdout ends or breaks, it
  /// breaks the protocol, or [close] ends it, and calls its listeners at
  /// once, before any request still waiting fails. From then on [call]
  /// fails. The process may still be running; see [ended].
  Future<void> get closed => _closed.future;

  void _close() {
    if (!_open) return;
    _open = false;
    _closed.complete();
  }

  /// Whether the connection has stopped reading stdout: the Engine has
  /// stopped, and [ended] is on its way.
  var _stopped = false;

  final _ended = Completer<EngineEnd>();

  /// Completes once the Engine has stopped and its process has exited, and
  /// stdout and stderr are no longer read. When a child process holds them
  /// open, it completes within a bounded wait after the exit all the same.
  /// A process still running [_exitWait] after it stopped is killed; [ended]
  /// then completes without an exit code when even the kill hasn't taken
  /// effect [_exitWait] later.
  Future<EngineEnd> get ended => _ended.future;

  /// The notifications the Engine sends, such as `job.progress`: each one's
  /// whole message.
  Stream<Map<String, Object?>> get notifications => _notifications.stream;

  /// What the Engine process was started with.
  EngineLaunch get launch => _process.launch;

  /// Sends a request and completes with its `result` object.
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> params = const {},
  ]) {
    if (!_open) {
      return Future.error(EngineConnectionException('the Engine has stopped'));
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    final message = {
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      if (params.isNotEmpty) 'params': params,
    };
    _process.stdin.add(utf8.encode('${jsonEncode(message)}\n'));
    return completer.future;
  }

  /// How long [ended] waits for a stopping Engine to exit, and then, when
  /// the App had to kill it, for the kill to take effect.
  final Duration _exitWait;

  /// The process's exit code, once it has exited.
  int? _exitCode;

  /// Whether the App killed the process.
  var _killed = false;

  void _kill() {
    _killed = true;
    _process.kill();
  }

  /// Whether stdout closed on its own.
  var _stdoutClosed = false;

  /// Why the App ended an Engine that broke the protocol.
  String? _fault;

  /// Ends the Engine: kills its process and fails every request still
  /// waiting. When the Engine has already stopped but its process hasn't
  /// exited yet, kills it again.
  ///
  /// With [grace], no request can be sent from now on, every request still
  /// waiting fails, and the Engine's stdin is closed, on which it stops on
  /// its own. Only when its process hasn't exited [grace] later is it
  /// killed; [ended] then follows as for any kill.
  void close({Duration? grace}) {
    if (_stopped) {
      if (_exitCode == null) _kill();
      return;
    }
    if (grace == null || _exitCode != null) {
      _end();
      return;
    }
    if (_graceTimer != null) return;
    _close();
    _failPending('the App stopped the Engine');
    unawaited(
      _process.stdin.close().then<void>((_) {}, onError: (Object _) {}),
    );
    _graceTimer = Timer(grace, _end);
  }

  /// Ends the Engine when it hasn't exited within the grace [close] gave it.
  Timer? _graceTimer;

  /// Kills the process, fails every pending request, and completes [ended]
  /// once the process has exited. [fault] says why, when the Engine broke
  /// the protocol.
  void _end({String? fault}) {
    if (_stopped) return;
    _stopped = true;
    _fault = fault;
    _exitGraceTimer?.cancel();
    _graceTimer?.cancel();
    _close();
    // Not awaited, so stopping the Engine never waits on its stdout.
    unawaited(_subscription.cancel());
    unawaited(_stderrSubscription.cancel());
    _kill();
    _failPending(fault ?? 'the App stopped the Engine');
    unawaited(_notifications.close());
    // Stderr's subscription is cancelled, so only the exit is waited for.
    unawaited(_completeEnded(drainStderr: false, killed: true));
  }

  /// Completes [ended] once the process has exited, or once [_exitWait] has
  /// passed, whichever comes first. A process still running by then is
  /// killed. When the App hadn't killed it before, as when its stdout ended
  /// on its own, the App then waits up to [_exitWait] again for the kill to
  /// take effect, so that the next Engine doesn't start while this one still
  /// holds the Device's memory.
  ///
  /// With [drainStderr], once the process has exited, stderr gets to deliver
  /// the rest of its output ([_drainStderr]). Then both pipes stop being
  /// read.
  Future<void> _completeEnded({
    required bool drainStderr,
    required bool killed,
  }) async {
    final exit = _process.exitCode;
    await exit.timeout(_exitWait, onTimeout: () => -1);
    if (_exitCode == null) {
      _kill();
      if (!killed) await exit.timeout(_exitWait, onTimeout: () => -1);
    }
    if (drainStderr && _exitCode != null) await _drainStderr();
    final drained = _stdoutClosed && _stderrDone.isCompleted;
    unawaited(_subscription.cancel());
    unawaited(_stderrSubscription.cancel());
    final bytes = _stderr.toBytes();
    _ended.complete(
      EngineEnd(
        exitCode: _exitCode,
        killed: _killed,
        drained: drained,
        stderr: utf8.decode(
          bytes.length > stderrCaptureBytes
              ? bytes.sublist(0, stderrCaptureBytes)
              : bytes,
          allowMalformed: true,
        ),
        fault: _fault,
        exited: exit.then<void>((_) {}),
      ),
    );
  }

  /// Waits until stderr closes, or until it has delivered nothing for
  /// [_stderrQuiet], or for [_exitWait] at most: a child process can hold it
  /// open long after the exit, while the end of a traceback can still be on
  /// its way.
  Future<void> _drainStderr() async {
    if (_stderrDone.isCompleted) return;
    final quiet = Completer<void>();
    void restart() {
      _stderrQuietTimer?.cancel();
      _stderrQuietTimer = Timer(_stderrQuiet, () {
        if (!quiet.isCompleted) quiet.complete();
      });
    }

    _onStderrOutput = restart;
    restart();
    try {
      await Future.any([_stderrDone.future, quiet.future])
          .timeout(_exitWait, onTimeout: () {});
    } finally {
      _onStderrOutput = null;
      _stderrQuietTimer?.cancel();
    }
  }

  /// How long stderr may stay silent after the process has exited before the
  /// App stops reading it.
  final Duration _stderrQuiet;

  Timer? _stderrQuietTimer;

  /// Called on each piece of stderr output while [_drainStderr] waits.
  void Function()? _onStderrOutput;

  void _onLine(String line) {
    // Stdout can still deliver lines after it broke and the connection
    // stopped; nothing reads them any more.
    if (_stopped || line.trim().isEmpty) return;
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      // An Engine that breaks the protocol can't be trusted with the next
      // request, so it is ended, as if it had stopped.
      _end(fault: 'the Engine sent a line that is not JSON');
      return;
    }
    if (message is! Map<String, Object?>) {
      _end(fault: 'the Engine sent a message that is not a JSON object');
      return;
    }
    if (message['method'] is String && !message.containsKey('id')) {
      _notifications.add(message);
      return;
    }
    final completer = _pending.remove(message['id']);
    if (completer == null) return;
    final error = message['error'];
    final result = message['result'];
    if (error is Map<String, Object?>) {
      if (error case {'code': final int code, 'message': final String text}) {
        completer.completeError(
          EngineRpcException(code, text, switch (error['data']) {
            final Map<String, Object?> data => data,
            _ => null,
          }),
        );
      } else {
        const fault = 'the Engine sent an error that is not JSON-RPC';
        completer.completeError(EngineConnectionException(fault));
        _end(fault: fault);
      }
    } else if (result is Map<String, Object?>) {
      completer.complete(result);
    } else {
      const fault = 'the Engine sent a response with no result';
      completer.completeError(EngineConnectionException(fault));
      _end(fault: fault);
    }
  }

  void _onStderr(List<int> bytes) {
    if (_stderr.length < stderrCaptureBytes) _stderr.add(bytes);
    _onStderrOutput?.call();
  }

  /// Stdout ended, or the process exited [_exitGrace] ago. A process that is
  /// shutting down is left to exit with its own exit code; one still running
  /// after [_exitWait] is killed, and waited for again.
  void _onStdoutDone() => _stop(kill: false);

  /// Stdout broke, for example on bytes that aren't UTF-8. The process can't
  /// be understood any more, so it is killed at once, and [EngineEnd.fault]
  /// says why.
  void _onStdoutError(Object error) {
    if (_stopped) return;
    _fault = "the Engine's stdout broke ($error)";
    _stop(kill: true);
  }

  /// Stops reading stdout, leaving stderr to drain for [EngineEnd.stderr].
  void _stop({required bool kill}) {
    if (_stopped) return;
    _stopped = true;
    _exitGraceTimer?.cancel();
    _graceTimer?.cancel();
    _close();
    if (kill) _kill();
    _failPending('the Engine stopped');
    unawaited(_notifications.close());
    unawaited(_completeEnded(drainStderr: true, killed: kill));
  }

  void _failPending(String reason) {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      completer.completeError(EngineConnectionException(reason));
    }
  }
}
