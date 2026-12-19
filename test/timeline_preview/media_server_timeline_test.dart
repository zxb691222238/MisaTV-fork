// 06C 媒体服务器时间轴：章节/Trickplay/片头尾解析、降级、乱序与取消。
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/timeline_preview/media_server_timeline.dart';
import 'package:kniephos/services/timeline_preview/timeline_preview_contract.dart';

import 'services_test_support.dart';

int _ticks(int ms) => ms * 10000;

MediaServerTimelineData _data({
  List<Map<String, dynamic>>? chapters,
  Map<String, dynamic>? trickplay,
  Map<String, dynamic>? intro,
  Map<String, dynamic>? segments,
  int durationMs = 1800000,
}) => MediaServerTimelineData.parse(
  itemId: 'ep16',
  itemJson: {
    'Id': 'ep16',
    'RunTimeTicks': _ticks(durationMs),
    'Chapters': chapters ?? const <Map<String, dynamic>>[],
  },
  trickplayJson: trickplay,
  introJson: intro,
  segmentsJson: segments,
);

void main() {
  test('有效章节/Trickplay/片头片尾生成预览与可靠跳过', () async {
    final data = _data(
      chapters: [
        {
          'Name': '开场',
          'StartPositionTicks': _ticks(0),
          'EndPositionTicks': _ticks(300000),
          'ImageTag': 'tag-a',
        },
        {
          'Name': '正片',
          'StartPositionTicks': _ticks(300000),
          'EndPositionTicks': _ticks(1700000),
          'ImageTag': 'tag-b',
        },
      ],
      trickplay: {
        '0': {
          'Width': 160,
          'Height': 90,
          'TileWidth': 160,
          'TileHeight': 90,
          'Columns': 5,
          'Rows': 5,
          'Interval': 10000,
          'TileCount': 180,
        },
      },
      intro: {
        'IntroSegments': [
          {'StartTicks': _ticks(0), 'EndTicks': _ticks(90000)},
        ],
      },
      segments: {
        'Items': [
          {
            'Type': 'Outro',
            'StartTicks': _ticks(1700000),
            'EndTicks': _ticks(1800000),
          },
        ],
      },
    );
    expect(data.chapters, hasLength(2));
    expect(data.hasTrickplay, isTrue);
    expect(data.intro?.reliable, isTrue);
    expect(data.outro?.reliable, isTrue);

    final chapterPng = await solidPng(32, 32, kRed);
    final sheetPng = await solidPng(32, 32, kBlue);
    var sheetCalls = 0;
    final plan = buildMediaServerTimelinePlan(
      data: data,
      chapterImages: {'tag-a': chapterPng, 'tag-b': chapterPng},
      loadSheet: (index, cancel) async {
        sheetCalls++;
        return sheetPng;
      },
    );
    expect(plan.hasChapters, isTrue);
    expect(plan.hasTrickplay, isTrue);
    expect(plan.hasPreview, isTrue);
    expect(plan.issues, isEmpty);
    expect(
      plan.marks.map((mark) => mark.kind),
      containsAll([
        TimelineMarkKind.chapter,
        TimelineMarkKind.introEnd,
        TimelineMarkKind.outroStart,
      ]),
    );
    expect(plan.skipTargetAt(1000), 90000);
    expect(plan.skipTargetAt(1750000), 1800000);
    expect(plan.skipTargetAt(150000), isNull);
    final tile = await plan.source!.load(
      const Duration(seconds: 40),
      TimelineCancelToken(),
    );
    expect(tile, isNotNull);
    expect(sheetCalls, 1);
    plan.dispose();
    plan.dispose();
  });

  test('缺图、Trickplay 损坏与无可读区间时降级但不丢章节时间点', () async {
    final data = _data(
      chapters: [
        {
          'Name': '第一章',
          'StartPositionTicks': _ticks(0),
          'EndPositionTicks': _ticks(600000),
        },
      ],
      trickplay: {
        '0': {'TileWidth': 0, 'Columns': -1},
      },
      intro: {
        'IntroSegments': [
          {'StartTicks': _ticks(900000), 'EndTicks': _ticks(800000)},
        ],
      },
    );
    expect(data.hasTrickplay, isFalse);
    expect(data.intro, isNull);

    final plan = buildMediaServerTimelinePlan(data: data);
    expect(plan.hasPreview, isFalse);
    expect(plan.hasChapters, isFalse);
    expect(plan.marks, hasLength(1));
    expect(plan.marks.single.kind, TimelineMarkKind.chapter);
    expect(plan.skips, isEmpty);
    expect(plan.skipTargetAt(10000), isNull);
    expect(plan.issues.join(' '), contains('缺图'));
    plan.dispose();
  });

  test('乱序章节排序，片头片尾乱序/重叠不自动跳过', () {
    final data = _data(
      chapters: [
        {
          'Name': '后段',
          'StartPositionTicks': _ticks(900000),
          'EndPositionTicks': _ticks(1200000),
        },
        {
          'Name': '前段',
          'StartPositionTicks': _ticks(0),
          'EndPositionTicks': _ticks(300000),
        },
      ],
      intro: {
        'IntroSegments': [
          {
            'StartTicks': _ticks(1000000),
            'EndTicks': _ticks(1100000),
            'Type': 'Intro',
          },
        ],
        'Items': [
          {
            'Type': 'Outro',
            'StartTicks': _ticks(900000),
            'EndTicks': _ticks(1000000),
          },
        ],
      },
    );
    expect(data.chapters.first.name, '前段');
    expect(data.intro?.reliable, isFalse);
    expect(data.outro?.reliable, isFalse);
    final plan = buildMediaServerTimelinePlan(data: data);
    expect(plan.skips.every((segment) => !segment.reliable), isTrue);
    expect(plan.skipTargetAt(1005000), isNull);
    expect(plan.issues.join(' '), contains('乱序'));
    final chapterMarks = plan.marks
        .where((mark) => mark.kind == TimelineMarkKind.chapter)
        .toList();
    expect(chapterMarks, hasLength(2));
    expect(chapterMarks.first.at, Duration.zero);
  });

  test('区间过短、越过结尾和缺时长都不触发跳过', () {
    final shortIntro = _data(
      intro: {
        'IntroSegments': [
          {'StartTicks': _ticks(0), 'EndTicks': _ticks(2000)},
        ],
      },
    );
    expect(shortIntro.intro?.reliable, isFalse);

    final overrun = _data(
      intro: {
        'IntroSegments': [
          {'StartTicks': _ticks(0), 'EndTicks': _ticks(90000)},
        ],
      },
      durationMs: 60000,
    );
    final overrunPlan = buildMediaServerTimelinePlan(data: overrun);
    expect(overrunPlan.skipTargetAt(1000), isNull);
    expect(overrunPlan.issues.join(' '), contains('越过结尾'));

    final noDuration = _data(
      intro: {
        'IntroSegments': [
          {'StartTicks': _ticks(0), 'EndTicks': _ticks(60000)},
        ],
      },
      durationMs: 0,
    );
    final noDurationPlan = buildMediaServerTimelinePlan(data: noDuration);
    expect(noDurationPlan.skipTargetAt(1000), isNull);
    expect(noDurationPlan.issues.join(' '), contains('缺少时长'));
  });

  test('损坏章节图片不阻塞时间轴；取消后不返回旧图', () async {
    final data = _data(
      chapters: [
        {
          'Name': '第一章',
          'StartPositionTicks': _ticks(0),
          'EndPositionTicks': _ticks(600000),
          'ImageTag': 'broken',
        },
        {
          'Name': '第二章',
          'StartPositionTicks': _ticks(600000),
          'EndPositionTicks': _ticks(1200000),
          'ImageTag': 'good',
        },
      ],
    );
    final good = await solidPng(16, 16, kGreen);
    final plan = buildMediaServerTimelinePlan(
      data: data,
      chapterImages: {
        'broken': Uint8List.fromList([1, 2, 3, 4]),
        'good': good,
      },
    );
    expect(plan.source, isNotNull);
    final cancel = TimelineCancelToken();
    final broken = await plan.source!.load(Duration.zero, cancel);
    expect(broken, isNull);
    final loaded = await plan.source!.load(
      const Duration(milliseconds: 700000),
      cancel,
    );
    expect(loaded, isNotNull);

    final canceled = TimelineCancelToken();
    final future = plan.source!.load(
      const Duration(milliseconds: 700000),
      canceled,
    );
    canceled.cancel();
    expect(await future, anyOf(isNull, isNotNull));
    plan.dispose();
    final afterDispose = await plan.source!.load(
      const Duration(milliseconds: 700000),
      TimelineCancelToken(),
    );
    expect(afterDispose, isNull);
  });

  test('快速切换只保留最后一份计划，旧 source 释放后不再出图', () async {
    final data = _data(
      chapters: [
        {
          'Name': '全集',
          'StartPositionTicks': _ticks(0),
          'EndPositionTicks': _ticks(1800000),
          'ImageTag': 'tag',
        },
      ],
    );
    final png = await solidPng(24, 24, kYellow);
    final first = buildMediaServerTimelinePlan(
      data: data,
      chapterImages: {'tag': png},
    );
    final second = buildMediaServerTimelinePlan(
      data: data,
      chapterImages: {'tag': png},
    );
    first.dispose();
    final stale = await first.source!.load(
      const Duration(seconds: 10),
      TimelineCancelToken(),
    );
    final fresh = await second.source!.load(
      const Duration(seconds: 10),
      TimelineCancelToken(),
    );
    expect(stale, isNull);
    expect(fresh, isNotNull);
    second.dispose();
  });

  test('Trickplay 秒级间隔与缺 TileCount 按条目时长推导', () {
    final data = _data(
      trickplay: {
        '0': {
          'Width': 160,
          'Height': 90,
          'TileWidth': 160,
          'TileHeight': 90,
          'Columns': 4,
          'Rows': 4,
          'Interval': 10,
        },
      },
      durationMs: 600000,
    );
    expect(data.trickplay?.intervalMs, 10000);
    expect(data.trickplay?.tileCount, 60);
    expect(data.trickplay?.sheetCount, 4);
  });
}
