import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mintmancer/src/services/app_data_folder.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

/// The language the user chose for the App.
enum LanguagePreference {
  /// The Windows display language, or English when the App doesn't offer it.
  system,
  english,
  vietnamese,
}

/// The color scheme the user chose for the App.
enum ColorSchemePreference {
  /// Follow Windows' light or dark app mode.
  system,
  light,
  dark,
}

/// A Workspace of the App: one per Media type.
enum WorkspaceId {
  /// The Image Workspace.
  image,
}

/// The Device the user chose to run Jobs on, as saved in the settings file:
/// its id as the Engine reported it, and the GPU's PCI vendor id, device id
/// and name, which find it again if its id changes.
class SavedDevice {
  const SavedDevice(this.id, {this.vendorId, this.deviceId, this.name});

  /// What to save for [device]: a GPU with its PCI ids and name, any other
  /// Device by its id alone.
  factory SavedDevice.of(Device device) => device.kind == DeviceKind.gpu
      ? SavedDevice(
          device.id,
          vendorId: device.vendorId,
          deviceId: device.deviceId,
          name: device.name,
        )
      : SavedDevice(device.id);

  /// Reads a saved choice: an object, or an id alone as earlier versions
  /// saved it. Null for Automatic, or when the value is invalid.
  static SavedDevice? fromJson(Object? json) => switch (json) {
    // Earlier versions named a GPU by its CUDA index (`cuda:0`); GPUs are now
    // named by their hardware id, so such a choice names no Device.
    final String id when id.startsWith('cuda:') => null,
    final String id when id.isNotEmpty => SavedDevice(id),
    {'id': final String id} when id.isNotEmpty && !id.startsWith('cuda:') =>
      SavedDevice(
        id,
        vendorId: switch (json['vendor_id']) {
          final int value => value,
          _ => null,
        },
        deviceId: switch (json['device_id']) {
          final int value => value,
          _ => null,
        },
        name: switch (json['name']) {
          final String value when value.isNotEmpty => value,
          _ => null,
        },
      ),
    _ => null,
  };

  final String id;
  final int? vendorId;
  final int? deviceId;
  final String? name;

  Map<String, Object?> toJson() => {
    'id': id,
    'vendor_id': ?vendorId,
    'device_id': ?deviceId,
    'name': ?name,
  };

  @override
  bool operator ==(Object other) =>
      other is SavedDevice &&
      other.id == id &&
      other.vendorId == vendorId &&
      other.deviceId == deviceId &&
      other.name == name;

  @override
  int get hashCode => Object.hash(id, vendorId, deviceId, name);
}

/// The user's preferences, as saved in the settings file.
///
/// To add a preference: add a field with its default, read it in [fromJson]
/// (falling back to the default on its own, so one bad value doesn't reset the
/// others), write it in [toJson], and add it to [copyWith] and [==].
class Settings {
  const Settings({
    this.language = LanguagePreference.system,
    this.colorScheme = ColorSchemePreference.system,
    this.lastWorkspace = WorkspaceId.image,
    this.device,
    this.models = const {},
  });

  /// Reads settings from the file's JSON. A missing or invalid value falls
  /// back to its default.
  factory Settings.fromJson(Map<String, Object?> json) => Settings(
    language: _enumByName(
      json['language'],
      LanguagePreference.values,
      const Settings().language,
    ),
    colorScheme: _enumByName(
      json['color_scheme'],
      ColorSchemePreference.values,
      const Settings().colorScheme,
    ),
    lastWorkspace: _enumByName(
      json['last_workspace'],
      WorkspaceId.values,
      const Settings().lastWorkspace,
    ),
    device: SavedDevice.fromJson(json['device']),
    models: {
      if (json['models'] case final Map<String, Object?> models)
        for (final MapEntry(key: task, value: model) in models.entries)
          if (model is String && model.isNotEmpty) task: model,
    },
  );

  final LanguagePreference language;
  final ColorSchemePreference colorScheme;

  /// The Workspace the App opens in.
  final WorkspaceId lastWorkspace;

  /// The Device the user chose to run Jobs on; null for Automatic. It is
  /// kept when that Device is missing or unusable, in which case the App
  /// chooses automatically.
  final SavedDevice? device;

  /// The id of the Model the user chose for each Task, by the Task's id. One
  /// is kept when that Model is missing or unusable, in which case the App
  /// chooses another.
  final Map<String, String> models;

  Map<String, Object?> toJson() => {
    'language': language.name,
    'color_scheme': colorScheme.name,
    'last_workspace': lastWorkspace.name,
    'device': device?.toJson(),
    'models': models,
  };

  Settings copyWith({
    LanguagePreference? language,
    ColorSchemePreference? colorScheme,
    WorkspaceId? lastWorkspace,
    SavedDevice? Function()? device,
    Map<String, String>? models,
  }) => Settings(
    language: language ?? this.language,
    colorScheme: colorScheme ?? this.colorScheme,
    lastWorkspace: lastWorkspace ?? this.lastWorkspace,
    device: device == null ? this.device : device(),
    models: models ?? this.models,
  );

  @override
  bool operator ==(Object other) =>
      other is Settings &&
      other.language == language &&
      other.colorScheme == colorScheme &&
      other.lastWorkspace == lastWorkspace &&
      other.device == device &&
      other.models.length == models.length &&
      models.entries.every((e) => other.models[e.key] == e.value);

  @override
  int get hashCode => Object.hash(
    language,
    colorScheme,
    lastWorkspace,
    device,
    Object.hashAllUnordered(
      models.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

T _enumByName<T extends Enum>(Object? value, List<T> values, T fallback) {
  for (final candidate in values) {
    if (candidate.name == value) return candidate;
  }
  return fallback;
}

/// Loads and saves [Settings] as JSON in one file.
class SettingsService {
  SettingsService(this.file);

  /// The settings file: `%LOCALAPPDATA%\MintMancer\settings.json`.
  /// See [appDataFolder] for when it is elsewhere.
  static File defaultFile() =>
      File('${appDataFolder().path}${Platform.pathSeparator}settings.json');

  final File file;
  Future<void> _saving = Future.value();

  /// Reads the settings. A missing, unreadable or corrupt file gives the
  /// defaults.
  Future<Settings> load() async {
    try {
      final json = jsonDecode(await file.readAsString());
      return json is Map<String, Object?>
          ? Settings.fromJson(json)
          : const Settings();
    } on FileSystemException {
      return const Settings();
    } on FormatException {
      return const Settings();
    }
  }

  /// Writes [settings], replacing the file in one step so that a crash
  /// mid-write leaves the previous file intact. Saves run in the order they
  /// were called.
  ///
  /// A failed write is ignored: the change still applies until the App exits.
  Future<void> save(Settings settings) =>
      _saving = _saving.then((_) => _write(settings));

  Future<void> _write(Settings settings) async {
    final temp = File('${file.path}.tmp');
    try {
      await file.parent.create(recursive: true);
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(settings.toJson()),
        flush: true,
      );
      await temp.rename(file.path);
    } on FileSystemException {
      // Nothing to report to: preferences are not worth interrupting the user.
    }
  }
}
