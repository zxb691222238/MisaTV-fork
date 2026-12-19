/// Chapter cover images: only caller-declared, valid chapter intervals may
/// produce a preview. No cover is ever synthesised for unmapped time.
library;

import 'dart:typed_data';

import 'timeline_preview_contract.dart';
import 'timeline_preview_internals.dart';

/// Builds a unit-aware chapter loader from explicit chapter ranges and their
/// encoded cover bytes. Entries with an empty range, negative start or empty
/// bytes are ignored; later duplicates of the same range keep the first.
///
/// Identities use the index after filtering: `chapter:<filteredIndex>:<startUs>-<endUs>`.
/// Overlapping chapters are all candidates in input order (highest priority
/// first). A target outside every valid range yields no identity and no image.
TimelineUnitLoader createChapterLoader(
  List<TimelineChapterImage> chapters, {
  int maxWidth = 320,
  int maxHeight = 180,
}) {
  final List<_ChapterEntry> entries = <_ChapterEntry>[];
  final Set<String> seenRanges = <String>{};
  for (final TimelineChapterImage chapter in chapters) {
    if (chapter.start < Duration.zero) continue;
    if (chapter.end <= chapter.start) continue;
    if (chapter.bytes.isEmpty) continue;
    final String rangeKey =
        '${chapter.start.inMicroseconds}:${chapter.end.inMicroseconds}';
    if (!seenRanges.add(rangeKey)) continue;
    final int index = entries.length;
    entries.add(
      _ChapterEntry(
        identity:
            'chapter:$index:${chapter.start.inMicroseconds}-${chapter.end.inMicroseconds}',
        start: chapter.start,
        end: chapter.end,
        bytes: chapter.bytes,
      ),
    );
  }
  return _ChapterLoader(
    entries: List<_ChapterEntry>.unmodifiable(entries),
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

class _ChapterEntry {
  const _ChapterEntry({
    required this.identity,
    required this.start,
    required this.end,
    required this.bytes,
  });

  final String identity;
  final Duration start;
  final Duration end;
  final Uint8List bytes;

  bool covers(Duration target) => target >= start && target < end;
}

class _ChapterLoader implements TimelineUnitLoader {
  _ChapterLoader({
    required this.entries,
    required this.maxWidth,
    required this.maxHeight,
  });

  final List<_ChapterEntry> entries;
  final int maxWidth;
  final int maxHeight;

  @override
  List<Object> tileIdentitiesFor(Duration target) {
    try {
      if (entries.isEmpty) return const <Object>[];
      final List<Object> identities = <Object>[];
      for (final _ChapterEntry entry in entries) {
        if (entry.covers(target)) identities.add(entry.identity);
      }
      return identities;
    } catch (_) {
      return const <Object>[];
    }
  }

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
    _ChapterEntry? match;
    for (final _ChapterEntry entry in entries) {
      if (entry.covers(target)) {
        match = entry;
        break;
      }
    }
    if (match == null) return null;
    final Uint8List? png = await decodeAndEncodeTimelineImage(
      match.bytes,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    if (cancel.cancelled) return null;
    if (png == null || png.isEmpty) return null;
    return TimelineLoadResult(bytes: png, identity: match.identity);
  }
}
