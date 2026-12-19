/// Shared helpers for the layer tests (not a test file).
library;

import 'dart:async';
import 'dart:io' show ZLibEncoder;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

/// Encodes a solid-colour RGB PNG without any engine involvement.
Uint8List solidPng(int width, int height, int r, int g, int b) {
  final Uint8List raw = Uint8List(height * (1 + width * 3));
  int offset = 0;
  for (int y = 0; y < height; y++) {
    raw[offset++] = 0;
    for (int x = 0; x < width; x++) {
      raw[offset++] = r;
      raw[offset++] = g;
      raw[offset++] = b;
    }
  }
  return _png(width, height, raw);
}

/// Encodes a two-tone PNG so orientation and cropping mistakes are visible.
Uint8List twoTonePng(
  int width,
  int height,
  int r1,
  int g1,
  int b1,
  int r2,
  int g2,
  int b2,
) {
  final Uint8List raw = Uint8List(height * (1 + width * 3));
  int offset = 0;
  for (int y = 0; y < height; y++) {
    raw[offset++] = 0;
    for (int x = 0; x < width; x++) {
      final bool top = y < height ~/ 2;
      raw[offset++] = top ? r1 : r2;
      raw[offset++] = top ? g1 : g2;
      raw[offset++] = top ? b1 : b2;
    }
  }
  return _png(width, height, raw);
}

Uint8List _png(int width, int height, Uint8List raw) {
  final BytesBuilder out = BytesBuilder();
  out.add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  final Uint8List ihdr =
      (BytesBuilder()
            ..add(_u32(width))
            ..add(_u32(height))
            ..add(const <int>[8, 2, 0, 0, 0]))
          .toBytes();
  out.add(_chunk('IHDR', ihdr));
  out.add(_chunk('IDAT', Uint8List.fromList(ZLibEncoder().convert(raw))));
  out.add(_chunk('IEND', Uint8List(0)));
  return out.toBytes();
}

List<int> _u32(int v) => <int>[
  (v >> 24) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 8) & 0xFF,
  v & 0xFF,
];

Uint8List _chunk(String type, Uint8List data) {
  final List<int> typeBytes = type.codeUnits;
  final BytesBuilder body = BytesBuilder()
    ..add(typeBytes)
    ..add(data);
  final Uint8List bodyBytes = body.toBytes();
  final BytesBuilder chunk = BytesBuilder()
    ..add(_u32(data.length))
    ..add(bodyBytes)
    ..add(_u32(crc32(bodyBytes)));
  return chunk.toBytes();
}

