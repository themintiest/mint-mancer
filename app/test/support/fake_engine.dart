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

/// The id of [usableGpu]: its Vulkan `deviceUUID`.
const gpuId = '96ac80ed-ea61-e7be-757f-f7f26ba4849b';

/// A usable GPU, as the Engine reports it.
const usableGpu = <String, Object?>{
  'id': gpuId,
  'kind': 'gpu',
  'name': 'NVIDIA GeForce RTX 5070',
  'memory_bytes': 12884901888,
  'vendor_id': 0x10DE,
  'device_id': 0x2F04,
  'gpu_type': 'discrete',
  'driver_version': '621.40',
  'status': 'usable',
};

/// A usable integrated GPU, as the Engine reports it.
const integratedGpu = <String, Object?>{
  'id': '00000000-1000-0000-0000-000000000000',
  'kind': 'gpu',
  'name': 'AMD Radeon(TM) Graphics',
  'memory_bytes': 8589934592,
  'vendor_id': 0x1002,
  'device_id': 0x13C0,
  'gpu_type': 'integrated',
  'status': 'usable',
};

/// The CPU, as the Engine reports it.
const cpu = <String, Object?>{
  'id': 'cpu',
  'kind': 'cpu',
  'name': 'AMD Ryzen 5 7500F 6-Core Processor',
  'status': 'usable',
};

/// The license of the default Packages, as the Engine reports it.
const defaultLicense = <String, Object?>{
  'id': 'BSD-3-Clause',
  'files': [
    r'C:\Users\Test\AppData\Local\MintMancer\packages\realesrgan-x4plus\1.0.0\LICENSE.txt',
  ],
};

/// The default Model, usable, as the Engine reports it.
const defaultModel = <String, Object?>{
  'id': 'RealESRGAN_x4plus',
  'architecture': 'realesrgan',
  'runtimes': ['torch', 'ncnn'],
  'native_scale': 4,
  'content_type': 'photo',
  'package': 'realesrgan-x4plus',
  'license': defaultLicense,
  'status': 'usable',
};

/// [model] made unusable for the reason [code], with [params].
Map<String, Object?> unusable(
  Map<String, Object?> model,
  String code, [
  Map<String, Object?> params = const {},
]) => {
  ...model,
  'status': 'unusable',
  'reason': {'code': code, 'params': params},
};

/// The PyTorch Runtime, available.
const torchRuntime = <String, Object?>{'id': 'torch', 'status': 'available'};

/// The default Model package, sound.
const defaultModelPackage = <String, Object?>{
  'id': 'realesrgan-x4plus',
  'version': '1.0.0',
  'kind': 'model',
  'license': defaultLicense,
  'status': 'ok',
};

/// The result of a successful `engine.hello`.
Map<String, Object?> helloResult({
  List<Map<String, Object?>> devices = const [usableGpu, cpu],
  List<Map<String, Object?>> models = const [defaultModel],
  List<Map<String, Object?>> runtimes = const [torchRuntime],
  List<Map<String, Object?>> packages = const [defaultModelPackage],
  int? protocolVersion,
}) => {
  'protocol_version':
      protocolVersion ?? protocolSchema['x-protocol-version']! as int,
  'engine_version': '0.1.0',
  'devices': devices,
  'packages': packages,
  'runtimes': runtimes,
  'models': models,
  'tasks': [
    {'id': 'image_upscaling', 'media_type': 'image'},
  ],
};

/// What a [FakeEngine] started through [FakeEngine.start] says it was started
/// with.
const fakeEngineLaunch = EngineLaunch(
  python: r'C:\Users\Test\mintmancer\engine\.venv\Scripts\python.exe',
  pythonSource: LaunchSource.variable,
  packagesFolder: r'C:\Users\Test\mintmancer\engine\.dev-packages',
  packagesSource: LaunchSource.variable,
);

/// Each time the App starts the Engine, as it does again after the Engine
/// stops, a new [FakeEngine] made by [make]. Start them with [start] in place
/// of the App's Engine starter, or with [spawn] in place of the process start
/// inside it.
class FakeEngines {
  FakeEngines(this.make);

  final FakeEngine Function() make;

  /// Every fake started so far, oldest first.
  final started = <FakeEngine>[];

