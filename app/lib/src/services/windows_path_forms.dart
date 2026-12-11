import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// `GetShortPathNameW` and `GetLongPathNameW`, which share one signature.
typedef _PathFormNative = Uint32 Function(
  Pointer<Utf16> path,
  Pointer<Utf16> answer,
  Uint32 length,
);
typedef _PathForm = int Function(
  Pointer<Utf16> path,
  Pointer<Utf16> answer,
  int length,
);

/// The short form (8.3 names) Windows gives [path], such as
/// `C:\Users\JOHNDO~1` for `C:\Users\John Doe`, from `GetShortPathNameW`.
///
/// Null when Windows gives none: when [path] doesn't exist, when its volume
/// has 8.3 names turned off, when no part of it is long, or when the call
/// fails. Never throws.
String? windowsShortForm(String path) => _askWindows('GetShortPathNameW', path);

/// The long form Windows gives [path], such as `C:\Users\John Doe` for
/// `C:\Users\JOHNDO~1`, from `GetLongPathNameW`.
///
/// Null when Windows gives none: when [path] doesn't exist, when it gives
/// [path] back unchanged, or when the call fails. Never throws.
String? windowsLongForm(String path) => _askWindows('GetLongPathNameW', path);

/// [path] as the `kernel32` [function] gives it, or null when it gives none
/// or gives [path] back unchanged.
String? _askWindows(String function, String path) {
  if (!Platform.isWindows) return null;
  try {
    final ask = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<_PathFormNative, _PathForm>(function);
    final found = _answer(ask, path) ?? _answerPastPathLimit(ask, path);
    return found == path ? null : found;
  } on ArgumentError {
    // kernel32 or the function couldn't be loaded, or memory not allocated.
    return null;
  }
}

/// [path] as Windows reads it, in the spelling Windows gives its forms in:
/// without the `\\?\` prefix, and with backslashes and no `.` or `..` parts
/// when [path] is absolute. Windows keeps a `..` part in the forms it gives.
///
/// `\\?\C:\Users\x\..\ann` is `C:\Users\ann`, and `//?/UNC/server/share` is
/// `\\server\share`. A `..` part never climbs past the drive or the share.
String normalizedWindowsPath(String path) {
  final given = _withoutPathLimitPrefix(path);
  final root = RegExp(
    r'^(?:[A-Za-z]:|[\\/]{2}[^\\/?]+[\\/]+[^\\/]+)(?=[\\/]|$)',
  ).firstMatch(given)?[0];
  if (root == null) return given;
  final parts = <String>[];
  for (final part in given.substring(root.length).split(RegExp(r'[\\/]+'))) {
    switch (part) {
      case '' || '.':
        break;
      case '..':
        if (parts.isNotEmpty) parts.removeLast();
      default:
        parts.add(part);
    }
  }
  return [root.replaceAll('/', r'\'), ...parts].join(r'\');
}

/// What [ask] gives for [path] with the `\\?\` prefix, without the prefix.
/// Past Windows' path limit of 260 characters, a path gets through only with
/// the prefix, which takes only backslashes.
String? _answerPastPathLimit(_PathForm ask, String path) {
  final answer = _answer(ask, _withPathLimitPrefix(path.replaceAll('/', r'\')));
  return answer == null ? null : _withoutPathLimitPrefix(answer);
}

/// [path] with the `\\?\` prefix: `C:\Users` is `\\?\C:\Users`, and a path
/// on a share, `\\server\share`, is `\\?\UNC\server\share`.
String _withPathLimitPrefix(String path) => path.startsWith(r'\\')
    ? '${_noPathLimit}UNC\\${path.substring(2)}'
    : '$_noPathLimit$path';

/// [path] without the `\\?\` prefix, with either slash: `\\?\C:\Users` is
/// `C:\Users`, and `\\?\UNC\server\share` is `\\server\share`. A path that
/// names its volume another way keeps the prefix.
String _withoutPathLimitPrefix(String path) {
  final share = RegExp(
    r'^[\\/]{2}\?[\\/]UNC[\\/]',
    caseSensitive: false,
  ).firstMatch(path);
  if (share != null) return '\\\\${path.substring(share.end)}';
  return path.replaceFirst(RegExp(r'^[\\/]{2}\?[\\/](?=[A-Za-z]:)'), '');
}

/// What [ask] gives for [path], or null when the call fails.
String? _answer(_PathForm ask, String path) => using((arena) {
  final given = path.toNativeUtf16(allocator: arena);
  final size = ask(given, nullptr, 0);
  if (size == 0) return null;
  final buffer = arena<Uint16>(size).cast<Utf16>();
  final length = ask(given, buffer, size);
  // A length of size or more means the answer grew between the calls.
  if (length == 0 || length >= size) return null;
  return buffer.toDartString(length: length);
});

const _noPathLimit = r'\\?\';
