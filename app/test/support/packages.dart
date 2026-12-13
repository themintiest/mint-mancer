import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';

/// The Package manifest schema shared with the Engine.
final JsonSchema packageSchema = JsonSchema.create(
  jsonDecode(File('../protocol/package.schema.json').readAsStringSync())
      as Object,
  schemaVersion: SchemaVersion.draft2020_12,
);

/// Any SHA-256 checksum: the App doesn't check them when it starts the Engine.
final _checksum = '0' * 64;

/// The manifest of a Runtime package [id] [version] whose Runtime puts
/// [importPaths] on the Engine's import path.
Map<String, Object?> runtimeManifest(
  String id,
  String version, {
  List<String> importPaths = const ['Lib/site-packages'],
}) => {
  'format': 2,
  'id': id,
  'kind': 'runtime',
  'version': version,
  'compatible_engine': {'min': '0.1.0'},
  'license': {
    'id': 'BSD-3-Clause',
    'files': ['LICENSE.txt'],
  },
  'files': [
    {'path': 'LICENSE.txt', 'sha256': _checksum},
  ],
  'runtime': {'id': 'torch', 'import_paths': importPaths},
};

/// The manifest of a Model package [id] [version] with one Model.
Map<String, Object?> modelManifest(String id, String version) => {
  'format': 2,
  'id': id,
  'kind': 'model',
  'version': version,
  'compatible_engine': {'min': '0.1.0'},
  'license': {
    'id': 'BSD-3-Clause',
    'files': ['LICENSE.txt'],
  },
  'files': [
    {'path': 'RealESRGAN_x4plus.pth', 'sha256': _checksum},
    {'path': 'LICENSE.txt', 'sha256': _checksum},
  ],
  'models': [
    {
      'id': 'RealESRGAN_x4plus',
      'architecture': 'realesrgan',
      'native_scale': 4,
      'content_type': 'photo',
      'license': {
        'id': 'BSD-3-Clause',
        'files': ['LICENSE.txt'],
      },
      'weights': {
        'torch': ['RealESRGAN_x4plus.pth'],
      },
    },
  ],
};

/// Installs a Package with [manifest] into [packagesFolder], at
/// `<id>/<version>/`, with its files and import-path folders, and returns its
/// folder.
///
/// Fails the test unless the manifest matches the Package schema, or with
/// `valid: false`, unless it doesn't; a manifest that doesn't is installed
/// without its files.
Directory installPackage(
  Directory packagesFolder,
  Map<String, Object?> manifest, {
  bool valid = true,
}) {
  final result = packageSchema.validate(manifest);
  expect(
    result.isValid,
    valid,
    reason: valid
        ? 'the manifest should match the schema: ${result.errors.join('; ')}'
        : 'the manifest should break the schema',
  );
  final folder = installManifestText(
    packagesFolder,
    manifest['id']! as String,
    manifest['version']! as String,
    const JsonEncoder.withIndent('  ').convert(manifest),
  );
  if (valid) {
    for (final file in manifest['files']! as List<Object?>) {
      File('${folder.path}/${(file! as Map<String, Object?>)['path']}')
          .createSync(recursive: true);
    }
    final runtime = manifest['runtime'] as Map<String, Object?>?;
    for (final path in runtime?['import_paths'] as List<Object?>? ?? []) {
      Directory('${folder.path}/$path').createSync(recursive: true);
    }
  }
  return folder;
}

/// Installs a Package folder `<id>/<version>/` into [packagesFolder] whose
/// `package.json` holds [text], which need not be a manifest, or even JSON.
Directory installManifestText(
  Directory packagesFolder,
  String id,
  String version,
  String text,
) {
  final folder = Directory('${packagesFolder.path}\\$id\\$version')
    ..createSync(recursive: true);
  File('${folder.path}\\package.json').writeAsStringSync(text);
  return folder;
}

/// The folder [path], relative to the Package [id] [version] in
/// [packagesFolder], as the App puts it on the Engine's import path.
String importPath(
  Directory packagesFolder,
  String id,
  String version,
  String path,
) => [packagesFolder.path, id, version, ...path.split('/')].join(r'\');