int crc32(List<int> bytes) {
  int crc = 0xFFFFFFFF;
  for (final int byte in bytes) {
    crc ^= byte;
    for (int i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Collects every signal emitted through [TimelinePreviewLayer.onStats].
class StatsSink {
  TimelinePreviewStats? latest;
  final List<TimelinePreviewStats> history = <TimelinePreviewStats>[];

  void call(TimelinePreviewStats stats) {
    latest = stats;
    history.add(stats);
  }

  String describe() {
    final TimelinePreviewStats s = latest!;
    return 'calls=${s.loadsStarted} scheduled=${s.requestsScheduled} '
        'maxInFlight=${s.maxInFlight} cancellations=${s.cancellations} '
        'cacheHits=${s.cacheHits} cacheMisses=${s.cacheMisses} '
        'cacheEvictions=${s.cacheEvictions} loadErrors=${s.loadErrors} '
        'staleResultsDiscarded=${s.staleResultsDiscarded} '
        'sessionChanges=${s.sessionChanges} '
        'cacheEntries=${s.cacheEntries} cacheBytes=${s.cacheBytes} '
        'displayedTargetMs=${s.displayedTargetMs} '
        'displayedIdentity=${s.displayedIdentity}';
  }
}

/// In-memory identified source with programmable responses.
class FakeIdentifiedSource implements TimelineIdentifiedSource {
  FakeIdentifiedSource({required this.tiles, this.bytesPerTile});

  /// Maps a target to candidate identities, highest priority first.
  final List<Object> Function(Duration target) tiles;

  /// Encoded bytes per identity; null means "missing" (returns null).
  final Uint8List? Function(Object identity)? bytesPerTile;

  final List<Duration> loadCalls = <Duration>[];
  final List<TimelineCancel> tokens = <TimelineCancel>[];
  int loadIdentifiedCalls = 0;
  int loadCallsPlain = 0;
  int bytesServed = 0;

  @override
  List<Object> tileIdentitiesFor(Duration target) => tiles(target);

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async {
    loadIdentifiedCalls++;
    loadCalls.add(target);
    tokens.add(cancel);
    final List<Object> candidates = tiles(target);
    for (final Object id in candidates) {
      final Uint8List? bytes = bytesPerTile?.call(id);
      if (bytes != null) {
        bytesServed += bytes.length;
        return TimelineLoadResult(bytes: bytes, identity: id);
      }
    }
    return null;
  }

  @override
  Future<Uint8List?> load(Duration target, TimelineCancel cancel) async {
    loadCallsPlain++;
    loadCalls.add(target);
    tokens.add(cancel);
    for (final Object id in tiles(target)) {
      final Uint8List? bytes = bytesPerTile?.call(id);
      if (bytes != null) {
        bytesServed += bytes.length;
        return bytes;
      }
    }
    return null;
  }

  @override
  void dispose() {
    throw StateError('layer must never dispose the host source');
  }
}

/// Plain (non-identified) source keyed by exact target.
class FakePlainSource implements TimelineSource {
  FakePlainSource(this.onLoad);

  final Future<Uint8List?> Function(Duration target, TimelineCancel cancel)
  onLoad;
  final List<Duration> loadCalls = <Duration>[];
  final List<TimelineCancel> tokens = <TimelineCancel>[];
  int bytesServed = 0;
  bool disposed = false;

  @override
  Future<Uint8List?> load(Duration target, TimelineCancel cancel) {
    loadCalls.add(target);
    tokens.add(cancel);
    return onLoad(target, cancel);
  }

  @override
  void dispose() {
    disposed = true;
  }
}

/// Builds the standard layer harness: fixed-size box around the layer.
Widget layerHarness({
  required double width,
  required double height,
  Key? layerKey,
  required Object sessionKey,
  required Duration duration,
  required Duration? target,
  double trackInset = 12,
  double spaceAbove = 120,
  List<TimelineMark> marks = const <TimelineMark>[],
  TimelineSource? source,
  bool lowMemory = false,
  TimelineStatsListener? onStats,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned.fill(
              child: TimelinePreviewLayer(
                key: layerKey,
                sessionKey: sessionKey,
                duration: duration,
                target: target,
                trackInset: trackInset,
                spaceAbove: spaceAbove,
                marks: marks,
                source: source,
                lowMemory: lowMemory,
                onStats: onStats,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Records `painter.paint` output into a raw RGBA bitmap using dart:ui.
Future<RawBitmap?> recordPainting(CustomPainter painter, Size size) async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  painter.paint(canvas, size);
  final ui.Picture picture = recorder.endRecording();
  final ui.Image image = await picture.toImage(
    size.width.toInt(),
    size.height.toInt(),
  );
  final ByteData? data = await image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  picture.dispose();
  image.dispose();
  if (data == null) return null;
  return RawBitmap(
    size.width.toInt(),
    size.height.toInt(),
    data.buffer.asUint8List(),
  );
}

class RawBitmap {
  RawBitmap(this.width, this.height, this.rgba);

  final int width;
  final int height;
  final Uint8List rgba;

  (int, int, int, int) at(int x, int y) {
    final int i = (y * width + x) * 4;
    return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
  }
}

/// Encodes an incompressible (pseudo-random) RGB PNG of about the right size
/// so byte-budget eviction can be exercised with valid image data.
Uint8List noisePng(int width, int height, int seed) {
  final Uint8List raw = Uint8List(height * (1 + width * 3));
  int state = seed & 0x7FFFFFFF;
  int offset = 0;
  for (int y = 0; y < height; y++) {
    raw[offset++] = 0;
    for (int x = 0; x < width; x++) {
      state = (state * 1103515245 + 12345) & 0x7FFFFFFF;
      raw[offset++] = state & 0xFF;
      raw[offset++] = (state >> 8) & 0xFF;
      raw[offset++] = (state >> 16) & 0xFF;
    }
  }
  return _png(width, height, raw);
}

/// One gated identified-source call.
class GatedCall {
  GatedCall({
    required this.target,
    required this.candidates,
    required this.cancel,
  });

  final Duration target;
  final List<Object> candidates;
  final TimelineCancel cancel;
  final Completer<TimelineLoadResult?> completer =
      Completer<TimelineLoadResult?>();
  bool get settled => completer.isCompleted;
}

/// Identified source whose calls stay in flight until the test completes them.
class GatedIdentifiedSource implements TimelineIdentifiedSource {
  GatedIdentifiedSource({required this.tiles});

  final List<Object> Function(Duration target) tiles;
  final List<GatedCall> calls = <GatedCall>[];
  int active = 0;
  int maxActive = 0;
  int loadsStarted = 0;
  int loadCallsPlain = 0;
  int bytesServed = 0;
  bool hostDisposed = false;

  @override
  List<Object> tileIdentitiesFor(Duration target) => tiles(target);

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) {
    loadsStarted++;
    final GatedCall call = GatedCall(
      target: target,
      candidates: tiles(target),
      cancel: cancel,
    );
    calls.add(call);
    active++;
    if (active > maxActive) maxActive = active;
    return call.completer.future.whenComplete(() {
      active--;
    });
  }

  /// Completes [call] with a valid image for [identity] (default: first
  /// candidate) or with explicit [bytes].
  void completeCall(GatedCall call, {Uint8List? bytes, Object? identity}) {
    final Object id = identity ?? call.candidates.first;
    final Uint8List data = bytes ?? solidPng(160, 90, 40, 160, 220);
    bytesServed += data.length;
    if (!call.completer.isCompleted) {
      call.completer.complete(TimelineLoadResult(bytes: data, identity: id));
    }
  }

  void completeNull(GatedCall call) {
    if (!call.completer.isCompleted) call.completer.complete(null);
  }

  void failCall(GatedCall call, [Object? error]) {
    if (!call.completer.isCompleted) {
      call.completer.completeError(error ?? StateError('fake source failure'));
    }
  }

  @override
  Future<Uint8List?> load(Duration target, TimelineCancel cancel) async {
    loadCallsPlain++;
    return null;
  }

  @override
  void dispose() {
    hostDisposed = true;
    throw StateError('layer must never dispose the host source');
  }
}

/// One gated plain-source call.
class GatedPlainCall {
  GatedPlainCall(this.target, this.cancel);

  final Duration target;
  final TimelineCancel cancel;
  final Completer<Uint8List?> completer = Completer<Uint8List?>();
}

/// Plain source whose calls stay in flight until the test completes them.
class GatedPlainSource implements TimelineSource {
  final List<GatedPlainCall> calls = <GatedPlainCall>[];
  int active = 0;
  int maxActive = 0;
  int bytesServed = 0;
  bool hostDisposed = false;

  @override
  Future<Uint8List?> load(Duration target, TimelineCancel cancel) {
    final GatedPlainCall call = GatedPlainCall(target, cancel);
    calls.add(call);
    active++;
    if (active > maxActive) maxActive = active;
    return call.completer.future.whenComplete(() {
      active--;
    });
  }

  void completeCall(GatedPlainCall call, {Uint8List? bytes}) {
    final Uint8List data = bytes ?? solidPng(160, 90, 220, 160, 40);
    bytesServed += data.length;
    if (!call.completer.isCompleted) call.completer.complete(data);
  }

  void failCall(GatedPlainCall call, [Object? error]) {
    if (!call.completer.isCompleted) {
      call.completer.completeError(error ?? StateError('fake source failure'));
    }
  }

  @override
  void dispose() {
    hostDisposed = true;
    throw StateError('layer must never dispose the host source');
  }
}

/// Lets real dart:ui image decoding finish, then pumps the scheduled rebuilds.
Future<void> settleImages(WidgetTester tester, {int rounds = 5}) async {
  for (int i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump();
  }
}
