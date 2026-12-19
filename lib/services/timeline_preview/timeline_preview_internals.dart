/// Internal helpers shared by the built-in timeline preview services.
///
/// This library is not exported from the public barrel.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'timeline_preview_contract.dart';

/// Implemented by built-in loaders that hold releasable in-memory resources.
abstract interface class TimelinePreviewReleasable {
  void dispose();
}

bool _stopped(TimelineCancel cancel, List<TimelineCancel> extra) {
  if (cancel.cancelled) return true;
  for (final other in extra) {
    if (other.cancelled) return true;
  }
  return false;
}

/// Runs [body] with a fresh child token linked to [cancel] and [alsoCancelOn].
///
/// Settles with `null` on timeout, cancellation or any error. When the deadline
/// passes or a parent token is cancelled the child token is cancelled first so
/// cooperative providers can stop, and any late result is dropped.
Future<T?> runBoundedProvider<T>({
  required TimelineCancel cancel,
  List<TimelineCancel> alsoCancelOn = const <TimelineCancel>[],
  Set<TimelineCancel>? activeChildren,
  required Duration timeout,
  required Future<T?> Function(TimelineCancel child) body,
}) {
  if (_stopped(cancel, alsoCancelOn)) return Future<T?>.value();
  final TimelineCancelToken child = TimelineCancelToken();
  activeChildren?.add(child);
  final Completer<T?> completer = Completer<T?>();
  Timer? timer;

  void settle(T? value) {
    if (completer.isCompleted) return;
    timer?.cancel();
    activeChildren?.remove(child);
    completer.complete(value);
  }

  cancel.onCancel(() {
    child.cancel();
    settle(null);
  });
  for (final TimelineCancel other in alsoCancelOn) {
    other.onCancel(() {
      child.cancel();
      settle(null);
    });
  }
  timer = Timer(timeout, () {
    child.cancel();
    settle(null);
  });
  Future<T?>.sync(() => body(child)).then(
    (T? value) {
      settle(child.cancelled ? null : value);
    },
    onError: (Object _) {
      settle(null);
    },
  );
  return completer.future;
}

/// Reads the encoded image's pixel size after applying the same byte,
/// dimension and pixel caps as [decodeAndEncodeTimelineImage]. Returns `null`
/// for invalid or oversized data and always releases its buffer/descriptor.
Future<({int width, int height})?> probeTimelineImageSize(
  Uint8List encoded,
) async {
  if (encoded.isEmpty || encoded.length > TimelineBudget.maxImageBytes) {
    return null;
  }
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final int width = descriptor.width;
    final int height = descriptor.height;
    if (width <= 0 || height <= 0) return null;
    if (width > TimelineBudget.maxImageDimension ||
        height > TimelineBudget.maxImageDimension) {
      return null;
    }
    if (width * height > TimelineBudget.maxImagePixels) return null;
    return (width: width, height: height);
  } catch (_) {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// Decodes [encoded], optionally crops the pixel rectangle
/// (`cropX`, `cropY`, `cropWidth`, `cropHeight` all null = full image), scales
/// it down proportionally to fit [maxWidth] x [maxHeight] and encodes PNG.
///
/// Returns `null` for invalid limits, invalid bytes, oversized images or any
/// decoder error. Codec, image, descriptor, buffer and picture are released
/// in [finally] on every path.
Future<Uint8List?> decodeAndEncodeTimelineImage(
  Uint8List encoded, {
  int? cropX,
  int? cropY,
  int? cropWidth,
  int? cropHeight,
  required int maxWidth,
  required int maxHeight,
}) async {
  if (maxWidth <= 0 ||
      maxHeight <= 0 ||
      maxWidth > TimelineBudget.maxCropOutputDimension ||
      maxHeight > TimelineBudget.maxCropOutputDimension) {
    return null;
  }
  if (encoded.isEmpty || encoded.length > TimelineBudget.maxImageBytes) {
    return null;
  }
  final bool hasCrop =
      cropX != null || cropY != null || cropWidth != null || cropHeight != null;
  if (hasCrop) {
    if (cropX == null ||
        cropY == null ||
        cropWidth == null ||
        cropHeight == null) {
      return null;
    }
    if (cropX < 0 || cropY < 0 || cropWidth <= 0 || cropHeight <= 0) {
      return null;
    }
  }

  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? source;
  ui.Picture? picture;
  ui.Image? output;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final int width = descriptor.width;
    final int height = descriptor.height;
    if (width <= 0 || height <= 0) return null;
    if (width > TimelineBudget.maxImageDimension ||
        height > TimelineBudget.maxImageDimension) {
      return null;
    }
    if (width * height > TimelineBudget.maxImagePixels) return null;

    final int sx = cropX ?? 0;
    final int sy = cropY ?? 0;
    final int sw = cropWidth ?? width;
    final int sh = cropHeight ?? height;
    if (sx < 0 || sy < 0 || sw <= 0 || sh <= 0) return null;
    if (sx + sw > width || sy + sh > height) return null;

    int outW = sw;
    int outH = sh;
    if (outW > maxWidth || outH > maxHeight) {
      final double scale = math.min(
        1.0,
        math.min(maxWidth / sw, maxHeight / sh),
      );
      outW = (sw * scale).floor();
      outH = (sh * scale).floor();
      if (outW < 1) outW = 1;
      if (outH < 1) outH = 1;
      if (outW > maxWidth) outW = maxWidth;
      if (outH > maxHeight) outH = maxHeight;
      if (outW > sw) outW = sw;
      if (outH > sh) outH = sh;
    }

    codec = await descriptor.instantiateCodec();
    final ui.FrameInfo frame = await codec.getNextFrame();
    source = frame.image;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final ui.Canvas canvas = ui.Canvas(
      recorder,
      ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
    );
    final ui.Paint paint = ui.Paint()..filterQuality = ui.FilterQuality.medium;
    canvas.drawImageRect(
      source,
      ui.Rect.fromLTWH(
        sx.toDouble(),
        sy.toDouble(),
        sw.toDouble(),
        sh.toDouble(),
      ),
      ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      paint,
    );
    picture = recorder.endRecording();
    output = await picture.toImage(outW, outH);
    final ByteData? data = await output.toByteData(
      format: ui.ImageByteFormat.png,
    );
    if (data == null) return null;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } catch (_) {
    return null;
  } finally {
    output?.dispose();
    picture?.dispose();
    source?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
