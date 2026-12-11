import 'dart:io';
import 'dart:typed_data';

/// Writes image files that carry only what the App reads before a Job: the
/// header with the format and size. They hold no pixels, so their size can be
/// anything without making the test slow.
class ImageFiles {
  ImageFiles(this.folder);

  final Directory folder;

  /// A PNG of [width] × [height] px.
  String png(String name, int width, int height) => _write(name, [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // signature
    0, 0, 0, 13, ...'IHDR'.codeUnits, // IHDR chunk
    ..._uint32(width), ..._uint32(height),
    8, 6, 0, 0, 0, // 8-bit RGBA
    0, 0, 0, 0, // CRC, which the App doesn't check
  ]);

  /// A JPEG stored as [width] × [height] px, with an EXIF [orientation] tag
  /// when given (6 means it is displayed turned a quarter clockwise).
  String jpeg(String name, int width, int height, {int? orientation}) {
    final exif = orientation == null
        ? const <int>[]
        : [
            ...'Exif'.codeUnits, 0, 0,
            ...'MM'.codeUnits, 0, 42, 0, 0, 0, 8, // TIFF header, big-endian
            0, 1, // one IFD entry
            0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0, // Orientation
            0, 0, 0, 0, // no next IFD
          ];
    return _write(name, [
      0xFF, 0xD8, // start of image
      if (exif.isNotEmpty) ...[
        0xFF,
        0xE1,
        ..._uint16(exif.length + 2),
        ...exif,
      ],
      0xFF, 0xDB, 0, 4, 0, 0, // a quantization table segment, to skip
      0xFF, 0xC0, 0, 17, 8, // baseline frame header, 8-bit
      ..._uint16(height), ..._uint16(width),
      3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1, // three components
      0xFF, 0xD9, // end of image
    ]);
  }

  /// A lossless WebP of [width] × [height] px.
  String webp(String name, int width, int height) {
    final bits = (width - 1) | ((height - 1) << 14);
    return _write(name, [
      ...'RIFF'.codeUnits,
      0,
      0,
      0,
      0,
      ...'WEBP'.codeUnits,
      ...'VP8L'.codeUnits,
      5,
      0,
      0,
      0,
      0x2F,
      bits & 0xFF,
      (bits >> 8) & 0xFF,
      (bits >> 16) & 0xFF,
      (bits >> 24) & 0xFF,
    ]);
  }

  /// A real PNG of [width] × [height] px, written as [name], whose pixel at
  /// (x, y) is `color(x, y)`, as 0xRRGGBBAA.
  String realPng(
    String name,
    int width,
    int height,
    int Function(int x, int y) color,
  ) => _write(name, encodePng(width, height, color));

  /// The bytes of a real PNG of [width] × [height] px, whose pixel at (x, y)
  /// is `color(x, y)`, as 0xRRGGBBAA.
  static List<int> encodePng(
    int width,
    int height,
    int Function(int x, int y) color,
  ) {
    final rows = BytesBuilder();
    for (var y = 0; y < height; y++) {
      rows.addByte(0); // no filter
      for (var x = 0; x < width; x++) {
        final c = color(x, y);
        rows.add([
          (c >> 24) & 0xFF,
          (c >> 16) & 0xFF,
          (c >> 8) & 0xFF,
          c & 0xFF,
        ]);
      }
    }
    List<int> chunk(String type, List<int> data) {
      final typed = [...type.codeUnits, ...data];
      return [..._uint32(data.length), ...typed, ..._uint32(_crc32(typed))];
    }

    return [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // signature
      ...chunk('IHDR', [..._uint32(width), ..._uint32(height), 8, 6, 0, 0, 0]),
      ...chunk('IDAT', ZLibCodec().encode(rows.takeBytes())),
      ...chunk('IEND', const []),
    ];
  }

  static int _crc32(List<int> bytes) {
    var crc = 0xFFFFFFFF;
    for (final byte in bytes) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
      }
    }
    return crc ^ 0xFFFFFFFF;
  }

  /// A file that isn't an image.
  String text(String name) => _write(name, 'not an image'.codeUnits);

  String _write(String name, List<int> bytes) {
    final file = File('${folder.path}${Platform.pathSeparator}$name')
      ..writeAsBytesSync(Uint8List.fromList(bytes));
    return file.path;
  }

  static List<int> _uint32(int value) => [
    (value >> 24) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 8) & 0xFF,
    value & 0xFF,
  ];

  static List<int> _uint16(int value) => [(value >> 8) & 0xFF, value & 0xFF];
}