  /// For each start through [start], whether the App asked to read the
  /// command line again.
  final readAgain = <bool>[];

  /// The fake started last.
  FakeEngine get current => started.last;

  /// An [EngineStarter] that starts a new fake.
  Future<EngineProcess> start({required bool readAgain}) async {
    this.readAgain.add(readAgain);
    return _add(make());
  }

  /// An [EngineSpawn] that starts a new fake.
  Future<EngineProcess> spawn(EngineLaunch launch) =>
      _add(make()).spawn(launch);

  FakeEngine _add(FakeEngine engine) {
    started.add(engine);
    return engine;
  }
}

/// Stands in for the Engine process. It validates every message against the
/// protocol schema, writes [stderrText] to stderr as it starts, answers
/// `engine.hello` with [hello] (with a null [hello] it exits with
/// [exitCodeWithoutHello] without answering), and holds each `job.run` until the test ends
/// the Job with [succeed], [fail] or [crash], reporting [progress] meanwhile.
/// It answers `job.cancel` at once and then fails the Job with `cancelled`,
/// as the real Engine does, unless [cancelStopsJob] is false. With
/// [hangsOnCancel] it neither answers `job.cancel` nor stops the Job, as an
/// Engine stuck inside a Runtime would. With [hangsOnHello] it never answers
/// `engine.hello`, as an Engine stuck while it starts would. When the App
/// closes its stdin it exits with code 0, as the Engine does, unless
/// [ignoresStdinClose]. With
/// [exitsAfterHello] it exits as
/// soon as it has answered `engine.hello`. It writes [stdoutBeforeHello],
/// when given, to stdout before it answers, as an Engine whose library
/// prints would. Without [hello], it closes stdout at once and exits on its
/// own [exitAfterStdoutCloses] later, as Python shutting down does. Once killed, it exits after
/// [exitDelay], as a process stuck in a driver call takes a while to.
///
/// Start it with [start] in place of the App's Engine starter, or with
/// [spawn] in place of the process start inside it, to see the [arguments],
/// [environment] and [workingDirectory] the App starts the Engine with.
///
/// Set [validateResponses] to false only to imitate an Engine whose messages
/// this App's schema doesn't describe (another protocol version).
class FakeEngine implements EngineProcess {
  FakeEngine({
    this.hello,
    this.stderrText = '',
    this.exitCodeWithoutHello = 1,
    this.validateResponses = true,
    this.cancelStopsJob = true,
    this.hangsOnCancel = false,
    this.hangsOnHello = false,
    this.ignoresStdinClose = false,
    this.exitsAfterHello = false,
    this.exitDelay = Duration.zero,
    this.stdoutBeforeHello,
    this.exitAfterStdoutCloses = Duration.zero,
  }) {
    if (stderrText.isNotEmpty) _stderr.add(utf8.encode(stderrText));
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _onRequest,
          onDone: () {
            stdinClosed = true;
            if (!ignoresStdinClose) _end(0);
          },
        );
  }

  final Map<String, Object?>? hello;
  final String stderrText;
  final int exitCodeWithoutHello;
  final bool validateResponses;
  final bool cancelStopsJob;
  final bool hangsOnCancel;
  final bool hangsOnHello;
  final bool ignoresStdinClose;
  final bool exitsAfterHello;
  final Duration exitDelay;
  final String? stdoutBeforeHello;
  final Duration exitAfterStdoutCloses;
  final _stdin = StreamController<List<int>>();
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();

  /// Whether the App ended the process.
  bool killed = false;

  /// Whether the process's stdin has closed.
  bool stdinClosed = false;

  /// How many times the App asked to end the process.
  int killCount = 0;

  /// Every request the App sent.
  final requests = <Map<String, Object?>>[];

  /// The `job.run` request the fake is holding, or null.
  Map<String, Object?>? runningJob;

  /// The `params` of every `job.run` request the App sent.
  List<Map<String, Object?>> get jobRuns => [
    for (final request in requests)
      if (request['method'] == 'job.run')
        request['params']! as Map<String, Object?>,
  ];

  /// The `job_id` of every `job.cancel` request the App sent.
  List<String> get cancelledJobIds => [
    for (final request in requests)
      if (request['method'] == 'job.cancel')
        (request['params']! as Map<String, Object?>)['job_id']! as String,
  ];

  /// An [EngineStarter] that returns this fake.
  Future<EngineProcess> start({bool readAgain = true}) async => this;

  /// An [EngineSpawn]: the App's Engine starter starts this fake as it would
  /// start the Engine's process.
  Future<EngineProcess> spawn(EngineLaunch launch) async {
    expectSync(_spawnedWith, isNull, reason: 'the Engine was started twice');
    _spawnedWith = launch;
    return this;
  }

  EngineLaunch? _spawnedWith;

  /// The executable the App started this fake with through [spawn]; null
  /// until it has.
  String? get executable => _spawnedWith?.python;

  /// The command-line arguments the App started this fake with through
  /// [spawn]; null until it has.
  List<String>? get arguments => _spawnedWith?.arguments;

  /// The whole environment the App started this fake with through [spawn];
  /// null until it has.
  Map<String, String>? get environment => _spawnedWith?.environment;

  /// The folder the App started this fake in through [spawn]; null until it
  /// has.
  String? get workingDirectory => _spawnedWith?.workingDirectory;

  @override
  EngineLaunch get launch => _spawnedWith ?? fakeEngineLaunch;

  @override
  StreamSink<List<int>> get stdin => _stdinSink;

  late final _stdinSink = _FakeStdin(_stdin.sink, () => _exit.isCompleted);

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void kill() {
    killCount++;
    if (killed) return;
    killed = true;
    _exitAfterDelay();
  }

  Timer? _exitTimer;

  void _exitAfterDelay() {
    if (_exitTimer != null) return;
    if (exitDelay == Duration.zero) {
      _end(1);
    } else {
      _exitTimer = Timer(exitDelay, () => _end(1));
    }
  }

  /// Whether the process has exited.
  bool get exited => _exit.isCompleted;

  /// Writes [text] to stderr, even after the process has exited while its
  /// pipes stay open, as a pipe still delivering its last output does.
  void writeStderr(String text) => _stderr.add(utf8.encode(text));

  /// Whether the App is still reading the process's stdout or stderr.
  bool get pipesRead => _stdout.hasListener || _stderr.hasListener;

  /// Writes [bytes] to stdout as they are, such as a line that isn't JSON or
  /// bytes that aren't UTF-8.
  void sendRaw(List<int> bytes) => _stdout.add(bytes);

  /// Writes the start of the running Job's output and its Preview, as the
  /// Engine has when it stops partway through writing them. Returns their
  /// paths. It goes on writing them until the process exits, as a killed
  /// process does until Windows has ended it.
  List<String> writePartialOutput() {
    final output = _runningParams['output_path']! as String;
    final dot = output.lastIndexOf('.');
    _partialOutput = [output, '${output.substring(0, dot)}.preview.png'];
    _writePartialOutput();
    return _partialOutput;
  }

  var _partialOutput = const <String>[];

  void _writePartialOutput() {
    for (final path in _partialOutput) {
      File(path).writeAsBytesSync([0x89, 0x50, 0x4e, 0x47]);
    }
  }

  /// Reports progress of the running Job.
  void progress(int done, int total) {
    _send({
      'jsonrpc': '2.0',
      'method': 'job.progress',
      'params': {
        'job_id': _runningParams['job_id'],
        'done': done,
        'total': total,
      },
    }, 'JobProgressNotification');
  }

  /// Finishes the running Job: writes [output] to the output path and
  /// [preview] next to it, as the Engine does, and answers with both paths.
  /// Both are placeholder bytes, which aren't an image, by default.
  void succeed({List<int>? output, List<int>? preview}) {
    final job = _takeRunningJob();
    final outputPath =
        (job['params']! as Map<String, Object?>)['output_path']! as String;
    final previewPath = '$outputPath.preview.png';
    File(outputPath).writeAsBytesSync(output ?? utf8.encode('output'));
    File(previewPath).writeAsBytesSync(preview ?? utf8.encode('preview'));
    _send({
      'jsonrpc': '2.0',
      'id': job['id'],
      'result': {'output_path': outputPath, 'preview_path': previewPath},
    }, 'JobRunResponse');
  }

  /// Fails the running Job with [code]. Pass `validate: false` for a code the
  /// schema doesn't list, as a newer Engine might send.
  void fail(String code, {bool validate = true}) {
    final job = _takeRunningJob();
    final response = {
      'jsonrpc': '2.0',
      'id': job['id'],
      'error': {
        'code': -32000,
        'message': 'the Job failed',
        'data': {'code': code, 'params': <String, Object?>{}},
      },
    };
    _send(response, validate ? 'ErrorResponse' : null);
  }

  /// The Engine process dies.
  /// The process exits, while its stdout and stderr stay open, as when a
  /// child process it started holds on to them.
  void exitLeavingPipesOpen() {
    if (!_exit.isCompleted) _exit.complete(1);
  }

  /// With an [exitDelay], its stdout closes at once, while the process and
  /// its stderr end only after the delay.
  void crash() {
    if (exitDelay != Duration.zero) unawaited(_stdout.close());
    _exitAfterDelay();
  }

  Map<String, Object?> get _runningParams {
    final job = runningJob;
    expectSync(job, isNotNull, reason: 'no Job is running');
    return job!['params']! as Map<String, Object?>;
  }

  Map<String, Object?> _takeRunningJob() {
    _runningParams;
    final job = runningJob!;
    runningJob = null;
    return job;
  }

  void _onRequest(String line) {
    final request = jsonDecode(line) as Map<String, Object?>;
    requests.add(request);
    switch (request['method']) {
      case 'engine.hello':
        expectValid(request, 'EngineHelloRequest');
        if (hangsOnHello) return;
        if (stdoutBeforeHello case final text?) sendRaw(utf8.encode(text));
        final result = hello;
        if (result == null) {
          if (exitAfterStdoutCloses == Duration.zero) {
            _end(exitCodeWithoutHello);
          } else {
            unawaited(_stdout.close());
            Timer(exitAfterStdoutCloses, () => _end(exitCodeWithoutHello));
          }
          return;
        }
        _send({
          'jsonrpc': '2.0',
          'id': request['id'],
          'result': result,
        }, validateResponses ? 'EngineHelloResponse' : null);
        if (exitsAfterHello) _end(1);
      case 'job.run':
        expectValid(request, 'JobRunRequest');
        expectSync(runningJob, isNull, reason: 'a Job is already running');
        runningJob = request;
      case 'job.cancel':
        expectValid(request, 'JobCancelRequest');
        if (hangsOnCancel) return;
        _send({
          'jsonrpc': '2.0',
          'id': request['id'],
          'result': <String, Object?>{},
        }, 'JobCancelResponse');
        final jobId = (request['params']! as Map<String, Object?>)['job_id'];
        if (cancelStopsJob &&
            runningJob != null &&
            _runningParams['job_id'] == jobId) {
          fail('cancelled');
        }
      default:
        expectSync(
          request['method'],
          isIn(['engine.hello', 'job.run', 'job.cancel']),
        );
    }
  }

  void _send(Map<String, Object?> message, String? definition) {
    if (definition != null) expectValid(message, definition);
    _stdout.add(utf8.encode('${jsonEncode(message)}\n'));
  }

  void _end(int code) {
    if (_exit.isCompleted) return;
    _writePartialOutput();
    _exit.complete(code);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    unawaited(_stdin.close());
    unawaited(_stdinSink.close());
  }
}

/// The fake Engine's stdin. Once the process has exited, a write fails the
/// way a broken pipe does: through [done], as a real process's stdin
/// reports it.
class _FakeStdin implements StreamSink<List<int>> {
  _FakeStdin(this._sink, this._exited);

  final StreamSink<List<int>> _sink;
  final bool Function() _exited;
  final _done = Completer<void>();

  @override
  void add(List<int> data) {
    if (_exited()) {
      if (!_done.isCompleted) {
        _done.completeError(
          const FileSystemException('The pipe is being closed'),
        );
      }
      return;
    }
    _sink.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _sink.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) => _sink.addStream(stream);

  @override
  Future<void> close() {
    unawaited(_sink.close());
    if (!_done.isCompleted) _done.complete();
    return _done.future;
  }

  @override
  Future<void> get done => _done.future;
}
