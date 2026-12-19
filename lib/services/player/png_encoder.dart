// 纯 Dart PNG 编码（RGBA 8-bit，无压缩 stored deflate），桌面/移动/Web 均可编译。
// 仅用于视频帧截图：不依赖第三方图像包，也不把原生像素当 PNG 直接落盘。
import 'dart:typed_data';

Uint8List encodeRgbaPng(Uint8List rgba, int width, int height) {
  if (width <= 0 || height <= 0) {
    throw ArgumentError('invalid png size');
  }
  final expected = width * height * 4;
  if (rgba.length < expected) {
    throw ArgumentError('rgba buffer too small');
  }
  final stride = width * 4;
  final raw = Uint8List((stride + 1) * height);
  for (var y = 0; y < height; y++) {
    final dst = y * (stride + 1);
    raw[dst] = 0; // filter: None
    raw.setRange(dst + 1, dst + 1 + stride, rgba, y * stride);
  }
  final zlib = <int>[0x78, 0x01];
  const maxBlock = 65535;
  for (var offset = 0; offset < raw.length; offset += maxBlock) {
    final end = offset + maxBlock < raw.length ? offset + maxBlock : raw.length;
    final len = end - offset;
    final isLast = end >= raw.length;
    zlib.add(isLast ? 0x01 : 0x00);
    zlib
      ..add(len & 0xff)
      ..add((len >> 8) & 0xff)
      ..add((~len) & 0xff)
      ..add((~len >> 8) & 0xff);
    zlib.addAll(raw.sublist(offset, end));
  }
  final adler = _adler32(raw);
  zlib
    ..add((adler >> 24) & 0xff)
    ..add((adler >> 16) & 0xff)
    ..add((adler >> 8) & 0xff)
    ..add(adler & 0xff);

  final out = BytesBuilder(copy: false);
  out.add(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // color type RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _addChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _addChunk(out, 'IDAT', Uint8List.fromList(zlib));
  _addChunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

void _addChunk(BytesBuilder out, String type, Uint8List data) {
  final length = ByteData(4)..setUint32(0, data.length);
  out.add(length.buffer.asUint8List());
  final typeBytes = type.codeUnits;
  out.add(typeBytes);
  out.add(data);
  var crc = _crc32Update(0xffffffff, typeBytes);
  crc = _crc32Update(crc, data) ^ 0xffffffff;
  final crcData = ByteData(4)..setUint32(0, crc);
  out.add(crcData.buffer.asUint8List());
}

int _adler32(Uint8List data) {
  var a = 1;
  var b = 0;
  for (final byte in data) {
    a = (a + byte) % 65521;
    b = (b + a) % 65521;
  }
  return ((b << 16) | a) & 0xffffffff;
}

List<int>? _crcTable;
int _crc32Update(int crc, List<int> data) {
  final table = _crcTable ??= List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xedb88320 ^ (c >> 1)) : (c >> 1);
    }
    return c;
  });
  var c = crc;
  for (final byte in data) {
    c = table[(c ^ byte) & 0xff] ^ (c >> 8);
  }
  return c;
}
