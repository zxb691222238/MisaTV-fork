/// Server-side Trickplay: pure tile mapping plus a reusable crop/loader.
///
/// The mapping is deterministic and side-effect free so it can be unit tested
/// without any image decoding. All public signatures in this file are part of
/// interface v1 and must stay source compatible once frozen.
library;

import 'dart:async';
import 'dart:typed_data';

import 'timeline_preview_contract.dart';
import 'timeline_preview_internals.dart';

/// Integer pixel rectangle inside a sprite sheet, `x/y` from the top-left.
class TimelinePixelRect {
  const TimelinePixelRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int x;
  final int y;
  final int width;
  final int height;

  int get right => x + width;
  int get bottom => y + height;
  bool get isEmpty => width <= 0 || height <= 0;

  @override
  bool operator ==(Object other) =>
      other is TimelinePixelRect &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'TimelinePixelRect($x,$y,${width}x$height)';
}

/// One logical trickplay tile: a time span plus its sheet position.
class TrickplayTile {
  const TrickplayTile({
    required this.index,
    required this.sheet,
    required this.column,
    required this.row,
    required this.start,
    required this.end,
  });

  /// Zero-based tile ordinal across the whole video.
  final int index;

  /// Zero-based sheet (sprite image) ordinal.
  final int sheet;

  /// Column and row inside [sheet].
  final int column;
  final int row;

  /// Half-open coverage of this tile: `[start, end)`.
  final Duration start;
  final Duration end;

  /// Stable cache identity used by the preview layer.
  Object get identity => 'trickplay:$index';

  @override
  String toString() => 'TrickplayTile($index, sheet $sheet, c$column r$row)';
}

/// Validated trickplay metadata. Construction clamps nothing silently:
/// invalid values throw [ArgumentError], so callers can catch once at setup.
///
/// A sheet holds `columns * rows` tiles; a trailing partial sheet is legal and
/// simply holds fewer valid tiles ([tilesPerSheet] is still the full grid).
class TrickplayMetadata {
  TrickplayMetadata({
    required this.tileWidth,
    required this.tileHeight,
    required this.columns,
    required this.rows,
    required this.interval,
    required this.tileCount,
    required this.imageWidth,
    required this.imageHeight,
  }) {
    void require(bool ok, String name, String rule) {
      if (!ok) {
        throw ArgumentError.value(
          null,
          name,
          'invalid trickplay metadata: $rule',
        );
      }
    }

    require(tileWidth > 0, 'tileWidth', 'must be > 0');
    require(tileHeight > 0, 'tileHeight', 'must be > 0');
    require(columns > 0, 'columns', 'must be > 0');
    require(rows > 0, 'rows', 'must be > 0');
    require(interval > Duration.zero, 'interval', 'must be > 0');
    require(tileCount >= 0, 'tileCount', 'must be >= 0');
    require(imageWidth > 0, 'imageWidth', 'must be > 0');
    require(imageHeight > 0, 'imageHeight', 'must be > 0');
    require(
      columns <= TimelineBudget.maxTilesPerAxis,
      'columns',
      'must be <= ${TimelineBudget.maxTilesPerAxis}',
    );
    require(
      rows <= TimelineBudget.maxTilesPerAxis,
      'rows',
      'must be <= ${TimelineBudget.maxTilesPerAxis}',
    );
    require(
      tileCount <= TimelineBudget.maxTileCount,
      'tileCount',
      'must be <= ${TimelineBudget.maxTileCount}',
    );
    require(
      imageWidth <= TimelineBudget.maxImageDimension,
      'imageWidth',
      'must be <= ${TimelineBudget.maxImageDimension}',
    );
    require(
      imageHeight <= TimelineBudget.maxImageDimension,
      'imageHeight',
      'must be <= ${TimelineBudget.maxImageDimension}',
    );
    require(
      imageWidth * imageHeight <= TimelineBudget.maxImagePixels,
      'imagePixels',
      'width * height must be <= ${TimelineBudget.maxImagePixels}',
    );
    require(
      tileWidth * columns <= imageWidth,
      'tileWidth',
      'tileWidth * columns must fit in imageWidth',
    );
    require(
      tileHeight * rows <= imageHeight,
      'tileHeight',
      'tileHeight * rows must fit in imageHeight',
    );
  }

