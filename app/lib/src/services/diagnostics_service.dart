import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mintmancer/src/engine_client/engine_process.dart';
import 'package:mintmancer/src/services/app_data_folder.dart';
import 'package:mintmancer/src/services/engine_event_record.dart';
import 'package:mintmancer/src/services/protocol_types.dart';
import 'package:mintmancer/src/services/windows_path_forms.dart';

/// The App's version: the `version` in pubspec.yaml, without the build number.
const appVersion = '1.0.0';

/// Builds the diagnostics a user pastes into a problem report: the App
/// version, the Engine's state, what the App started it with, the Devices,
/// Runtimes, Models and installed Packages, why the Engine failed to start,
/// the App's record of Engine events and the end of the Engine's log.
///
/// Diagnostics are in English, whatever the App's language, and never contain
/// the user's home folder: it is replaced with `~`, in its long form and in
/// its short form (8.3 names).
class DiagnosticsService {
  DiagnosticsService({
    required this.logFolder,
    required String? homeFolder,
    required String? homeFolderShortForm,
    required this.windowsVersion,
  }) : _home = _homePattern(homeFolder, homeFolderShortForm);

  /// The Engine's log folder: `%LOCALAPPDATA%\MintMancer\logs`, where the
  /// Engine writes it. [environment] and [temporaryFolder] are as for
  /// [appDataFolder], which says when it is elsewhere.
  static Directory defaultLogFolder({
    Map<String, String>? environment,
    Directory? temporaryFolder,
  }) {
    final folder = appDataFolder(
      environment: environment,
      temporaryFolder: temporaryFolder,
    );
    return Directory('${folder.path}${Platform.pathSeparator}logs');
  }

  /// The user's home folder: `%USERPROFILE%` in [environment], the App's own
  /// by default, in the long form Windows gives it. `%USERPROFILE%` can name
  /// it by its short form.
  static String? defaultHomeFolder({Map<String, String>? environment}) =>
      switch (_givenHomeFolder(environment)) {
        final home? => windowsLongForm(home) ?? home,
        null => null,
      };

  /// The short form (8.3 names) Windows gives the user's home folder, if it
  /// gives one. Windows can give no short form of a long form it gave: then
  /// this is `%USERPROFILE%` as it is, when it differs from the home folder.
  static String? defaultHomeFolderShortForm({
    Map<String, String>? environment,
  }) {
    final given = _givenHomeFolder(environment);
    final home = defaultHomeFolder(environment: environment);
    if (home == null) return null;
    return windowsShortForm(home) ?? (given == home ? null : given);
  }

  /// `%USERPROFILE%` in [environment], the App's own by default, without the
  /// `\\?\` prefix and `..` parts it can carry, which the paths in the log
  /// don't.
  static String? _givenHomeFolder(Map<String, String>? environment) =>
      switch ((environment ?? Platform.environment)['USERPROFILE']) {
        final home? => normalizedWindowsPath(home),
        null => null,
      };

  /// The Windows version as Dart reports it, for example
  /// `"Windows 10 Pro" 10.0 (Build 19045)`.
  static String defaultWindowsVersion() => Platform.operatingSystemVersion;

  /// How many lines of the log the diagnostics end with.
  static const logLines = 200;

  /// The most of each log file that is read, from its end.
  static const _maxBytesPerFile = 256 * 1024;

  final Directory logFolder;
  final String windowsVersion;
  final RegExp? _home;

