/// Bounded image decoding for the timeline preview layer.
///
/// Uses only dart:ui and never touches the global image cache.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Decodes [bytes] so that the result fits inside [maxWidth] x [maxHeight],
/// preserving the aspect ratio. Returns null for any invalid input or decode
/// failure. A successful caller owns the returned [ui.Image].
Future<ui.Image?> decodeTimelinePreview(
  Uint8List bytes, {
  required int maxWidth,
  required int maxHeight,
}) async {
  if (bytes.isEmpty || maxWidth <= 0 || maxHeight <= 0) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? decoded;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final int sourceWidth = descriptor.width;
    final int sourceHeight = descriptor.height;
    if (sourceWidth <= 0 || sourceHeight <= 0) return null;
    if (sourceWidth > 65535 || sourceHeight > 65535) return null;
    double scale = 1.0;
    if (sourceWidth > maxWidth || sourceHeight > maxHeight) {
      scale = math.min(maxWidth / sourceWidth, maxHeight / sourceHeight);
    }
    final int targetWidth = math.max(1, (sourceWidth * scale).round());
    final int targetHeight = math.max(1, (sourceHeight * scale).round());
    codec = await descriptor.instantiateCodec(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    final ui.FrameInfo frame = await codec.getNextFrame();
    decoded = frame.image;
    return decoded;
  } catch (_) {
    decoded?.dispose();
    return null;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