  /// Size of one tile in pixels.
  final int tileWidth;
  final int tileHeight;

  /// Full grid of one sprite sheet.
  final int columns;
  final int rows;

  /// Time distance between the starts of two consecutive tiles.
  final Duration interval;

  /// Number of valid tiles; the last sheet may be partially filled.
  final int tileCount;

  /// Pixel size of a full sheet image.
  final int imageWidth;
  final int imageHeight;

  int get tilesPerSheet => columns * rows;
  int get sheetCount => (tileCount + tilesPerSheet - 1) ~/ tilesPerSheet;
}

/// Pure mapping from a target time to the tile that covers it.
class TrickplayTileMapper {
  const TrickplayTileMapper(this.metadata);

  final TrickplayMetadata metadata;

  /// Tile covering [target], or `null` when out of range or invalid.
  ///
  /// Contract:
  /// * `target < 0`, `duration <= 0` or `interval <= 0` -> `null`.
  /// * `target >= duration` -> the target is clamped to `duration`. Because
  ///   tiles cover the half-open interval `[start, end)`, an exact multiple of
  ///   `interval` means the next tile starts there; a target at or past
  ///   `duration` therefore resolves to the tile containing the last positive
  ///   instant before `duration` (index `duration ~/ interval - 1` when
  ///   `duration` is an exact multiple). If `duration` is not a multiple, the
  ///   index is `duration ~/ interval`.
  /// * Interior targets use exact microsecond arithmetic:
  ///   `index = target.inMicroseconds ~/ interval.inMicroseconds`.
  /// * `index >= tileCount` -> `null` (tiles never extend past metadata).
  TrickplayTile? tileAt(Duration target, {required Duration duration}) {
    final int? index = _indexAt(target, duration);
    if (index == null) return null;
    final TrickplayMetadata m = metadata;
    final int intervalUs = m.interval.inMicroseconds;
    final int perSheet = m.tilesPerSheet;
    return TrickplayTile(
      index: index,
      sheet: index ~/ perSheet,
      column: (index % perSheet) % m.columns,
      row: (index % perSheet) ~/ m.columns,
      start: Duration(microseconds: index * intervalUs),
      end: Duration(microseconds: (index + 1) * intervalUs),
    );
  }

  /// Candidate tiles covering [target], most specific first. Empty when none.
  ///
  /// Trickplay has a single deterministic tile per instant, so this is either
  /// an empty list or a one-element list holding [tileAt]'s result.
  List<TrickplayTile> tilesCovering(
    Duration target, {
    required Duration duration,
  }) {
    final TrickplayTile? tile = tileAt(target, duration: duration);
    if (tile == null) return const <TrickplayTile>[];
    return <TrickplayTile>[tile];
  }

  int? _indexAt(Duration target, Duration duration) {
    final TrickplayMetadata m = metadata;
    if (target < Duration.zero) return null;
    if (duration <= Duration.zero) return null;
    final int intervalUs = m.interval.inMicroseconds;
    if (intervalUs <= 0) return null;
    int us = target.inMicroseconds;
    if (us >= duration.inMicroseconds) {
      final int durUs = duration.inMicroseconds;
      if (durUs <= 0) return null;
      if (durUs % intervalUs == 0) {
        us = durUs - 1;
      } else {
        us = durUs;
      }
    }
    final int index = us ~/ intervalUs;
    if (index < 0 || index >= m.tileCount) return null;
    return index;
  }

  /// Pixel rectangle of [tile] inside its own sheet. `null` when the sheet is
  /// smaller than the grid requires, the tile is not part of this metadata, or
  /// its sheet/column/row do not match its index.
  TimelinePixelRect? pixelRect(TrickplayTile tile) {
    final TrickplayMetadata m = metadata;
    if (tile.index < 0 || tile.index >= m.tileCount) return null;
    final int perSheet = m.tilesPerSheet;
    final int expectedSheet = tile.index ~/ perSheet;
    final int expectedColumn = (tile.index % perSheet) % m.columns;
    final int expectedRow = (tile.index % perSheet) ~/ m.columns;
    if (tile.sheet != expectedSheet ||
        tile.column != expectedColumn ||
        tile.row != expectedRow) {
      return null;
    }
    if (tile.column < 0 || tile.row < 0) return null;
    final int x = tile.column * m.tileWidth;
    final int y = tile.row * m.tileHeight;
    if (x < 0 || y < 0) return null;
    if (x + m.tileWidth > m.imageWidth || y + m.tileHeight > m.imageHeight) {
      return null;
    }
    return TimelinePixelRect(
      x: x,
      y: y,
      width: m.tileWidth,
      height: m.tileHeight,
    );
  }
}

