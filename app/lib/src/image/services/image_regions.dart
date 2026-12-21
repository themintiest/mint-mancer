import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

part 'wic_bindings.dart';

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
/// An image with an embedded color profile is converted to sRGB, as Flutter
/// shows it, so the rectangle matches the same image drawn by Flutter.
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
      Pointer<Void> make(int slot, String step) => created(
        step,
        (out) => _method<_CreateFormatConverterNative>(
          factory,
          slot,
        ).asFunction<_CreateFormatConverter>()(factory, out),
      );

      /// [frame] converted from its embedded color profile to sRGB, or
      /// [frame] itself when it has no profile, or WIC can't convert it: as
      /// Flutter treats it.
      Pointer<Void> inSrgb() {
        final count = arena<Uint32>();
        final getColorContexts = _method<_GetColorContextsNative>(
          frame,
          _getColorContexts,
        ).asFunction<_GetColorContexts>();
        if (getColorContexts(frame, 0, nullptr, count) < 0 ||
            count.value == 0) {
          return frame;
        }
        final contexts = arena<Pointer<Void>>(count.value);
        for (var i = 0; i < count.value; i++) {
          contexts[i] = make(_createColorContext, 'CreateColorContext');
        }
        if (getColorContexts(frame, count.value, contexts, count) < 0) {
          return frame;
        }
        // Flutter reads only embedded ICC profiles, not EXIF's color space,
        // which an image can carry as well, in either order.
        final type = arena<Int32>();
        Pointer<Void>? profile;
        for (var i = 0; i < count.value && profile == null; i++) {
          final context = contexts[i];
          final getType = _method<_GetTypeNative>(
            context,
            _getType,
          ).asFunction<_GetType>();
          if (getType(context, type) >= 0 &&
              type.value == _wicColorContextProfile) {
            profile = context;
          }
        }
        if (profile == null) return frame;
        final srgb = make(_createColorContext, 'CreateColorContext');
        check(
          'InitializeFromExifColorSpace',
          _method<_InitializeFromExifColorSpaceNative>(
            srgb,
            _initializeFromExifColorSpace,
          ).asFunction<_InitializeFromExifColorSpace>()(srgb, _exifSrgb),
        );
        final transform = make(
          _createColorTransformer,
          'CreateColorTransformer',
        );
        final initialized =
            _method<_InitializeTransformNative>(
              transform,
              _initialize,
            ).asFunction<_InitializeTransform>()(
              transform,
              frame,
              profile,
              srgb,
              _guid(arena, _guidWicPixelFormat32bppBgra),
            );
        return initialized < 0 ? frame : transform;
      }

      final source = inSrgb();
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
          source,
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
