/// Public contract v1 for the MisaTV 03C-B timeline preview module.
///
/// Only package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart
/// is a supported import. Every public type is re-exported from there.
library;

import 'dart:typed_data';

/// The four independent kinds of timeline marks the preview layer may draw.
enum TimelineMarkKind { bookmark, chapter, introEnd, outroStart }

/// One caller-supplied mark. Marks outside `[0, duration]` are ignored by the
/// layer; the layer never invents marks on its own.
class TimelineMark {
  const TimelineMark({required this.at, required this.kind});

  final Duration at;
  final TimelineMarkKind kind;

  @override
  bool operator ==(Object other) =>
      other is TimelineMark && other.at == at && other.kind == kind;

  @override
  int get hashCode => Object.hash(at, kind);

  @override
  String toString() =>
      'TimelineMark('
      '${at.inMicroseconds}us, '
      '${kind.name})';
}

/// Per-request cancellation handle. A token belongs to exactly one logical
/// load; callers create a fresh token for every load they start.
abstract interface class TimelineCancel {
  bool get cancelled;
  void onCancel(void Function() callback);
}

/// Default [TimelineCancel] implementation shared by the layer, the built-in
/// source and tests. Callbacks fire at most once; an exception in one callback
/// never prevents the others from running.
class TimelineCancelToken implements TimelineCancel {
  bool _cancelled = false;
  final List<void Function()> _callbacks = <void Function()>[];

  @override
  bool get cancelled => _cancelled;

  @override
  void onCancel(void Function() callback) {
    if (_cancelled) {
      try {
        callback();
      } catch (_) {
        // Cancellation is best effort and must never surface as an error.
      }
      return;
    }
    _callbacks.add(callback);
  }

  /// Cancels this token. Safe to call repeatedly.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final pending = List<void Function()>.of(_callbacks);
    _callbacks.clear();
    for (final callback in pending) {
      try {
        callback();
      } catch (_) {
        // See [onCancel].
      }
    }
  }
}

/// Loads one encoded preview image (PNG/JPEG bytes), or `null` when the
/// provider has no image for [target]. Implementations must never throw for
/// expected failures (missing file, bad data, timeout, cancellation).
typedef TimelineLoader = Future<Uint8List?> Function(
  Duration target,
  TimelineCancel cancel,
);

/// A source of encoded preview images held by the host (A).
///
/// The host owns disposal. The preview layer never calls [dispose].
abstract interface class TimelineSource {
  Future<Uint8List?> load(Duration target, TimelineCancel cancel);
  void dispose();
}

/// Result of an identified load: the encoded bytes and the stable identity of
/// the image unit (tile / chapter / cue image) that produced them.
class TimelineLoadResult {
  const TimelineLoadResult({required this.bytes, required this.identity});

  final Uint8List bytes;
  final Object identity;
}

/// Optional capability implemented by the built-in source. It lets the layer
/// coalesce and cache by real image unit instead of by raw timestamp, and it
/// is what keeps unknown-precision providers from being bucketed coarsely.
///
/// Sources that only implement [TimelineSource] are keyed by exact target.
abstract interface class TimelineIdentifiedSource implements TimelineSource {
  /// Candidate cache identities covering [target], highest priority first.
  /// Never throws; returns an empty list when nothing is known.
  List<Object> tileIdentitiesFor(Duration target);

  /// Like [TimelineSource.load] but reports the identity of the produced
  /// unit. The identity must be one of the values [tileIdentitiesFor]
  /// returned for the same target. Expected failures return `null`.
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  );
}

/// A caller-supplied chapter-cover mapping. `[start, end)` must be non-empty
/// and [bytes] non-empty encoded image data; invalid entries are ignored.
class TimelineChapterImage {
  const TimelineChapterImage({
    required this.start,
    required this.end,
    required this.bytes,
  });

  final Duration start;
  final Duration end;
  final Uint8List bytes;
}

/// Optional capability of a loader that knows its real image-unit boundaries
/// (a trickplay tile, a chapter cover, a VTT cue). The composite source uses
/// it to coalesce and cache by unit instead of by raw timestamp. Plain
/// [TimelineLoader] functions have unknown precision and are keyed by exact
/// target only.
///
/// The `call` method mirrors [TimelineLoader] so a unit loader can be passed
/// directly wherever a [TimelineLoader] is expected.
abstract interface class TimelineUnitLoader {
  /// Cache identities covering [target], highest priority first. Never throws;
  /// returns an empty list when no unit is known.
  List<Object> tileIdentitiesFor(Duration target);

