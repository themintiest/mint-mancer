import 'dart:async';
import 'dart:io';

/// A running Engine process, seen through its stdio.
///
/// Tests replace the real process with a fake that speaks the protocol.
abstract interface class EngineProcess {
  /// The Python the process was started with.
  EngineLaunch get launch;

  /// The Engine's stdin.
  StreamSink<List<int>> get stdin;

  /// The Engine's stdout, which carries only JSON-RPC messages.
  Stream<List<int>> get stdout;

  /// The Engine's stderr. Once the Engine has set up its log, the log holds
  /// everything written here.
  Stream<List<int>> get stderr;

  /// Completes with the exit code when the process ends.
  Future<int> get exitCode;

  /// Ends the process.
  void kill();
}

/// Starts an Engine process. Throws [EngineStartFailure] when the process
/// can't be started.
typedef EngineStarter = Future<EngineProcess> Function();

/// The environment variable that names the Python interpreter to run the
/// Engine with, for development (for example `engine/.venv/Scripts/python.exe`).
/// Only debug builds read it.
const enginePythonVariable = 'MINTMANCER_ENGINE_PYTHON';

/// Whether this is a release build. Plain Dart, so that this module needs no
/// Flutter import.
const isReleaseBuild = bool.fromEnvironment('dart.vm.product');

/// Where the Python that runs the Engine came from.
enum EnginePythonSource {
  /// [enginePythonVariable], in a debug build.
  variable,

  /// The Python installed next to the App; [enginePythonVariable] is set but
  /// was ignored because this is a release build.
  installedVariableIgnored,

  /// The Python installed next to the App; [enginePythonVariable] is not set.
  installed,
}

/// The Python an Engine process is started with.
class EngineLaunch {
  const EngineLaunch(this.python, this.source);

  /// The path to the interpreter.
  final String python;

  final EnginePythonSource source;
}

/// Why the Engine failed before its handshake completed.
///
/// Holds technical text for diagnostics, never shown on screen. Paths in it
/// may contain the user's home folder.
class EngineStartFailure implements Exception {
  const EngineStartFailure({
    required this.launch,
    this.error,
    this.exitCode,
    this.stderr = '',
  });

  final EngineLaunch launch;

  /// Why the process couldn't be started, or what went wrong while it ran;
  /// null when [exitCode] says it.
  final String? error;

  /// The exit code, when the process started and then exited.
  final int? exitCode;

  /// The start of what the process wrote to stderr, at most
  /// [stderrCaptureBytes] of it.
  final String stderr;

  @override
  String toString() =>
      'EngineStartFailure(${launch.python}, ${error ?? 'exit code $exitCode'})';
}

/// How much of the Engine's stderr an [EngineStartFailure] keeps.
const stderrCaptureBytes = 4 * 1024;

/// Returns the [EngineStarter] for the real Engine: `python -m mintmancer_engine`.
///
/// In a debug build the interpreter is [enginePythonVariable] when it is set,
/// read from [environment] (the process environment by default). Otherwise,
/// and always in a [release] build, it is the Python installed next to the
/// App at `engine/python/python.exe`.
EngineStarter engineProcessStarter({
  Map<String, String>? environment,
  bool release = isReleaseBuild,
}) => () async {
  final variable = (environment ?? Platform.environment)[enginePythonVariable];
  final hasVariable = variable != null && variable.isNotEmpty;
  final launch = hasVariable && !release
      ? EngineLaunch(variable, EnginePythonSource.variable)
      : EngineLaunch(
          File(Platform.resolvedExecutable).parent.uri
              .resolve('engine/python/python.exe')
              .toFilePath(),
          hasVariable
              ? EnginePythonSource.installedVariableIgnored
              : EnginePythonSource.installed,
        );
  try {
    final process = await Process.start(launch.python, [
      '-m',
      'mintmancer_engine',
    ]);
    return _RealEngineProcess(process, launch);
  } on ProcessException catch (e) {
    throw EngineStartFailure(
      launch: launch,
      error: '${e.message.trim()} (OS error ${e.errorCode})',
    );
  }
};

class _RealEngineProcess implements EngineProcess {
  _RealEngineProcess(this._process, this.launch);

  final Process _process;

  @override
  final EngineLaunch launch;

  @override
  StreamSink<List<int>> get stdin => _process.stdin;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void kill() => _process.kill();
}
