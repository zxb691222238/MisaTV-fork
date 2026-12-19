// 06C 媒体服务器时间轴：章节、Trickplay 拼图索引、片头片尾区间与跳过判定。
//
// 边界：
// - 只解析服务器返回的有限字段；缺图、无权限或损坏时返回降级结果，不抛异常；
// - 只有通过区间校验的片头/片尾才允许自动跳过；不可靠区间只保留普通时间轴；
// - 章节按开始时间排序；乱序、重叠、越界只记录问题，不声称有效；
// - 预览 loader 仍复用 timeline_preview 的 unit/cancel/budget 约束；
// - 本文件不发网络请求，图片由宿主按需取回后交给 loader。

import 'dart:math' as math;
import 'dart:typed_data';

import 'chapter_timeline.dart';
import 'timeline_preview_contract.dart';
import 'timeline_preview_source.dart';
import 'trickplay_timeline.dart';

class MediaServerChapterInfo {
  const MediaServerChapterInfo({
    required this.name,
    required this.startMs,
    required this.endMs,
    this.imageTag = '',
  });

  final String name;
  final int startMs;
  final int endMs;
  final String imageTag;

  bool get valid => startMs >= 0 && endMs > startMs;

  MediaServerChapterInfo copyWith({int? endMs}) => MediaServerChapterInfo(
    name: name,
    startMs: startMs,
    endMs: endMs ?? this.endMs,
    imageTag: imageTag,
  );
}

class MediaServerTrickplayInfo {
  const MediaServerTrickplayInfo({
    required this.tileWidth,
    required this.tileHeight,
    required this.columns,
    required this.rows,
    required this.intervalMs,
    required this.tileCount,
  });

  final int tileWidth;
  final int tileHeight;
  final int columns;
  final int rows;
  final int intervalMs;
  final int tileCount;

  int get imageWidth => tileWidth * columns;
  int get imageHeight => tileHeight * rows;
  int get tilesPerSheet => columns * rows;
  int get sheetCount =>
      tilesPerSheet <= 0 ? 0 : (tileCount + tilesPerSheet - 1) ~/ tilesPerSheet;

  bool get valid =>
      tileWidth > 0 &&
      tileHeight > 0 &&
      columns > 0 &&
      rows > 0 &&
      intervalMs > 0 &&
      tileCount > 0;

  TrickplayMetadata? toMetadata() {
    if (!valid) return null;
    try {
      return TrickplayMetadata(
        tileWidth: tileWidth,
        tileHeight: tileHeight,
        columns: columns,
        rows: rows,
        interval: Duration(milliseconds: intervalMs),
        tileCount: tileCount,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
      );
    } catch (_) {
      return null;
    }
  }
}

enum MediaServerSkipKind { intro, outro }

class MediaServerSkipSegment {
  const MediaServerSkipSegment({
    required this.kind,
    required this.startMs,
    required this.endMs,
    required this.reliable,
    this.reason = '',
  });

  final MediaServerSkipKind kind;
  final int startMs;
  final int endMs;
  final bool reliable;
  final String reason;

  String get label => kind == MediaServerSkipKind.intro ? '片头' : '片尾';

  int get targetMs => kind == MediaServerSkipKind.intro ? endMs : endMs;

  MediaServerSkipSegment copyWith({bool? reliable, String? reason}) =>
      MediaServerSkipSegment(
        kind: kind,
        startMs: startMs,
        endMs: endMs,
        reliable: reliable ?? this.reliable,
        reason: reason ?? this.reason,
      );
}

class MediaServerTimelineData {
  const MediaServerTimelineData({
    required this.itemId,
    required this.durationMs,
    this.chapters = const [],
    this.trickplay,
    this.intro,
    this.outro,
    this.issues = const [],
  });

  final String itemId;
  final int durationMs;
  final List<MediaServerChapterInfo> chapters;
  final MediaServerTrickplayInfo? trickplay;
  final MediaServerSkipSegment? intro;
  final MediaServerSkipSegment? outro;
  final List<String> issues;

  bool get hasChapters => chapters.any((chapter) => chapter.valid);
  bool get hasTrickplay => trickplay?.valid ?? false;
  bool get hasSkip => (intro?.reliable ?? false) || (outro?.reliable ?? false);

