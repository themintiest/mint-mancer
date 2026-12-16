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

/// Starts an Engine process. With [readAgain] it reads the command line
/// (the Python, the packages folder and its Runtime packages) afresh;
/// without it, it starts the Engine with the command line of its last start
/// that read one, and reads one only when there is none. Throws
/// [EngineStartFailure] when the process can't be started, or the command
/// line can't be read: a failed read never falls back to an older one.
typedef EngineStarter = Future<EngineProcess> Function({
  required bool readAgain,
});

/// Starts the Engine's process as [launch] says: [EngineLaunch.python] with
/// [EngineLaunch.arguments] in [EngineLaunch.workingDirectory], with exactly
/// [EngineLaunch.environment] as its environment. Throws [ProcessException]
/// when it can't be started.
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
    this.appEnvironment = const {},
  });

  /// The absolute path to the Python interpreter.
  final String python;
  final LaunchSource pythonSource;

  /// The folder of installed Packages, passed to the Engine as
  /// `--packages-dir`.
  final String packagesFolder;
  final LaunchSource packagesSource;

  /// The installed Runtime packages read in [packagesFolder], by id: those
  /// on the import path and those skipped.
  final List<RuntimePackage> runtimePackages;

  /// The App's own environment variables, which the Engine inherits except
  /// for [removedVariables].
  final Map<String, String> appEnvironment;

  /// The folder the Engine starts in: [python]'s own, so that native code
  /// that loads a DLL by name never finds one in the folder the App happened
  /// to be started from.
  String get workingDirectory => File(python).parent.path;

  /// The command-line arguments [python] is started with: in isolated mode
  /// (`-I`), which keeps the working directory, the user's own
  /// site-packages and every inherited `PYTHON*` variable off the Engine's
  /// import path, with one `--import-path` for each folder of the Runtime
  /// packages, in order. The Engine adds those after its own site-packages.
  List<String> get arguments => [
    '-I',
    '-m',
    'mintmancer_engine',
    '--packages-dir',
    packagesFolder,
    for (final package in runtimePackages)
      for (final folder in package.importPaths) ...['--import-path', folder],
  ];

  /// The Engine's whole environment: the App's own, without
  /// [removedVariables]. Isolated mode ignores every `PYTHON*` variable, so
  /// the Engine's import path comes from [arguments] alone.
  Map<String, String> get environment => {
    for (final MapEntry(:key, :value) in appEnvironment.entries)
      if (!removedVariables.contains(key.toUpperCase())) key: value,
  };
}

/// The environment variables the Engine is started without, by their names in
/// capitals (Windows ignores their case). Each makes ncnn load a Vulkan driver
/// DLL itself, which bypasses the Vulkan loader that the Engine checked its
/// GPUs through. They are removed, not set empty: an empty variable is still
/// set.
const removedVariables = {
  'VK_ICD_FILENAMES',
  'VK_DRIVER_FILES',
  'NCNN_VULKAN_DRIVER',
};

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
/// `python -I -m mintmancer_engine --packages-dir <packages folder>`, with an
/// `--import-path` for each folder of the installed Runtime packages that
/// [readRuntimePackages] finds there, in the folder of its Python. Each start
/// with `readAgain` reads all of it afresh; the others reuse the last one.
///
/// In a debug build the interpreter is [enginePythonVariable] and the
/// packages folder is [packagesFolderVariable], each when it is set, read from
/// [environment] (the process environment by default). Otherwise, and always
/// in a [release] build, the interpreter is the Python installed next to the
/// App at `engine/python/python.exe`, and the packages folder is
/// `%LOCALAPPDATA%\MintMancer\packages`. [spawn] starts the process.
///
/// The default packages folder has no fallback: when `%LOCALAPPDATA%` is
/// missing, empty or not an absolute path, the start fails without reading
/// any Packages, rather than putting Runtime code on the import path from a
/// folder nobody installed it in, such as the temporary folder or the root
/// of a drive.
EngineStarter engineProcessStarter({
  required RuntimePackagesReader readRuntimePackages,
  Map<String, String>? environment,
  bool release = isReleaseBuild,
  EngineSpawn spawn = spawnEngineProcess,
}) {
  EngineLaunch? last;
  return ({required readAgain}) async {
    if (readAgain || last == null) {
      // A read that fails leaves no command line to fall back to.
      last = null;
      last = await _readLaunch(
        environment: environment,
        release: release,
        readRuntimePackages: readRuntimePackages,
      );
    }
    final launch = last!;
    try {
      return await spawn(launch);
    } on ProcessException catch (e) {
      throw EngineStartFailure(
        launch: launch,
        error: '${e.message.trim()} (OS error ${e.errorCode})',
      );
    }
  };
}

