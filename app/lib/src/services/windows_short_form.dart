import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _GetShortPathNameNative = Uint32 Function(
  Pointer<Utf16> longPath,
  Pointer<Utf16> shortPath,
  Uint32 length,
);
typedef _GetShortPathName = int Function(
  Pointer<Utf16> longPath,
  Pointer<Utf16> shortPath,
  int length,
);

/// The short form (8.3 names) Windows gives [path], such as
/// `C:\Users\JOHNDO~1` for `C:\Users\John Doe`, from `GetShortPathNameW`.
///
/// Null when Windows gives none: when [path] doesn't exist, when its volume
/// has 8.3 names turned off, when no part of it is long, or when the call
/// fails. Never throws.
String? windowsShortForm(String path) {
  if (!Platform.isWindows) return null;
  try {
    final getShortPathName = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<_GetShortPathNameNative, _GetShortPathName>(
          'GetShortPathNameW',
        );
    return using((arena) {
      final longForm = path.toNativeUtf16(allocator: arena);
      final size = getShortPathName(longForm, nullptr, 0);
      if (size == 0) return null;
      final buffer = arena<Uint16>(size).cast<Utf16>();
      final length = getShortPathName(longForm, buffer, size);
      // A length of size or more means the short form grew between the calls.
      if (length == 0 || length >= size) return null;
      final shortForm = buffer.toDartString(length: length);
      return shortForm == path ? null : shortForm;
    });
  } on ArgumentError {
    // kernel32 or the function couldn't be loaded, or memory not allocated.
    return null;
  }
}
