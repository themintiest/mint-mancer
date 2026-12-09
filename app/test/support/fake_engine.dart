import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:mintmancer/src/engine_client/engine_process.dart';

/// The protocol schema shared with the Engine.
final Map<String, Object?> protocolSchema = jsonDecode(
  File('../protocol/protocol.schema.json').readAsStringSync(),
) as Map<String, Object?>;

/// Fails the test unless [message] matches `$defs/<definition>`.
void expectValid(Object? message, String definition) {
  final schema = JsonSchema.create({
    r'$ref': '#/\$defs/$definition',
    r'$defs': protocolSchema[r'$defs'],
  }, schemaVersion: SchemaVersion.draft2020_12);
  final result = schema.validate(message);
  expectSync(
    result.isValid,
    isTrue,
    reason: '$definition: ${result.errors.join('; ')}\n$message',
  );
}

/// A usable GPU, as the Engine reports it.
const usableGpu = <String, Object?>{
  'id': 'cuda:0',
  'kind': 'cuda',
  'name': 'NVIDIA GeForce RTX 5070',
  'memory_bytes': 12884901888,
  'driver_version': '621.40',
  'status': 'usable',
};

/// The CPU, as the Engine reports it.
const cpu = <String, Object?>{
  'id': 'cpu',
  'kind': 'cpu',
  'name': 'AMD Ryzen 5 7500F 6-Core Processor',
  'status': 'usable',
};

/// The result of a successful `engine.hello`.
Map<String, Object?> helloResult({
  List<Map<String, Object?>> devices = const [usableGpu, cpu],
  int? protocolVersion,
}) => {
  'protocol_version':
      protocolVersion ?? protocolSchema['x-protocol-version']! as int,
  'engine_version': '0.1.0',
  'devices': devices,
  'models': <Object?>[],
  'tasks': [
    {'id': 'image_upscaling', 'media_type': 'image'},
  ],
};

/// Stands in for the Engine process. It validates every request against the
/// protocol schema and answers `engine.hello` with [hello]; with a null
/// [hello] it exits without answering.
///
/// Set [validateResponses] to false only to imitate an Engine whose messages
/// this App's schema doesn't describe (another protocol version).
class FakeEngine implements EngineProcess {
  FakeEngine({this.hello, this.validateResponses = true}) {
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onRequest);
  }

  final Map<String, Object?>? hello;
  final bool validateResponses;
  final _stdin = StreamController<List<int>>();
  final _stdout = StreamController<List<int>>();
  final _exit = Completer<int>();

  /// Whether the App ended the process.
  bool killed = false;

  /// Every request the App sent.
  final requests = <Map<String, Object?>>[];

  /// An [EngineStarter] that returns this fake.
  Future<EngineProcess> start() async => this;

  @override
  StreamSink<List<int>> get stdin => _stdin.sink;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void kill() {
    killed = true;
    _end(1);
  }

  void _onRequest(String line) {
    final request = jsonDecode(line) as Map<String, Object?>;
    requests.add(request);
    expectSync(request['method'], 'engine.hello');
    expectValid(request, 'EngineHelloRequest');
    final result = hello;
    if (result == null) {
      _end(1);
      return;
    }
    final response = {'jsonrpc': '2.0', 'id': request['id'], 'result': result};
    if (validateResponses) expectValid(response, 'EngineHelloResponse');
    _stdout.add(utf8.encode('${jsonEncode(response)}\n'));
  }

  void _end(int code) {
    if (_exit.isCompleted) return;
    _exit.complete(code);
    unawaited(_stdout.close());
    unawaited(_stdin.close());
  }
}
