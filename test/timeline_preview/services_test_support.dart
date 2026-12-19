import 'dart:typed_data';
import 'dart:ui' as ui;

/// Draws [draw] into a fresh picture and returns encoded PNG bytes.
Future<Uint8List> encodeTestPng(
  int width,
  int height,
  void Function(ui.Canvas canvas) draw,
) async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final ui.Canvas canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  draw(canvas);
  final ui.Picture picture = recorder.endRecording();
  try {
    final ui.Image image = await picture.toImage(width, height);
    try {
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (data == null) throw StateError('PNG encoding failed');
      return Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

/// A solid-colour PNG of the given size.
Future<Uint8List> solidPng(int width, int height, ui.Color color) {
  return encodeTestPng(width, height, (ui.Canvas canvas) {
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = color,
    );
  });
}

/// Decoded RGBA pixels of a PNG.
class DecodedPixels {
  DecodedPixels(this.width, this.height, this.rgba);

  final int width;
  final int height;
  final Uint8List rgba;

  (int, int, int, int) pixel(int x, int y) {
    final int offset = (y * width + x) * 4;
    return (rgba[offset], rgba[offset + 1], rgba[offset + 2], rgba[offset + 3]);
  }
}

/// Really decodes [bytes] into RGBA pixels.
Future<DecodedPixels> decodePng(Uint8List bytes) async {
  final ui.Codec codec = await ui.instantiateImageCodec(bytes);
  try {
    final ui.FrameInfo frame = await codec.getNextFrame();
    final ui.Image image = frame.image;
    try {
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null) throw StateError('RGBA decoding failed');
      return DecodedPixels(
        image.width,
        image.height,
        Uint8List.fromList(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        ),
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

/// Red, green, blue, yellow, magenta and cyan as opaque ui.Colors.
const ui.Color kRed = ui.Color(0xFFFF0000);
const ui.Color kGreen = ui.Color(0xFF00FF00);
const ui.Color kBlue = ui.Color(0xFF0000FF);
const ui.Color kYellow = ui.Color(0xFFFFFF00);
const ui.Color kMagenta = ui.Color(0xFFFF00FF);
const ui.Color kCyan = ui.Color(0xFF00FFFF);
