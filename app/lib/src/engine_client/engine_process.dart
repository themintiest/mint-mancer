import 'dart:async';
import 'dart:io';

/// A running Engine process, seen through its stdio.
///
/// Tests replace the real process with a fake that speaks the protocol.
abstract interface class EngineProcess {
  /// What the process was started with.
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

/// Starts the Engine's process as [launch] says: [EngineLaunch.python] with
/// [EngineLaunch.arguments], and [EngineLaunch.environment] on top of the
/// App's own environment. Throws [ProcessException] when it can't be started.
///
/// Tests replace it with a fake Engine.
typedef EngineSpawn = Future<EngineProcess> Function(EngineLaunch launch);

/// Reads the installed Runtime packages in the packages folder
/// [packagesFolder]: those whose folders go on the Engine's import path, and
/// those skipped. Never throws.
typedef RuntimePackagesReader = Future<List<RuntimePackage>> Function(
  String packagesFolder,
);

/// The environment variable that names the Python interpreter to run the
/// Engine with, for development (for example `engine/.venv/Scripts/python.exe`).
/// Only debug builds read it.
const enginePythonVariable = 'MINTMANCER_ENGINE_PYTHON';

/// The environment variable that names the packages folder, for development
/// (for example `engine/.dev-packages`). Only debug builds read it.
const packagesFolderVariable = 'MINTMANCER_PACKAGES_DIR';

/// The environment variable that holds the Engine's Python import path.
const importPathVariable = 'PYTHONPATH';

/// What separates the folders in [importPathVariable].
final importPathSeparator = Platform.isWindows ? ';' : ':';

/// Whether this is a release build. Plain Dart, so that this module needs no
/// Flutter import.
const isReleaseBuild = bool.fromEnvironment('dart.vm.product');

/// Where a setting the Engine is started with came from.
enum LaunchSource {
  /// Its environment variable, in a debug build.
  variable,

  /// Its default: the variable is set but was ignored, because this is a
  /// release build.
  defaultVariableIgnored,

  /// Its default: the variable is not set.
  defaultVariableUnset,
}

/// An installed Runtime package, as the App read it to start the Engine.
class RuntimePackage {
  const RuntimePackage({
    required this.id,
    required this.version,
    this.importPaths = const [],
    this.skipped,
  });

  final String id;
  final String version;

  /// The folders it puts on the Engine's import path, in order; empty when
  /// [skipped].
  final List<String> importPaths;

  /// Why the App left it off the import path, in English, for diagnostics;
  /// null when it is on it.
  final String? skipped;
}

/// What an Engine process is started with.
class EngineLaunch {
  const EngineLaunch({
    required this.python,
    required this.pythonSource,
    required this.packagesFolder,
    required this.packagesSource,
    this.runtimePackages = const [],
  });

  /// The path to the Python interpreter.
  final String python;
  final LaunchSource pythonSource;

  /// The folder of installed Packages, passed to the Engine as
  /// `--packages-dir`.
  final String packagesFolder;
  final LaunchSource packagesSource;

  /// The installed Runtime packages read in [packagesFolder], by id: those
  /// on the import path and those skipped.
  final List<RuntimePackage> runtimePackages;

  /// The command-line arguments [python] is started with.
  List<String> get arguments => [
    '-m',
    'mintmancer_engine',
    '--packages-dir',
    packagesFolder,
  ];

  /// The environment variables set for the Engine, on top of the App's own.
  ///
  /// The import path holds the Runtime packages' folders and nothing else,
  /// even when it is empty: an import path the App inherited would put other
  /// Python code in front of the Engine.
  Map<String, String> get environment => {
    importPathVariable: [
      for (final package in runtimePackages) ...package.importPaths,
    ].join(importPathSeparator),
  };
}

/// Why the Engine failed before its handshake completed, or why an Engine
/// that had completed it stopped.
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

/// Returns the [EngineStarter] for the real Engine:
/// `python -m mintmancer_engine --packages-dir <packages folder>`, with the
/// installed Runtime packages that [readRuntimePackages] finds there on its
/// import path.
///
/// In a debug build the interpreter is [enginePythonVariable] and the
/// packages folder is [packagesFolderVariable], each when it is set, read from
/// [environment] (the process environment by default). Otherwise, and always
/// in a [release] build, the interpreter is the Python installed next to the
/// App at `engine/python/python.exe`, and the packages folder is
/// `%LOCALAPPDATA%\MintMancer\packages`. [spawn] starts the process.
EngineStarter engineProcessStarter({
  required RuntimePackagesReader readRuntimePackages,
  Map<String, String>? environment,
  bool release = isReleaseBuild,
  EngineSpawn spawn = spawnEngineProcess,
}) => () async {
  final variables = environment ?? Platform.environment;
  final (python, pythonSource) = _setting(
    variables,
    enginePythonVariable,
    release: release,
    fallback: () =>
        File(Platform.resolvedExecutable).parent.uri
            .resolve('engine/python/python.exe')
            .toFilePath(),
  );
  final (packages, packagesSource) = _setting(
    variables,
    packagesFolderVariable,
    release: release,
    fallback: () {
      final separator = Platform.pathSeparator;
      final base = variables['LOCALAPPDATA'] ?? Directory.systemTemp.path;
      return '$base${separator}MintMancer${separator}packages';
    },
  );
  final packagesFolder = Directory(packages).absolute.path;
  final launch = EngineLaunch(
    python: python,
    pythonSource: pythonSource,
    packagesFolder: packagesFolder,
    packagesSource: packagesSource,
    runtimePackages: await readRuntimePackages(packagesFolder),
  );
  try {
    return await spawn(launch);
  } on ProcessException catch (e) {
    throw EngineStartFailure(
      launch: launch,
      error: '${e.message.trim()} (OS error ${e.errorCode})',
    );
  }
};

/// The value of the environment variable [name] in [variables] when it is
/// set and this isn't a [release] build; otherwise [fallback]. With where the
/// value came from.
(String, LaunchSource) _setting(
  Map<String, String> variables,
  String name, {
  required bool release,
  required String Function() fallback,
}) {
  final value = variables[name];
  if (value == null || value.isEmpty) {
    return (fallback(), LaunchSource.defaultVariableUnset);
  }
  if (release) return (fallback(), LaunchSource.defaultVariableIgnored);
  return (value, LaunchSource.variable);
}

/// Starts the real Engine's process. See [EngineSpawn].
Future<EngineProcess> spawnEngineProcess(EngineLaunch launch) async =>
    _RealEngineProcess(
      await Process.start(
        launch.python,
        launch.arguments,
        environment: launch.environment,
      ),
      launch,
    );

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
