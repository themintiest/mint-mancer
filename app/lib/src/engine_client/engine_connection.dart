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
        .listen(_onLine, onDone: _onDone, onError: _onStdoutError);
    // Keeps the start of stderr for [startFailure] and drains the rest, so
    // that the Engine never blocks on a full pipe. The Engine's log holds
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
    // the exit ends the connection too. [ended] completes at once, so that no
    // more requests are sent and the Engine is shown as stopping; requests
    // already sent get [_exitGrace] for stdout to deliver their answers.
    unawaited(
      _process.exitCode.then((_) {
        _exited = true;
        if (_closed) return;
        _completeEnded();
        _exitGraceTimer = Timer(_exitGrace, _onDone);
      }),
    );
  }

  /// How long after the process exits stdout may still deliver its last
  /// messages before the connection ends.
  final Duration _exitGrace;

  Timer? _exitGraceTimer;

  /// Starts an Engine with [start] and connects to it, with the deadlines
  /// it waits for the process as it ends: [_exitGrace], [_exitWait] and
  /// [_stderrQuiet].
  static Future<EngineConnection> start(
    EngineStarter start, {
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
  var _closed = false;
  final _ended = Completer<void>.sync();
  final _done = Completer<void>();

  /// Completes the moment the connection ends or the process exits, before
  /// any pending request fails, and calls its listeners at once: from then
  /// on no request can be sent. The process may still be running; see
  /// [done].
  Future<void> get ended => _ended.future;

  void _completeEnded() {
    if (!_ended.isCompleted) _ended.complete();
  }

  /// Completes when the process has exited, however long that takes; never,
  /// if it doesn't.
  Future<void> get exited => _process.exitCode.then<void>((_) {});

  /// Whether requests can still be sent.
  bool get isOpen => !_closed && !_exited;

  /// Whether the process has exited. From then on no request is sent, while
  /// stdout may still deliver the answers to those already sent.
  var _exited = false;

  /// Completes once the Engine has stopped: it exited, its stdout broke, it
  /// broke the protocol, or [close] ended it. The process has exited by then,
  /// unless it was still running [_exitWait] after the App killed it. Its
  /// stdout and stderr are no longer read.
  Future<void> get done => _done.future;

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
    if (!isOpen) {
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

  /// Why the Engine failed before its handshake completed, where [error] is
  /// what went wrong. When the Engine has exited, the record holds its exit
  /// code instead of [error]; either way it holds the start of its stderr.
  /// When the App ended the Engine, it holds why instead of [error], next to
  /// the exit code.
  ///
  /// When the connection has ended, it first waits for [done], and so never
  /// waits longer than that does. The exit code is then null when the
  /// process hadn't exited by then.
  Future<EngineStartFailure> startFailure(String error) async {
    if (_closed) await done;
    final exitCode = _exitCode;
    final endReason = _endReason;
    final bytes = _stderr.toBytes();
    return EngineStartFailure(
      launch: _process.launch,
      error: switch ((endReason, exitCode)) {
        (final String reason, null) =>
          '$reason; the process had not exited ${_exitWait.inSeconds} s '
              'after it was killed',
        (final String reason, _) => reason,
        (null, null) => error,
        (null, _) => null,
      },
      exitCode: exitCode,
      stderr: utf8.decode(
        bytes.length > stderrCaptureBytes
            ? bytes.sublist(0, stderrCaptureBytes)
            : bytes,
        allowMalformed: true,
      ),
    );
  }

  /// How long [done] waits for a stopping Engine to exit, and then, when the
  /// App had to kill it, for the kill to take effect.
  final Duration _exitWait;

  /// The process's exit code, once [done] has seen it.
  int? _exitCode;

  /// Ends the Engine process; [reason] says why, for [startFailure].
  /// When the connection has already ended but the process hasn't exited
  /// yet, kills it.
  Future<void> close([String reason = 'the App stopped the Engine']) async {
    if (_closed) {
      if (_exitCode == null) _process.kill();
      return;
    }
    _end(reason);
  }

  /// Why the App ended the Engine; null when it didn't.
  String? _endReason;

  /// Kills the process, fails every pending request with [reason], and
  /// completes [done] once the process has exited.
  void _end(String reason) {
    if (_closed) return;
    _closed = true;
    _endReason = reason;
    _exitGraceTimer?.cancel();
    _completeEnded();
    // Not awaited, so stopping the Engine never waits on its stdout.
    unawaited(_subscription.cancel());
    unawaited(_stderrSubscription.cancel());
    _process.kill();
    _failPending(reason);
    unawaited(_notifications.close());
    // Stderr's subscription is cancelled, so only the exit is waited for.
    unawaited(_completeDoneOnExit(drainStderr: false, killed: true));
  }

  /// Completes [done] once the process has exited, or once [_exitWait] has
  /// passed, whichever comes first. A process still running by then is
  /// killed. When the App hadn't killed it before, as when its stdout ended
  /// on its own, the App then waits up to [_exitWait] again for the kill to
  /// take effect, so that the next Engine doesn't start while this one still
  /// holds the Device's memory.
  ///
  /// With [drainStderr], once the process has exited, stderr gets to deliver
  /// the rest of its output ([_drainStderr]). Then both pipes stop being
  /// read.
  Future<void> _completeDoneOnExit({
    required bool drainStderr,
    required bool killed,
  }) async {
    final exit = _process.exitCode.then<void>((code) => _exitCode = code);
    await exit.timeout(_exitWait, onTimeout: () {});
    if (_exitCode == null) {
      _process.kill();
      if (!killed) await exit.timeout(_exitWait, onTimeout: () {});
    }
    if (drainStderr && _exitCode != null) await _drainStderr();
    unawaited(_subscription.cancel());
    unawaited(_stderrSubscription.cancel());
    _done.complete();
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
    // ended; nothing reads them any more.
    if (_closed || line.trim().isEmpty) return;
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      // An Engine that breaks the protocol can't be trusted with the next
      // request, so it is ended, as if it had stopped.
      _end('the Engine sent a line that is not JSON');
      return;
    }
    if (message is! Map<String, Object?>) return;
    if (message['method'] is String && !message.containsKey('id')) {
      _notifications.add(message);
      return;
    }
    final completer = _pending.remove(message['id']);
    if (completer == null) return;
    final error = message['error'];
    final result = message['result'];
    if (error is Map<String, Object?>) {
      completer.completeError(
        EngineRpcException(
          error['code'] as int? ?? 0,
          error['message'] as String? ?? '',
          switch (error['data']) {
            final Map<String, Object?> data => data,
            _ => null,
          },
        ),
      );
    } else if (result is Map<String, Object?>) {
      completer.complete(result);
    } else {
      const reason = 'the Engine sent a response with no result';
      completer.completeError(EngineConnectionException(reason));
      _end(reason);
    }
  }

  void _onStderr(List<int> bytes) {
    if (_stderr.length < stderrCaptureBytes) _stderr.add(bytes);
    _onStderrOutput?.call();
  }

  /// Stdout ended, or the process exited. A process that is shutting down
  /// is left to exit with its own exit code, for [startFailure]; one still
  /// running after [_exitWait] is killed, and waited for again.
  void _onDone() => _stop(kill: false);

  /// Stdout broke, for example on bytes that aren't UTF-8. The process can't
  /// be understood any more, so it is killed at once, and [startFailure]
  /// says why.
  void _onStdoutError(Object error) {
    if (_closed) return;
    _endReason = "the Engine's stdout broke ($error)";
    _stop(kill: true);
  }

  /// Ends the connection, leaving stderr to drain for [startFailure].
  void _stop({required bool kill}) {
    if (_closed) return;
    _closed = true;
    _exitGraceTimer?.cancel();
    _completeEnded();
    if (kill) _process.kill();
    _failPending('the Engine stopped');
    unawaited(_notifications.close());
    unawaited(_completeDoneOnExit(drainStderr: true, killed: kill));
  }

  void _failPending(String reason) {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      completer.completeError(EngineConnectionException(reason));
    }
  }
}