  /// 解析条目、Trickplay、IntroSegments 与 MediaSegments 的有限 JSON。
  ///
  /// 任一输入缺失或类型异常都只产生 [issues]，不抛出。
  factory MediaServerTimelineData.parse({
    required String itemId,
    Map<String, dynamic>? itemJson,
    Map<String, dynamic>? trickplayJson,
    Map<String, dynamic>? introJson,
    Map<String, dynamic>? segmentsJson,
  }) {
    final issues = <String>[];
    var durationMs = 0;
    final item = itemJson ?? const <String, dynamic>{};
    final runTimeTicks = (item['RunTimeTicks'] as num?)?.toInt() ?? 0;
    if (runTimeTicks > 0) durationMs = runTimeTicks ~/ 10000;

    final chapters = <MediaServerChapterInfo>[];
    final rawChapters = item['Chapters'];
    if (rawChapters is List) {
      for (final raw in rawChapters) {
        if (raw is! Map) {
          issues.add('章节条目类型异常，已忽略');
          continue;
        }
        final map = Map<String, dynamic>.from(raw);
        final start = _ticksToMs(map['StartPositionTicks']);
        final end = _ticksToMs(map['EndPositionTicks']);
        final name = (map['Name'] ?? '').toString();
        if (start == null || end == null || end <= start) {
          issues.add('章节区间无效，已忽略');
          continue;
        }
        chapters.add(
          MediaServerChapterInfo(
            name: name,
            startMs: start,
            endMs: end,
            imageTag: (map['ImageTag'] ?? map['PrimaryImageTag'] ?? '')
                .toString(),
          ),
        );
      }
    }
    chapters.sort((a, b) => a.startMs.compareTo(b.startMs));
    for (var i = 1; i < chapters.length; i++) {
      if (chapters[i].startMs < chapters[i - 1].endMs) {
        issues.add('章节时间重叠，仅按开始时间排序展示');
        break;
      }
    }

    final trickplay = _parseTrickplay(trickplayJson, item, issues);
    final intro =
        _parseIntro(introJson, issues) ?? _parseIntro(segmentsJson, issues);
    var outro = _parseOutro(introJson, segmentsJson, issues);
    var reliableIntro = intro;
    if (reliableIntro != null && outro != null) {
      if (reliableIntro.startMs >= outro.startMs) {
        issues.add('片头与片尾区间乱序，取消自动跳过');
        reliableIntro = reliableIntro.copyWith(reliable: false, reason: '区间乱序');
        outro = outro.copyWith(reliable: false, reason: '区间乱序');
      } else if (reliableIntro.endMs > outro.startMs) {
        issues.add('片头与片尾区间重叠，取消自动跳过');
        reliableIntro = reliableIntro.copyWith(reliable: false, reason: '区间重叠');
        outro = outro.copyWith(reliable: false, reason: '区间重叠');
      }
    }
    return MediaServerTimelineData(
      itemId: itemId,
      durationMs: durationMs,
      chapters: List<MediaServerChapterInfo>.unmodifiable(chapters),
      trickplay: trickplay,
      intro: reliableIntro,
      outro: outro,
      issues: List<String>.unmodifiable(issues),
    );
  }
}

int? _ticksToMs(Object? raw) {
  if (raw is num) {
    final ticks = raw.toInt();
    if (ticks < 0) return null;
    return ticks ~/ 10000;
  }
  return null;
}

MediaServerTrickplayInfo? _parseTrickplay(
  Map<String, dynamic>? trickplayJson,
  Map<String, dynamic> item,
  List<String> issues,
) {
  Object? raw = trickplayJson;
  raw ??= item['Trickplay'];
  if (raw == null) return null;
  Object? candidate;
  if (raw is Map) {
    for (final value in raw.values) {
      if (value is Map && value['TileWidth'] != null) {
        candidate = value;
        break;
      }
    }
    candidate ??= raw;
  }
  if (candidate is! Map) {
    issues.add('Trickplay 数据损坏，已降级');
    return null;
  }
  final map = Map<String, dynamic>.from(candidate);
  final width = (map['TileWidth'] as num?)?.toInt() ?? 0;
  final height = (map['TileHeight'] as num?)?.toInt() ?? 0;
  final columns = (map['Columns'] as num?)?.toInt() ?? 0;
  final rows = (map['Rows'] as num?)?.toInt() ?? 0;
  var interval = (map['Interval'] as num?)?.toInt() ?? 0;
  if (interval > 0 && interval < 1000) {
    // 少数服务器以秒返回；小于 1 秒的毫秒间隔没有实际意义。
    interval *= 1000;
  }
  var tileCount = (map['TileCount'] as num?)?.toInt() ?? 0;
  if (tileCount <= 0 && interval > 0) {
    final durationMs = (item['RunTimeTicks'] as num?)?.toInt() ?? 0;
    if (durationMs > 0) {
      tileCount = math.max(1, durationMs ~/ 10000 ~/ interval);
    }
  }
  final info = MediaServerTrickplayInfo(
    tileWidth: width,
    tileHeight: height,
    columns: columns,
    rows: rows,
    intervalMs: interval,
    tileCount: tileCount,
  );
  if (!info.valid) {
    issues.add('Trickplay 元数据不完整，已降级');
    return null;
  }
  return info;
}