  /// The diagnostics text. [engine] describes the Engine's state, [launch]
  /// is what the App started it with, if it did, [devices], [runtimes],
  /// [models] and [packages] are what it reported, if anything,
  /// [startFailure] is why it failed to start, if it did, and [events] is
  /// the App's record of Engine events in this session.
  Future<String> report({
    required String engine,
    required List<Device> devices,
    List<Runtime> runtimes = const [],
    List<Model> models = const [],
    List<InstalledPackage> packages = const [],
    EngineLaunch? launch,
    EngineStartFailure? startFailure,
    EngineEventRecord? events,
  }) async {
    final log = await _logTail();
    final text = [
      'MintMancer diagnostics',
      'App version: $appVersion',
      'Windows: ${_windows(windowsVersion)}',
      'Engine: $engine',
      if (launch != null) ..._launch(launch),
      if (startFailure != null) ..._startFailure(startFailure),
      '',
      'Devices:',
      if (devices.isEmpty) '  (none reported)',
      for (final device in devices) '  ${_device(device)}',
      '',
      'Runtimes:',
      if (runtimes.isEmpty) '  (none reported)',
      for (final runtime in runtimes)
        '  ${runtime.id}: ${_status(runtime.reason, ok: 'available', notOk: 'unavailable')}',
      '',
      'Models:',
      if (models.isEmpty) '  (none reported)',
      for (final model in models)
        '  ${model.id}: ${model.architecture} on ${model.runtimes.join(', ')}, '
            'from ${model.package}; '
            '${_status(model.reason, ok: 'usable', notOk: 'unusable')}',
      '',
      'Packages:',
      if (packages.isEmpty) '  (none reported)',
      for (final package in packages)
        '  ${package.id} ${package.version}: '
            '${[?package.kind, _status(package.reason, ok: 'ok', notOk: 'broken')].join('; ')}',
      '',
      'App events:',
      ..._events(events),
      '',
      'Engine log (last $logLines lines):',
      if (log.isEmpty) '  (no log found)',
      ...log,
      '',
    ].join('\n');
    return _withoutHome(text);
  }

  String _withoutHome(String text) =>
      _home == null ? text : text.replaceAll(_home, '~');

  /// [version] as Dart reports it, `"<name>" <major>.<minor> (Build <n>)`,
  /// with Windows 11 named as such. Dart takes the name from the registry's
  /// `ProductName`, which still says Windows 10 on Windows 11, so a name that
  /// starts with `Windows 10` becomes `Windows 11` from build 22000 on.
  /// Anything else is kept as it is.
  static String _windows(String version) {
    final build = RegExp(r'^"Windows 10(?: [^"]*)?" \d+\.\d+ \(Build (\d+)\)$')
        .firstMatch(version)
        ?.group(1);
    final number = build == null ? null : int.tryParse(build);
    if (number == null || number < _firstWindows11Build) return version;
    return version.replaceFirst('"Windows 10', '"Windows 11');
  }

  static const _firstWindows11Build = 22000;

  static List<String> _launch(EngineLaunch launch) {
    final pythonFrom = _source(
      launch.pythonSource,
      enginePythonVariable,
      'the installed layout',
    );
    final packagesFrom = _source(
      launch.packagesSource,
      packagesFolderVariable,
      'the default folder',
    );
    return [
      '  Python: ${launch.python}',
      '  Python from: $pythonFrom',
      '  Packages folder: ${launch.packagesFolder}',
      '  Packages folder from: $packagesFrom',
      '  Runtime packages:',
      if (launch.runtimePackages.isEmpty) '    (none)',
      for (final RuntimePackage(:id, :version, :skipped)
          in launch.runtimePackages)
        '    $id $version: '
            '${skipped == null ? 'on the import path' : 'skipped: $skipped'}',
    ];
  }

  /// Where a setting came from: its environment [variable], or [fallback]
  /// and why.
  static String _source(
    LaunchSource source,
    String variable,
    String fallback,
  ) => switch (source) {
    LaunchSource.variable => variable,
    LaunchSource.defaultVariableIgnored =>
      '$fallback ($variable is ignored in a release build)',
    LaunchSource.defaultVariableUnset => '$fallback ($variable is not set)',
  };

  static List<String> _startFailure(EngineStartFailure failure) {
    final stderr = const LineSplitter().convert(failure.stderr);
    return [
      if (failure.error case final error?) '  Error: $error',
      if (failure.exitCode case final code?) '  Exit code: $code',
      '  Stderr before the handshake:',
      if (stderr.isEmpty) '    (none)',
      for (final line in stderr) '    $line',
    ];
  }

  /// [ok] when there is no [reason]; otherwise [notOk], the code and its
  /// parameters.
  static String _status(
    Unavailability? reason, {
    required String ok,
    required String notOk,
  }) => reason == null
      ? ok
      : [
          '$notOk: ${reason.code}',
          for (final MapEntry(:key, :value) in reason.params.entries)
            '$key=$value',
        ].join(' ');

  /// The record's events, oldest first, after how many were dropped.
  static List<String> _events(EngineEventRecord? record) {
    final events = record?.events ?? const [];
    final dropped = record?.dropped ?? 0;
    if (events.isEmpty && dropped == 0) return const ['  (none)'];
    return [
      if (dropped > 0)
        '  ($dropped earlier event${dropped == 1 ? '' : 's'} dropped)',
      for (final event in events) '  ${_event(event)}',
    ];
  }

