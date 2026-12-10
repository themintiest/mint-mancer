import 'dart:io';
import 'dart:typed_data';

/// An image file format the App takes.
enum ImageFormat {
  png('png'),
  jpeg('jpg'),
  webp('webp');

  const ImageFormat(this.extension);

  /// The file extension for an output in this format.
  final String extension;
}

/// What the App knows about an image file before any Job runs: its format,
/// and its size as displayed, after its EXIF orientation is applied.
class ImageFacts {
  const ImageFacts({
    required this.format,
    required this.width,
    required this.height,
  });

  final ImageFormat format;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) =>
      other is ImageFacts &&
      other.format == format &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(format, width, height);
}

/// Reads the format and size of the PNG, JPEG or WebP image at [path] from its
/// header, without decoding the image. Returns null when the file can't be
/// read or isn't one of those formats.
///
/// It reads only the few bytes it needs, synchronously.
ImageFacts? readImageFacts(String path) {
  RandomAccessFile? file;
  try {
    file = File(path).openSync();
    final reader = _Reader(file);
    final start = reader.bytesAt(0, 12);
    if (start == null) return null;
    if (_startsWith(start, const [0x89, 0x50, 0x4E, 0x47])) {
      return _png(reader);
    }
    if (_startsWith(start, const [0xFF, 0xD8])) return _jpeg(reader);
    if (_ascii(start, 0, 4) == 'RIFF' && _ascii(start, 8, 4) == 'WEBP') {
      return _webp(reader);
    }
    return null;
  } on FileSystemException {
    return null;
  } finally {
    file?.closeSync();
  }
}

ImageFacts? _png(_Reader reader) {
  // Signature (8), IHDR length (4), "IHDR" (4), width (4), height (4).
  final header = reader.bytesAt(8, 16);
  if (header == null || _ascii(header, 4, 4) != 'IHDR') return null;
  final data = ByteData.sublistView(header);
  return _facts(ImageFormat.png, data.getUint32(8), data.getUint32(12));
}

ImageFacts? _jpeg(_Reader reader) {
  var at = 2;
  var swapSides = false;
  while (true) {
    final marker = reader.bytesAt(at, 4);
    if (marker == null || marker[0] != 0xFF) return null;
    final type = marker[1];
    if (type == 0xFF) {
      // A fill byte before the marker.
      at += 1;
      continue;
    }
    if (type == 0xD8 || type == 0x01 || (type >= 0xD0 && type <= 0xD7)) {
      at += 2; // A marker with no segment.
      continue;
    }
    if (type == 0xD9 || type == 0xDA) return null; // No frame header.
    final length = (marker[2] << 8) | marker[3];
    if (length < 2) return null;
    if (type == 0xE1) {
      final exif = reader.bytesAt(at + 4, length - 2);
      if (exif != null && _exifSwapsSides(exif)) swapSides = true;
    }
    // A start-of-frame marker: SOF0 to SOF15, except DHT, JPG and DAC.
    if (type >= 0xC0 && type <= 0xCF && !{0xC4, 0xC8, 0xCC}.contains(type)) {
      final frame = reader.bytesAt(at + 5, 4);
      if (frame == null) return null;
      final height = (frame[0] << 8) | frame[1];
      final width = (frame[2] << 8) | frame[3];
      return swapSides
          ? _facts(ImageFormat.jpeg, height, width)
          : _facts(ImageFormat.jpeg, width, height);
    }
    at += 2 + length;
  }
}

/// Whether an APP1 segment's EXIF orientation (5 to 8) turns the image a
/// quarter turn, so that its displayed width is its stored height.
bool _exifSwapsSides(Uint8List segment) {
  if (segment.length < 14 || _ascii(segment, 0, 6) != 'Exif\u0000\u0000') {
    return false;
  }
  final tiff = ByteData.sublistView(segment, 6);
  final Endian endian;
  switch (_ascii(segment, 6, 2)) {
    case 'II':
      endian = Endian.little;
    case 'MM':
      endian = Endian.big;
    default:
      return false;
  }
  final ifd = tiff.getUint32(4, endian);
  if (ifd + 2 > tiff.lengthInBytes) return false;
  final entries = tiff.getUint16(ifd, endian);
  for (var i = 0; i < entries; i++) {
    final entry = ifd + 2 + i * 12;
    if (entry + 12 > tiff.lengthInBytes) return false;
    if (tiff.getUint16(entry, endian) == 0x0112) {
      final orientation = tiff.getUint16(entry + 8, endian);
      return orientation >= 5 && orientation <= 8;
    }
  }
  return false;
}

ImageFacts? _webp(_Reader reader) {
  // The first chunk: its type (4 bytes) and size (4), then its data from
  // byte 20 of the file.
  final type = reader.bytesAt(12, 4);
  if (type == null) return null;
  switch (_ascii(type, 0, 4)) {
    case 'VP8 ':
      // Frame tag (3), start code 9D 01 2A, then 14-bit width and height.
      final frame = reader.bytesAt(20, 10);
      if (frame == null ||
          frame[3] != 0x9D ||
          frame[4] != 0x01 ||
          frame[5] != 0x2A) {
        return null;
      }
      final data = ByteData.sublistView(frame);
      return _facts(
        ImageFormat.webp,
        data.getUint16(6, Endian.little) & 0x3FFF,
        data.getUint16(8, Endian.little) & 0x3FFF,
      );
    case 'VP8L':
      // Signature 0x2F, then 14-bit width - 1 and height - 1.
      final header = reader.bytesAt(20, 5);
      if (header == null || header[0] != 0x2F) return null;
      final bits = ByteData.sublistView(header).getUint32(1, Endian.little);
      return _facts(
        ImageFormat.webp,
        (bits & 0x3FFF) + 1,
        ((bits >> 14) & 0x3FFF) + 1,
      );
    case 'VP8X':
      // Flags (4), then 24-bit canvas width - 1 and height - 1.
      final header = reader.bytesAt(20, 10);
      if (header == null) return null;
      int uint24(int at) =>
          header[at] | (header[at + 1] << 8) | (header[at + 2] << 16);
      return _facts(ImageFormat.webp, uint24(4) + 1, uint24(7) + 1);
    default:
      return null;
  }
}

ImageFacts? _facts(ImageFormat format, int width, int height) =>
    width > 0 && height > 0
    ? ImageFacts(format: format, width: width, height: height)
    : null;

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

String _ascii(Uint8List bytes, int start, int length) =>
    String.fromCharCodes(bytes, start, start + length);

/// Reads byte ranges of an open file.
class _Reader {
  _Reader(this._file);

  final RandomAccessFile _file;

  /// The [length] bytes at [offset], or null if the file ends first.
  Uint8List? bytesAt(int offset, int length) {
    _file.setPositionSync(offset);
    final bytes = _file.readSync(length);
    return bytes.length == length ? bytes : null;
  }
}