MediaServerSkipSegment? _parseIntro(
  Map<String, dynamic>? introJson,
  List<String> issues,
) {
  final range = _firstSegment(introJson, const {'intro'});
  if (range == null) return null;
  return _segment(MediaServerSkipKind.intro, range, issues);
}

MediaServerSkipSegment? _parseOutro(
  Map<String, dynamic>? introJson,
  Map<String, dynamic>? segmentsJson,
  List<String> issues,
) {
  final range =
      _firstSegment(introJson, const {'outro'}) ??
      _firstSegment(segmentsJson, const {'outro'});
  if (range == null) return null;
  return _segment(MediaServerSkipKind.outro, range, issues);
}

({int startMs, int endMs})? _firstSegment(
  Map<String, dynamic>? json,
  Set<String> kinds,
) {
  if (json == null) return null;
  final lists = <List>[
    for (final key in const ['IntroSegments', 'Segments', 'Items'])
      if (json[key] is List) json[key] as List,
  ];
  for (final list in lists) {
    for (final item in list) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final type = (map['Type'] ?? map['type'] ?? 'intro')
          .toString()
          .toLowerCase();
      if (!kinds.contains(type)) continue;
      final start = _ticksToMs(map['StartTicks'] ?? map['StartPositionTicks']);
      final end = _ticksToMs(map['EndTicks'] ?? map['EndPositionTicks']);
      if (start == null || end == null || end <= start) continue;
      return (startMs: start, endMs: end);
    }
  }
  final start = _ticksToMs(json['StartTicks'] ?? json['StartPositionTicks']);
  final end = _ticksToMs(json['EndTicks'] ?? json['EndPositionTicks']);
  if (start != null && end != null && end > start) {
    return (startMs: start, endMs: end);
  }
  return null;
}

MediaServerSkipSegment _segment(
  MediaServerSkipKind kind,
  ({int startMs, int endMs}) range,
  List<String> issues,
) {
  final length = range.endMs - range.startMs;
  if (length < 5000) {
    issues.add('${kind == MediaServerSkipKind.intro ? '片头' : '片尾'}区间过短，不自动跳过');
    return MediaServerSkipSegment(
      kind: kind,
      startMs: range.startMs,
      endMs: range.endMs,
      reliable: false,
      reason: '区间过短',
    );
  }
  if (length > 10 * 60 * 1000) {
    issues.add('${kind.name} 区间过长，不自动跳过');
    return MediaServerSkipSegment(
      kind: kind,
      startMs: range.startMs,
      endMs: range.endMs,
      reliable: false,
      reason: '区间过长',
    );
  }
  return MediaServerSkipSegment(
    kind: kind,
    startMs: range.startMs,
    endMs: range.endMs,
    reliable: true,
  );
}

class MediaServerTimelinePlan {
  MediaServerTimelinePlan({
    this.source,
    this.marks = const [],
    this.skips = const [],
    this.issues = const [],
    this.hasChapters = false,
    this.hasTrickplay = false,
    this.itemId = '',
    this.durationMs = 0,
  });

  final TimelineSource? source;
  final List<TimelineMark> marks;
  final List<MediaServerSkipSegment> skips;
  final List<String> issues;
  final bool hasChapters;
  final bool hasTrickplay;
  final String itemId;
  final int durationMs;

  bool get hasPreview => source != null;
  bool get hasReliableSkip => skips.any((segment) => segment.reliable);

  /// 计划是否属于指定条目；宿主在异步返回后用它丢弃旧集结果。
  bool matchesItem(String itemId) =>
      this.itemId.isNotEmpty && this.itemId == itemId;

  /// 当前位置是否落在可靠跳过区间；返回目标毫秒，否则 null。
  int? skipTargetAt(int positionMs) {
    if (positionMs < 0) return null;
    for (final segment in skips) {
      if (!segment.reliable) continue;
      if (positionMs >= segment.startMs && positionMs < segment.endMs) {
        return segment.kind == MediaServerSkipKind.intro
            ? segment.endMs
            : durationMs > 0
            ? durationMs
            : segment.endMs;
      }
    }
    return null;
  }

  void dispose() {
    try {
      source?.dispose();
    } catch (_) {
      // 释放必须幂等且不影响播放。
    }
  }
}

