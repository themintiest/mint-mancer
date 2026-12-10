import 'dart:async';
import 'dart:io';

/// A running Engine process, seen through its stdio.
///
/// Tests replace the real process with a fake that speaks the protocol.
abstract interface class EngineProcess {
  /// The Engine's stdin.
  StreamSink<List<int>> get stdin;

  /// The Engine's stdout, which carries only JSON-RPC messages.
  Stream<List<int>> get stdout;

  /// Completes with the exit code when the process ends.
  Future<int> get exitCode;

  /// Ends the process.
  void kill();
}

/// Starts an Engine process.
typedef EngineStarter = Future<EngineProcess> Function();

/// The environment variable that names the Python interpreter to run the
/// Engine with, for development (for example `engine/.venv/Scripts/python.exe`).
const enginePythonVariable = 'MINTMANCER_ENGINE_PYTHON';

/// Starts the real Engine: `python -m mintmancer_engine`.
///
/// The interpreter is [enginePythonVariable] when set, otherwise the Python
/// installed next to the App at `engine/python/python.exe`.
Future<EngineProcess> startEngineProcess() async {
  final python =
      Platform.environment[enginePythonVariable] ??
      File(Platform.resolvedExecutable).parent.uri
          .resolve('engine/python/python.exe')
          .toFilePath();
  final process = await Process.start(python, ['-m', 'mintmancer_engine']);
  return _RealEngineProcess(process);
}

class _RealEngineProcess implements EngineProcess {
  _RealEngineProcess(this._process) {
    // The Engine's log file holds everything it writes to stderr, so stderr
    // is only drained, so that the Engine never blocks on a full pipe.
    unawaited(_process.stderr.drain<void>());
  }

  final Process _process;

  @override
  StreamSink<List<int>> get stdin => _process.stdin;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void kill() => _process.kill();
}