/// Reads the command line the Engine starts with. Throws
/// [EngineStartFailure] when there is no packages folder.
Future<EngineLaunch> _readLaunch({
  required Map<String, String>? environment,
  required bool release,
  required RuntimePackagesReader readRuntimePackages,
}) async {
  final variables = environment ?? Platform.environment;
  final (pythonSetting, pythonSource) = _setting(
    variables,
    enginePythonVariable,
    release: release,
    fallback: () =>
        File(Platform.resolvedExecutable).parent.uri
            .resolve('engine/python/python.exe')
            .toFilePath(),
  );
  final python = _absolutePython(pythonSetting, variables);
  final localAppData = variables[_localAppDataVariable];
  final localAppDataProblem = switch (localAppData) {
    null => '$_localAppDataVariable is not set',
    '' => '$_localAppDataVariable is empty',
    final path when !Directory(path).isAbsolute =>
      '$_localAppDataVariable is not an absolute path: $path',
    _ => null,
  };
  final (packages, packagesSource) = _setting(
    variables,
    packagesFolderVariable,
    release: release,
    fallback: () {
      final separator = Platform.pathSeparator;
      final base = localAppDataProblem == null
          ? localAppData!
          : '%$_localAppDataVariable%';
      return '$base${separator}MintMancer${separator}packages';
    },
  );
  if (packagesSource != LaunchSource.variable && localAppDataProblem != null) {
    throw EngineStartFailure(
      launch: EngineLaunch(
        python: python,
        pythonSource: pythonSource,
        packagesFolder: packages,
        packagesSource: packagesSource,
      ),
      error:
          '$localAppDataProblem, so there is no default packages folder; '
          'the Engine was not started',
    );
  }
  final packagesFolder = Directory(packages).absolute.path;
  return EngineLaunch(
    python: python,
    pythonSource: pythonSource,
    packagesFolder: packagesFolder,
    packagesSource: packagesSource,
    runtimePackages: await readRuntimePackages(packagesFolder),
    appEnvironment: variables,
  );
}

/// [python] as an absolute path, so that the Engine can start in its folder.
/// A name without a folder, such as `python`, is looked up in the folders of
/// `PATH` in [variables], with `.exe` added when it has no extension and
/// quotes taken off each folder, as Windows does. When it isn't found there
/// it is kept as it is, and Windows looks for it when the Engine starts.
String _absolutePython(String python, Map<String, String> variables) {
  if (python.contains(RegExp(r'[\\/:]'))) return File(python).absolute.path;
  final name = python.contains('.') ? python : '$python.exe';
  final path = variables['PATH'] ?? variables['Path'] ?? '';
  for (final entry in path.split(';')) {
    final folder = entry.replaceAll('"', '');
    if (folder.isEmpty) continue;
    final candidate = File('$folder${Platform.pathSeparator}$name');
    if (_exists(candidate.path)) return candidate.absolute.path;
  }
  return python;
}

/// Whether there is a file at [path]. Its link isn't followed: an app
/// execution alias, such as the Microsoft Store's `python.exe`, is a link
/// Windows starts but can't open as a file.
bool _exists(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

/// The environment variable that names the user's Local AppData folder, which
/// holds the default packages folder.
const _localAppDataVariable = 'LOCALAPPDATA';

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
Future<EngineProcess> spawnEngineProcess(EngineLaunch launch) async {
  // Checked first: Windows would otherwise fail on the working directory,
  // the Python's folder, with an error that doesn't name the Python. A name
  // without a folder, not found on PATH, is left for Windows to look for.
  if (File(launch.python).isAbsolute && !_exists(launch.python)) {
    throw ProcessException(
      launch.python,
      launch.arguments,
      "the Engine's Python doesn't exist: ${launch.python}",
      _fileNotFound,
    );
  }
  return _RealEngineProcess(
    await Process.start(
      launch.python,
      launch.arguments,
      workingDirectory: launch.workingDirectory,
      environment: launch.environment,
      includeParentEnvironment: false,
    ),
    launch,
  );
}

/// Windows' `ERROR_FILE_NOT_FOUND`.
const _fileNotFound = 2;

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
