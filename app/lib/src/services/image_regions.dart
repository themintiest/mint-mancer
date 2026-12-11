import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// The pixels of one rectangle of an image, as premultiplied 8-bit RGBA, row
/// after row: the form Flutter takes raw pixels in.
class ImageRegion {
  const ImageRegion({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.pixels,
  });

  /// Where the rectangle is in the image, in the image's pixels.
  final int left;
  final int top;
  final int width;
  final int height;

  /// `width * height * 4` bytes.
  final Uint8List pixels;

  /// Whether this region holds the whole rectangle given.
  bool covers(int left, int top, int width, int height) =>
      left >= this.left &&
      top >= this.top &&
      left + width <= this.left + this.width &&
      top + height <= this.top + this.height;
}

/// Reads one rectangle of the PNG, JPEG or WebP image at [path] without
/// decoding the rest of it into memory, so that a very large image can be
/// looked at in parts. It runs on another isolate, through the Windows
/// Imaging Component.
///
/// The rectangle must lie inside the image. Throws [ImageRegionException] if
/// the image can't be read, and [UnsupportedError] off Windows.
Future<ImageRegion> readImageRegion(
  String path, {
  required int left,
  required int top,
  required int width,
  required int height,
}) async {
  if (!Platform.isWindows) {
    throw UnsupportedError('Image regions are read only on Windows.');
  }
  final pixels = await Isolate.run(
    () => _readWithWic(path, left, top, width, height),
  );
  return ImageRegion(
    left: left,
    top: top,
    width: width,
    height: height,
    pixels: pixels.materialize().asUint8List(),
  );
}

/// An image region couldn't be read. [result] is the failing call's HRESULT.
class ImageRegionException implements Exception {
  const ImageRegionException(this.step, this.result);

  final String step;
  final int result;

  @override
  String toString() =>
      'ImageRegionException($step: 0x${(result & 0xFFFFFFFF).toRadixString(16)})';
}

// The Windows Imaging Component, through its COM interfaces. Each call below
// is a slot in an interface's table of functions; the numbers are from
// wincodec.h.

const _coinitMultithreaded = 0;
const _clsctxInprocServer = 1;
const _rpcEChangedMode = 0x80010106;
const _genericRead = 0x80000000;
const _wicDecodeMetadataCacheOnDemand = 0;

// IUnknown
const _release = 2;
// IWICImagingFactory
const _createDecoderFromFilename = 3;
const _createFormatConverter = 10;
// IWICBitmapDecoder
const _getFrame = 13;
// IWICBitmapSource
const _copyPixels = 7;
// IWICFormatConverter
const _initialize = 8;