/// Loads the raw sprite sheet image for [sheetIndex], or `null` when absent.
typedef TrickplaySheetLoader = Future<Uint8List?> Function(
  int sheetIndex,
  TimelineCancel cancel,
);

/// Decodes [encoded], crops [crop], downscales to fit the given bounds and
/// returns encoded PNG bytes. Returns `null` for any decode/crop failure and
/// always releases its codec, image and temporary buffers.
///
/// [maxWidth] and [maxHeight] must be in `1..TimelineBudget.maxCropOutputDimension`.
/// The output is never upscaled beyond the cropped region.
Future<Uint8List?> cropTimelineImage(
  Uint8List encoded, {
  required TimelinePixelRect crop,
  int maxWidth = 320,
  int maxHeight = 180,
}) {
  if (crop.width <= 0 || crop.height <= 0 || crop.x < 0 || crop.y < 0) {
    return Future<Uint8List?>.value();
  }
  return decodeAndEncodeTimelineImage(
    encoded,
    cropX: crop.x,
    cropY: crop.y,
    cropWidth: crop.width,
    cropHeight: crop.height,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

/// Builds a unit-aware trickplay loader (a [TimelineUnitLoader]).
TimelineUnitLoader createTrickplayLoader({
  required TrickplayMetadata metadata,
  required Duration duration,
  required TrickplaySheetLoader loadSheet,
  int maxWidth = 320,
  int maxHeight = 180,
}) {
  return _TrickplayLoader(
    metadata: metadata,
    duration: duration,
    loadSheet: loadSheet,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

class _TrickplayLoader implements TimelineUnitLoader {
  _TrickplayLoader({
    required this.metadata,
    required this.duration,
    required this.loadSheet,
    required this.maxWidth,
    required this.maxHeight,
  });

  final TrickplayMetadata metadata;
  final Duration duration;
  final TrickplaySheetLoader loadSheet;
  final int maxWidth;
  final int maxHeight;

  List<Object> _identities(Duration target) {
    try {
      final TrickplayTile? tile = TrickplayTileMapper(metadata)
          .tileAt(target, duration: duration);
      if (tile == null) return const <Object>[];
      return <Object>[tile.identity];
    } catch (_) {
      return const <Object>[];
    }
  }

  @override
  List<Object> tileIdentitiesFor(Duration target) => _identities(target);

  @override
  Future<Uint8List?> call(Duration target, TimelineCancel cancel) async {
    final TimelineLoadResult? result = await loadIdentified(target, cancel);
    return result?.bytes;
  }

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async {
    if (cancel.cancelled) return null;
    if (maxWidth <= 0 ||
        maxHeight <= 0 ||
        maxWidth > TimelineBudget.maxCropOutputDimension ||
        maxHeight > TimelineBudget.maxCropOutputDimension) {
      return null;
    }
    final TrickplayTileMapper mapper = TrickplayTileMapper(metadata);
    final TrickplayTile? tile = mapper.tileAt(target, duration: duration);
    if (tile == null) return null;
    final TimelinePixelRect? rect = mapper.pixelRect(tile);
    if (rect == null) return null;
    final Uint8List? bytes = await runBoundedProvider<Uint8List>(
      cancel: cancel,
      timeout: TimelineBudget.providerTimeout,
      body: (TimelineCancel child) => loadSheet(tile.sheet, child),
    );
    if (bytes == null || bytes.isEmpty || cancel.cancelled) return null;
    if (maxWidth <= 0 ||
        maxHeight <= 0 ||
        maxWidth > TimelineBudget.maxCropOutputDimension ||
        maxHeight > TimelineBudget.maxCropOutputDimension) {
      return null;
    }
    final Uint8List? png = await cropTimelineImage(
      bytes,
      crop: rect,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    if (png == null || png.isEmpty) return null;
    return TimelineLoadResult(bytes: png, identity: tile.identity);
  }
}
