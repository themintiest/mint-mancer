import 'dart:async';
import 'dart:convert';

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
  }

  /// Starts an Engine with [start] and connects to it.
  static Future<EngineConnection> start(EngineStarter start) async =>
      EngineConnection._(await start());

  final EngineProcess _process;
  late final StreamSubscription<String> _subscription;
  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _notifications = StreamController<Map<String, Object?>>.broadcast();
  var _nextId = 1;
  var _closed = false;

  /// The notifications the Engine sends, such as `job.progress`: each one's
  /// whole message.
  Stream<Map<String, Object?>> get notifications => _notifications.stream;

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

  /// Ends the Engine process.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    // Not awaited, so stopping the Engine never waits on its stdout.
    unawaited(_subscription.cancel());
    _process.kill();
    _failPending('the Engine was stopped');
    unawaited(_notifications.close());
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      _failPending('the Engine sent a line that is not JSON');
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
      completer.completeError(
        EngineConnectionException('the Engine sent a response with no result'),
      );
    }
  }

  void _onDone() {
    _closed = true;
    _failPending('the Engine stopped');
    unawaited(_notifications.close());
  }

  void _failPending(String reason) {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      completer.completeError(EngineConnectionException(reason));
    }
  }
}
