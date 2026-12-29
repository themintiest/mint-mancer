import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _FreeSpaceNative = Int32 Function(
  Pointer<Utf16> folder,
  Pointer<Uint64> available,
  Pointer<Uint64> total,
  Pointer<Uint64> free,
);
typedef _FreeSpace = int Function(
  Pointer<Utf16> folder,
  Pointer<Uint64> available,
  Pointer<Uint64> total,
  Pointer<Uint64> free,
);

/// The bytes this user can still write to the drive of the existing folder
/// [path], from `GetDiskFreeSpaceExW`; null when Windows doesn't say. Never
/// throws.
int? freeDiskSpace(String path) {
  if (!Platform.isWindows) return null;
  try {
    final ask = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<_FreeSpaceNative, _FreeSpace>('GetDiskFreeSpaceExW');
    return using((arena) {
      final available = arena<Uint64>();
      final folder = path.toNativeUtf16(allocator: arena);
      return ask(folder, available, nullptr, nullptr) == 0
          ? null
          : available.value;
    });
  } on ArgumentError {
    // kernel32 or the function couldn't be loaded, or memory not allocated.
    return null;
  }
}