/// 用服务器数据构建预览源、时间轴标记与可靠跳过区间。
///
/// [chapterImages] 以 `ImageTag` 为键；缺失的章节不会生成图片。
/// [loadSheet] 由宿主按 Trickplay sheet 序号取回原始拼图。
MediaServerTimelinePlan buildMediaServerTimelinePlan({
  required MediaServerTimelineData data,
  Map<String, Uint8List> chapterImages = const {},
  TrickplaySheetLoader? loadSheet,
  String? localVideoPath,
  int maxWidth = TimelineBudget.maxDecodeWidth,
  int maxHeight = TimelineBudget.maxDecodeHeight,
}) {
  final issues = <String>[...data.issues];
  final marks = <TimelineMark>[];
  final chapters = <TimelineChapterImage>[];
  for (final chapter in data.chapters) {
    if (!chapter.valid || chapter.startMs >= data.durationMs) continue;
    final end = math.min(chapter.endMs, data.durationMs);
    if (end <= chapter.startMs) continue;
    marks.add(
      TimelineMark(
        at: Duration(milliseconds: chapter.startMs),
        kind: TimelineMarkKind.chapter,
      ),
    );
    final bytes = chapterImages[chapter.imageTag];
    if (bytes != null && bytes.isNotEmpty) {
      chapters.add(
        TimelineChapterImage(
          start: Duration(milliseconds: chapter.startMs),
          end: Duration(milliseconds: end),
          bytes: bytes,
        ),
      );
    }
  }

  TimelineUnitLoader? chapterLoader;
  if (chapters.isNotEmpty) {
    chapterLoader = createChapterLoader(
      chapters,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
  } else if (data.hasChapters) {
    issues.add('章节缺图，时间轴只保留时间点');
  }

  TimelineUnitLoader? trickplayLoader;
  final trickplay = data.trickplay;
  if (trickplay != null && trickplay.valid && loadSheet != null) {
    final metadata = trickplay.toMetadata();
    if (metadata != null && data.durationMs > 0) {
      trickplayLoader = createTrickplayLoader(
        metadata: metadata,
        duration: Duration(milliseconds: data.durationMs),
        loadSheet: loadSheet,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
    }
  } else if (data.hasTrickplay && loadSheet == null) {
    issues.add('Trickplay 缺图片加载器，已降级');
  }

  final skips = <MediaServerSkipSegment>[];
  if (data.intro != null) {
    final segment = _validateAgainstDuration(
      data.intro!,
      data.durationMs,
      issues,
    );
    if (segment != null) {
      skips.add(segment);
      if (segment.reliable) {
        marks.add(
          TimelineMark(
            at: Duration(milliseconds: segment.endMs),
            kind: TimelineMarkKind.introEnd,
          ),
        );
      }
    }
  }
  if (data.outro != null) {
    final segment = _validateAgainstDuration(
      data.outro!,
      data.durationMs,
      issues,
    );
    if (segment != null) {
      skips.add(segment);
      if (segment.reliable) {
        marks.add(
          TimelineMark(
            at: Duration(milliseconds: segment.startMs),
            kind: TimelineMarkKind.outroStart,
          ),
        );
      }
    }
  }
  marks.sort((a, b) => a.at.compareTo(b.at));
  final unique = <TimelineMark>[];
  for (final mark in marks) {
    if (mark.at < Duration.zero) continue;
    if (data.durationMs > 0 &&
        mark.at > Duration(milliseconds: data.durationMs)) {
      continue;
    }
    if (unique.isNotEmpty && unique.last == mark) continue;
    if (unique.length >= TimelineBudget.maxMarks) break;
    unique.add(mark);
  }

  final hasPreview =
      chapterLoader != null ||
      trickplayLoader != null ||
      (localVideoPath != null && localVideoPath.isNotEmpty);
  final source = hasPreview
      ? createTimelineSource(
          chapter: chapterLoader,
          trickplay: trickplayLoader,
          localVideoPath: localVideoPath,
        )
      : null;
  return MediaServerTimelinePlan(
    source: source,
    marks: List<TimelineMark>.unmodifiable(unique),
    skips: List<MediaServerSkipSegment>.unmodifiable(skips),
    issues: List<String>.unmodifiable(issues),
    hasChapters: chapterLoader != null,
    hasTrickplay: trickplayLoader != null,
    itemId: data.itemId,
    durationMs: data.durationMs,
  );
}

MediaServerSkipSegment? _validateAgainstDuration(
  MediaServerSkipSegment segment,
  int durationMs,
  List<String> issues,
) {
  if (!segment.reliable) return segment;
  if (durationMs <= 0) {
    issues.add('${segment.label}缺少时长，不自动跳过');
    return segment.copyWith(reliable: false, reason: '缺少时长');
  }
  if (segment.startMs >= durationMs) {
    issues.add('${segment.label}起点越过结尾，不自动跳过');
    return segment.copyWith(reliable: false, reason: '起点越界');
  }
  if (segment.endMs > durationMs + 1000) {
    issues.add('${segment.label}终点越过结尾，不自动跳过');
    return segment.copyWith(reliable: false, reason: '终点越界');
  }
  return segment;
}
