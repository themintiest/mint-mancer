part of 'image_regions.dart';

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
const _createColorContext = 15;
const _createColorTransformer = 16;
// IWICBitmapDecoder
const _getFrame = 13;
// IWICBitmapSource
const _copyPixels = 7;
// IWICBitmapFrameDecode
const _getColorContexts = 9;
// IWICFormatConverter and IWICColorTransform
const _initialize = 8;
// IWICColorContext
const _initializeFromExifColorSpace = 5;
const _getType = 6;

/// `WICColorContextProfile`: a context read from an embedded ICC profile.
const _wicColorContextProfile = 1;

/// The EXIF color space value for sRGB.
const _exifSrgb = 1;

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
typedef _GetColorContextsNative = Int32 Function(
  Pointer<Void>,
  Uint32,
  Pointer<Pointer<Void>>,
  Pointer<Uint32>,
);
typedef _GetColorContexts = int Function(
  Pointer<Void>,
  int,
  Pointer<Pointer<Void>>,
  Pointer<Uint32>,
);
typedef _GetTypeNative = Int32 Function(Pointer<Void>, Pointer<Int32>);
typedef _GetType = int Function(Pointer<Void>, Pointer<Int32>);
typedef _InitializeFromExifColorSpaceNative = Int32 Function(
  Pointer<Void>,
  Uint32,
);
typedef _InitializeFromExifColorSpace = int Function(Pointer<Void>, int);
typedef _InitializeTransformNative = Int32 Function(
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Uint8>,
);
typedef _InitializeTransform = int Function(
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Uint8>,
);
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

/// `GUID_WICPixelFormat32bppBGRA`: 8-bit BGRA, which every color transform
/// can write.
const _guidWicPixelFormat32bppBgra = (
  0x6fddc324,
  0x4e03,
  0x4bfe,
  [0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x0f],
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