typedef _CoInitializeExNative = Int32 Function(Pointer<Void>, Uint32);
typedef _CoInitializeEx = int Function(Pointer<Void>, int);
typedef _CoUninitializeNative = Void Function();
typedef _CoUninitialize = void Function();
typedef _CoCreateInstanceNative = Int32 Function(
  Pointer<Uint8>,
  Pointer<Void>,
  Uint32,
  Pointer<Uint8>,
  Pointer<Pointer<Void>>,
);
typedef _CoCreateInstance = int Function(
  Pointer<Uint8>,
  Pointer<Void>,
  int,
  Pointer<Uint8>,
  Pointer<Pointer<Void>>,
);
typedef _ReleaseNative = Uint32 Function(Pointer<Void>);
typedef _Release = int Function(Pointer<Void>);
typedef _CreateDecoderFromFilenameNative = Int32 Function(
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<Uint8>,
  Uint32,
  Int32,
  Pointer<Pointer<Void>>,
);
typedef _CreateDecoderFromFilename = int Function(
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<Uint8>,
  int,
  int,
  Pointer<Pointer<Void>>,
);
typedef _CreateFormatConverterNative = Int32 Function(
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _CreateFormatConverter = int Function(
  Pointer<Void>,
  Pointer<Pointer<Void>>,
);
typedef _GetFrameNative = Int32 Function(
  Pointer<Void>,
  Uint32,
  Pointer<Pointer<Void>>,
);
typedef _GetFrame = int Function(Pointer<Void>, int, Pointer<Pointer<Void>>);
typedef _InitializeNative = Int32 Function(
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Uint8>,
  Int32,
  Pointer<Void>,
  Double,
  Int32,
);
typedef _Initialize = int Function(
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Uint8>,
  int,
  Pointer<Void>,
  double,
  int,
);
typedef _CopyPixelsNative = Int32 Function(
  Pointer<Void>,
  Pointer<Int32>,
  Uint32,
  Uint32,
  Pointer<Uint8>,
);
typedef _CopyPixels = int Function(
  Pointer<Void>,
  Pointer<Int32>,
  int,
  int,
  Pointer<Uint8>,
);

/// Function [slot] of the COM object [object]'s table.
Pointer<NativeFunction<T>> _method<T extends Function>(
  Pointer<Void> object,
  int slot,
) => object.cast<Pointer<Pointer<Void>>>().value[slot].cast();

TransferableTypedData _readWithWic(
  String path,
  int left,
  int top,
  int width,
  int height,
) {
  final ole32 = DynamicLibrary.open('ole32.dll');
  final coInitializeEx = ole32
      .lookupFunction<_CoInitializeExNative, _CoInitializeEx>('CoInitializeEx');
  final coUninitialize = ole32
      .lookupFunction<_CoUninitializeNative, _CoUninitialize>('CoUninitialize');
  final coCreateInstance = ole32
      .lookupFunction<_CoCreateInstanceNative, _CoCreateInstance>(
        'CoCreateInstance',
      );

  final initialized = coInitializeEx(nullptr, _coinitMultithreaded);
  // This thread already uses another COM threading model, which WIC accepts.
  final ownsCom = initialized >= 0;
  if (!ownsCom && (initialized & 0xFFFFFFFF) != _rpcEChangedMode) {
    throw ImageRegionException('CoInitializeEx', initialized);
  }
  final objects = <Pointer<Void>>[];
  try {
    return using((arena) {
      void check(String step, int result) {
        if (result < 0) throw ImageRegionException(step, result);
      }

      Pointer<Void> created(
        String step,
        int Function(Pointer<Pointer<Void>>) call,
      ) {
        final out = arena<Pointer<Void>>();
        check(step, call(out));
        objects.add(out.value);
        return out.value;
      }

      final factory = created(
        'CoCreateInstance',
        (out) => coCreateInstance(
          _guid(arena, _clsidWicImagingFactory),
          nullptr,
          _clsctxInprocServer,
          _guid(arena, _iidWicImagingFactory),
          out,
        ),
      );
      final decoder = created(
        'CreateDecoderFromFilename',
        (out) =>
            _method<_CreateDecoderFromFilenameNative>(
              factory,
              _createDecoderFromFilename,
            ).asFunction<_CreateDecoderFromFilename>()(
              factory,
              path.toNativeUtf16(allocator: arena),
              nullptr,
              _genericRead,
              _wicDecodeMetadataCacheOnDemand,
              out,
            ),
      );
      final frame = created(
        'GetFrame',
        (out) => _method<_GetFrameNative>(
          decoder,
          _getFrame,
        ).asFunction<_GetFrame>()(decoder, 0, out),
      );
      final converter = created(
        'CreateFormatConverter',
        (out) => _method<_CreateFormatConverterNative>(
          factory,
          _createFormatConverter,
        ).asFunction<_CreateFormatConverter>()(factory, out),
      );
      check(
        'Initialize',
        _method<_InitializeNative>(
          converter,
          _initialize,
        ).asFunction<_Initialize>()(
          converter,
          frame,
          _guid(arena, _guidWicPixelFormat32bppPrgba),
          0, // WICBitmapDitherTypeNone
          nullptr,
          0,
          0, // WICBitmapPaletteTypeCustom
        ),
      );

      final rect = arena<Int32>(4);
      rect[0] = left;
      rect[1] = top;
      rect[2] = width;
      rect[3] = height;
      final stride = width * 4;
      final size = stride * height;
      final buffer = malloc<Uint8>(size);
      try {
        check(
          'CopyPixels',
          _method<_CopyPixelsNative>(
            converter,
            _copyPixels,
          ).asFunction<_CopyPixels>()(converter, rect, stride, size, buffer),
        );
        return TransferableTypedData.fromList([buffer.asTypedList(size)]);
      } finally {
        malloc.free(buffer);
      }
    });
  } finally {
    for (final object in objects.reversed) {
      _method<_ReleaseNative>(object, _release).asFunction<_Release>()(object);
    }
    if (ownsCom) coUninitialize();
  }
}

/// `CLSID_WICImagingFactory`.
const _clsidWicImagingFactory = (
  0xcacaf262,
  0x9370,
  0x4615,
  [0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a],
);

/// `IID_IWICImagingFactory`.
const _iidWicImagingFactory = (
  0xec5ec8a9,
  0xc395,
  0x4314,
  [0x9c, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70],
);

/// `GUID_WICPixelFormat32bppPRGBA`: premultiplied 8-bit RGBA.
const _guidWicPixelFormat32bppPrgba = (
  0x3cc4a650,
  0xa527,
  0x4d37,
  [0xa9, 0x16, 0x31, 0x42, 0xc7, 0xeb, 0xed, 0xba],
);

/// [guid] laid out as a Windows `GUID`, in memory from [arena].
Pointer<Uint8> _guid(Arena arena, (int, int, int, List<int>) guid) {
  final (data1, data2, data3, data4) = guid;
  final bytes = arena<Uint8>(16);
  ByteData.sublistView(bytes.asTypedList(16))
    ..setUint32(0, data1, Endian.little)
    ..setUint16(4, data2, Endian.little)
    ..setUint16(6, data3, Endian.little);
  for (var i = 0; i < 8; i++) {
    bytes[8 + i] = data4[i];
  }
  return bytes;
}