  static String _event(EngineEvent event) {
    final what = switch (event.kind) {
      EngineEventKind.switchedToCpu =>
        'switched Jobs to the CPU for the session after repeated GPU crashes',
      EngineEventKind.endedForCancel =>
        'ended the Engine: a cancelled Job didn’t stop',
    };
    final device = switch ((event.deviceId, event.deviceName)) {
      (final id?, final name?) => ' on $id ($name)',
      (final id?, null) => ' on $id',
      _ => '',
    };
    final job = event.jobId == null ? '' : '; Job ${event.jobId}$device';
    // To the millisecond, in UTC.
    final at = DateTime.fromMillisecondsSinceEpoch(
      event.at.millisecondsSinceEpoch,
      isUtc: true,
    ).toIso8601String();
    return '$at $what$job';
  }

  static String _device(Device device) {
    final memory = device.memoryBytes;
    final details = [
      if (device.gpuType case final type?)
        '${device.kind.name} (${type.name})'
      else
        device.kind.name,
      ?device.name,
      if (memory != null)
        '${(memory / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB',
      if (device.driverVersion case final driver?) 'driver $driver',
    ].join(', ');
    final reason = device.reason;
    final status = reason == null
        ? 'usable'
        : [
            'unusable: ${reason.code}',
            for (final MapEntry(:key, :value) in reason.params.entries)
              '$key=$value',
          ].join(' ');
    return '${device.id}: $details; $status';
  }

  /// The last [logLines] lines of the log, across the current file and the
  /// one rotated before it.
  Future<List<String>> _logTail() async {
    final separator = Platform.pathSeparator;
    final lines = <String>[];
    for (final name in ['engine.log.1', 'engine.log']) {
      lines.addAll(await _tailOf(File('${logFolder.path}$separator$name')));
    }
    return lines.sublist(max(0, lines.length - logLines));
  }

  static Future<List<String>> _tailOf(File file) async {
    try {
      final handle = await file.open();
      try {
        final length = await handle.length();
        final start = max(0, length - _maxBytesPerFile);
        await handle.setPosition(start);
        final bytes = await handle.read(length - start);
        final lines = const LineSplitter().convert(
          utf8.decode(bytes, allowMalformed: true),
        );
        // A read that starts mid-file starts mid-line: drop that part line.
        return start > 0 && lines.isNotEmpty ? lines.sublist(1) : lines;
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      return const [];
    }
  }

  /// Matches [home] in any case, with either slash, but not as the start of a
  /// longer name: `C:\Users\ann` doesn't match in `C:\Users\anna`.
  ///
  /// Each part of [home] matches its long spelling or its spelling in
  /// [shortForm], so a path that mixes them, such as
  /// `D:\Long Profiles\JOHNDO~1`, matches too.
  static RegExp? _homePattern(String? home, String? shortForm) {
    final parts = _pathParts(home);
    // A home folder at a drive root would match too much.
    if (parts.length < 2) return null;
    final shortParts = shortForm == null ? parts : _pathParts(shortForm);
    const separator = r'[\\/]+';
    // A home folder on a share, \\server\share\..., starts with the slashes
    // before it.
    final start = home!.startsWith(RegExp(r'[\\/]{2}')) ? r'[\\/]*' : '';
    final String body;
    if (shortParts.length == parts.length) {
      body = [
        for (var i = 0; i < parts.length; i++)
          _eitherSpelling(parts[i], shortParts[i]),
      ].join(separator);
    } else {
      // Windows shortens part by part, so this doesn't happen: match either
      // form whole.
      String whole(List<String> form) =>
          form.map(RegExp.escape).join(separator);
      body = '(?:${whole(parts)}|${whole(shortParts)})';
    }
    return RegExp('$start$body(?![\\w.-])', caseSensitive: false);
  }

  static List<String> _pathParts(String? path) => (path ?? '')
      .split(RegExp(r'[\\/]+'))
      .where((part) => part.isNotEmpty)
      .toList();

  /// A pattern for one part of a path, in its [long] or its [short] spelling.
  static String _eitherSpelling(String long, String short) {
    if (long == short) return RegExp.escape(long);
    // The longer one first: where one starts the other, the shorter one alone
    // would end the match early.
    final spellings = [long, short]
      ..sort((a, b) => b.length.compareTo(a.length));
    return '(?:${spellings.map(RegExp.escape).join('|')})';
  }
}
