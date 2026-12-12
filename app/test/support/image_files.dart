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
  /// is `color(x, y)`, as 0xRRGGBBAA, with the color profile [iccProfile]
  /// embedded if given.
  static List<int> encodePng(
    int width,
    int height,
    int Function(int x, int y) color, {
    List<int>? iccProfile,
  }) {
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
      if (iccProfile != null)
        ...chunk('iCCP', [
          ...'profile'.codeUnits,
          0, // end of the name
          0, // deflate
          ...ZLibCodec().encode(iccProfile),
        ]),
      ...chunk('IDAT', ZLibCodec().encode(rows.takeBytes())),
      ...chunk('IEND', const []),
    ];
  }

  /// An ICC color profile that is sRGB with red and green swapped: a color
  /// managed reader shows pure red in an image that has it as pure green.
  static List<int> swappedRedGreenProfile() {
    List<int> s15(double v) => _uint32((v * 65536).round() & 0xFFFFFFFF);
    List<int> xyz(double x, double y, double z) => [
      ...'XYZ '.codeUnits,
      0,
      0,
      0,
      0,
      ...s15(x),
      ...s15(y),
      ...s15(z),
    ];
    // A gamma of 1.0.
    final curve = [...'curv'.codeUnits, 0, 0, 0, 0, ..._uint32(0)];
    final description = [
      ...'desc'.codeUnits,
      0,
      0,
      0,
      0,
      ..._uint32(8),
      ...'swapped'.codeUnits,
      0,
      ...List.filled(4 + 4 + 2 + 1 + 67, 0),
    ];
    final tags = <(String, List<int>)>[
      ('desc', description),
      ('wtpt', xyz(0.9642, 1, 0.8249)),
      // sRGB's primaries, adapted to D50, with red's and green's swapped.
      ('rXYZ', xyz(0.3851, 0.7169, 0.0971)),
      ('gXYZ', xyz(0.4361, 0.2225, 0.0139)),
      ('bXYZ', xyz(0.1431, 0.0606, 0.7141)),
      ('rTRC', curve),
      ('gTRC', curve),
      ('bTRC', curve),
      ('cprt', [...'text'.codeUnits, 0, 0, 0, 0, ...'none'.codeUnits, 0]),
    ];
    final table = <int>[];
    final data = <int>[];
    final offset = 128 + 4 + 12 * tags.length;
    for (final (signature, tag) in tags) {
      final padded = [...tag, ...List.filled((4 - tag.length % 4) % 4, 0)];
      table.addAll([
        ...signature.codeUnits,
        ..._uint32(offset + data.length),
        ..._uint32(padded.length),
      ]);
      data.addAll(padded);
    }
    final body = [..._uint32(tags.length), ...table, ...data];
    final header = [
      ..._uint32(128 + body.length),
      ...'none'.codeUnits,
      2, 0x10, 0, 0, // version 2.1
      ...'mntr'.codeUnits,
      ...'RGB '.codeUnits,
      ...'XYZ '.codeUnits,
      ...List.filled(12, 0), // date
      ...'acsp'.codeUnits,
      ...'MSFT'.codeUnits,
      ...List.filled(4 + 4 + 4 + 8 + 4, 0),
      ...s15(0.9642), ...s15(1), ...s15(0.8249), // the D50 illuminant
      ...List.filled(4 + 16 + 28, 0),
    ];
    return [...header, ...body];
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