  /// Loads and reports the identity of the produced unit. The identity equals
  /// one of the values [tileIdentitiesFor] returned for the same target.
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  );

  /// [TimelineLoader]-compatible entry point; delegates to
  /// [loadIdentified] and returns the encoded bytes or `null`.
  Future<Uint8List?> call(Duration target, TimelineCancel cancel);
}

/// Fixed tunables and safety caps of interface v1. Exposed so hosts, tests and
/// the acceptance report can reason about the module without guessing.
abstract final class TimelineBudget {
  // --- Layer scheduling -------------------------------------------------
  /// Quiet period after the last target change before an image fetch starts.
  static const Duration debounce = Duration(milliseconds: 80);

  /// Maximum number of started-but-unsettled source loads.
  static const int maxConcurrentLoads = 2;

  /// Hard deadline for one source load as seen by the layer.
  static const Duration loadTimeout = Duration(milliseconds: 5000);

  /// Per-provider deadline applied inside the built-in source.
  static const Duration providerTimeout = Duration(milliseconds: 1500);

  // --- Encoded cache (normal) -------------------------------------------
  static const int maxCacheEntries = 24;
  static const int maxCacheBytes = 3 * 1024 * 1024;
  static const int maxDecodeWidth = 320;
  static const int maxDecodeHeight = 180;

  // --- Encoded cache (low memory) ---------------------------------------
  static const int lowMemoryMaxCacheEntries = 6;
  static const int lowMemoryMaxCacheBytes = 512 * 1024;
  static const int lowMemoryMaxDecodeWidth = 160;
  static const int lowMemoryMaxDecodeHeight = 90;

  // --- Input limits ------------------------------------------------------
  static const int maxIndexBytes = 512 * 1024;
  static const int maxIndexCues = 2000;
  static const int maxImageBytes = 4 * 1024 * 1024;
  static const int maxImageDimension = 4096;
  static const int maxImagePixels = 12 * 1024 * 1024;
  static const int maxCropOutputDimension = 640;
  static const int maxTileCount = 4096;
  static const int maxTilesPerAxis = 64;
  static const int maxMarks = 512;
}

/// Observable counters for one [TimelinePreviewLayer] instance. Everything
/// here is measured inside this module; bytes are encoded image bytes read or
/// stored, not decoded pixel memory.
class TimelinePreviewStats {
  const TimelinePreviewStats({
    required this.sessionChanges,
    required this.requestsScheduled,
    required this.loadsStarted,
    required this.maxInFlight,
    required this.cancellations,
    required this.staleResultsDiscarded,
    required this.cacheHits,
    required this.cacheMisses,
    required this.cacheEvictions,
    required this.cacheEntries,
    required this.cacheBytes,
    required this.loadErrors,
    required this.displayedTargetMs,
    required this.displayedIdentity,
  });

  final int sessionChanges;
  final int requestsScheduled;
  final int loadsStarted;
  final int maxInFlight;
  final int cancellations;
  final int staleResultsDiscarded;
  final int cacheHits;
  final int cacheMisses;
  final int cacheEvictions;
  final int cacheEntries;
  final int cacheBytes;
  final int loadErrors;
  final int? displayedTargetMs;
  final Object? displayedIdentity;
}

typedef TimelineStatsListener = void Function(TimelinePreviewStats stats);

/// Formats [target] for the preview badge.
///
/// Durations of at least one hour render `H:MM:SS`; shorter durations render
/// `M:SS` (minutes unpadded, seconds zero padded). [target] is clamped to
/// `[0, duration]`. Milliseconds are floored, never rounded up.
String formatTimelineTime(Duration target, {required Duration duration}) {
  var ms = target.inMilliseconds;
  if (ms < 0) ms = 0;
  if (duration > Duration.zero && ms > duration.inMilliseconds) {
    ms = duration.inMilliseconds;
  }
  final totalSeconds = ms ~/ 1000;
  String two(int v) => v < 10 ? '0$v' : '$v';
  final seconds = totalSeconds % 60;
  if (duration >= const Duration(hours: 1)) {
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds ~/ 60) % 60;
    return '$hours:${two(minutes)}:${two(seconds)}';
  }
  return '${totalSeconds ~/ 60}:${two(seconds)}';
}
