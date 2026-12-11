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
  EngineConnection._(this._process) {
    _subscription = _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onDone, onError: (Object _) => _onDone());
    // Keeps the start of stderr for [startFailure] and drains the rest, so
    // that the Engine never blocks on a full pipe. The Engine's log holds
    // everything it writes there.
    _stderrSubscription = _process.stderr.listen(
      _onStderr,
      onDone: _stderrDone.complete,
      onError: (Object _) {},
      cancelOnError: false,
    );
  }

  /// Starts an Engine with [start] and connects to it.
  static Future<EngineConnection> start(EngineStarter start) async =>
      EngineConnection._(await start());

  final EngineProcess _process;
  late final StreamSubscription<String> _subscription;
  late final StreamSubscription<List<int>> _stderrSubscription;
  final _stderr = BytesBuilder(copy: false);
  final _stderrDone = Completer<void>();
  var _stdoutEnded = false;
  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _notifications = StreamController<Map<String, Object?>>.broadcast();
  var _nextId = 1;
  var _closed = false;
  final _ended = Completer<void>.sync();
  final _done = Completer<void>();

  /// Completes the moment the connection ends, before any pending request
  /// fails, and calls its listeners at once: from then on no request can be
  /// sent. The process may still be running; see [done].
  Future<void> get ended => _ended.future;

  /// Completes when the process has exited, however long that takes; never,
  /// if it doesn't.
  Future<void> get exited => _process.exitCode.then<void>((_) {});

  /// Whether requests can still be sent.
  bool get isOpen => !_closed;

  /// Completes once the Engine has stopped: it exited, its stdout broke, it
  /// broke the protocol, or [close] ended it. The process has exited by then,
  /// unless it was still running [_exitWait] after the App killed it.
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
    if (_closed) {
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
  /// what went wrong. When the Engine has stopped, the record holds its exit
  /// code instead of [error]; either way it holds the start of its stderr.
  Future<EngineStartFailure> startFailure(String error) async {
    int? exitCode;
    if (_stdoutEnded) {
      exitCode = await _process.exitCode
          .then<int?>((code) => code)
          .timeout(_exitWait, onTimeout: () => null);
      await _stderrDone.future.timeout(_exitWait, onTimeout: () {});
    }
    final bytes = _stderr.toBytes();
    return EngineStartFailure(
      launch: _process.launch,
      error: exitCode == null ? error : null,
      exitCode: exitCode,
      stderr: utf8.decode(
        bytes.length > stderrCaptureBytes
            ? bytes.sublist(0, stderrCaptureBytes)
            : bytes,
        allowMalformed: true,
      ),
    );
  }

  /// How long [startFailure] waits for a stopping Engine's exit code and the
  /// rest of its stderr.
  static const _exitWait = Duration(seconds: 5);

  /// Ends the Engine process.
  Future<void> close() async => _end('the Engine was stopped');

  /// Kills the process, fails every pending request with [reason], and
  /// completes [done] once the process has exited.
  void _end(String reason) {
    if (_closed) return;
    _closed = true;
    _ended.complete();
    // Not awaited, so stopping the Engine never waits on its stdout.
    unawaited(_subscription.cancel());
    unawaited(_stderrSubscription.cancel());
    _process.kill();
    _failPending(reason);
    unawaited(_notifications.close());
    unawaited(_completeDoneOnExit());
  }

  Future<void> _completeDoneOnExit() async {
    await _process.exitCode
        .then<void>((_) {})
        .timeout(_exitWait, onTimeout: () {});
    _done.complete();
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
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
  }

  /// Stdout ended, or broke, for example on bytes that aren't UTF-8. The
  /// process may still be running, so it is killed; stderr is left to drain
  /// for [startFailure].
  void _onDone() {
    _stdoutEnded = true;
    if (_closed) return;
    _closed = true;
    _ended.complete();
    _process.kill();
    _failPending('the Engine stopped');
    unawaited(_notifications.close());
    unawaited(_completeDoneOnExit());
  }

  void _failPending(String reason) {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      completer.completeError(EngineConnectionException(reason));
    }
  }
}
