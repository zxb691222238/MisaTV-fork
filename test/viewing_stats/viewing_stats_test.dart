// 年度观看统计：固定时间线 20 秒、去重、跨年拆分、无痕与受限过滤。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/viewing_stats/viewing_stats.dart';
import 'package:kniephos/ui/widgets/viewing_stats/viewing_stats_page.dart';

const int _offset = 480;

ViewingEvent _event({
  String id = 'e1',
  String memberId = 'm',
  String profileId = 'p',
  String workId = 'w1',
  String? episodeId,
  String? sessionId,
  required int startedAtMs,
  int activeMs = 10000,
  bool incognito = false,
}) => (
  id: id,
  memberId: memberId,
  profileId: profileId,
  workId: workId,
  episodeId: episodeId,
  sessionId: sessionId,
  startedAtMs: startedAtMs,
  endedAtMs: startedAtMs + activeMs,
  activeMs: activeMs,
  utcOffsetMinutes: _offset,
  source: 'player',
  incognito: incognito,
);

int _sum(Iterable<ViewingEvent> events) =>
    events.fold(0, (sum, event) => sum + event.activeMs);

void main() {
  group('ViewingSessionTracker', () {
    test('正常 10 秒 + 暂停 5 秒 + 跳转 + 2 倍速 10 秒 + 缓冲 5 秒 + 无痕 10 秒', () {
      var mono = 0;
      var wall = 1700000000000;
      final tracker = ViewingSessionTracker(
        memberId: 'm',
        profileId: 'p',
        workId: 'w1',
        sessionId: 's1',
        monotonicNowMs: () => mono,
        wallNowMs: () => wall,
        utcOffsetMinutes: _offset,
        eventIdPrefix: 'fixed',
      );

      tracker.play();
      mono += 10000;
      wall += 10000;
      tracker.pause(); // 10 秒

      mono += 5000;
      wall += 5000; // 暂停 5 秒，不计

      tracker.seek(); // 拖动本身不计时
      tracker.play();
      mono += 10000;
      wall += 10000;
      tracker.pause(); // 2 倍速仍按真实 10 秒

      tracker.bufferStart();
      mono += 5000;
      wall += 5000; // 缓冲 5 秒，不计

      tracker.bufferEnd();
      tracker.setIncognito(true); // 立刻切断，0 毫秒段落丢弃
      mono += 10000;
      wall += 10000;
      tracker.pause(); // 无痕 10 秒，不记录

      final events = tracker.stop();
      expect(_sum(events), 20000);
      expect(events, hasLength(2));
      expect(events.every((event) => !event.incognito), isTrue);
      expect(events.map((event) => event.id).toSet(), hasLength(2));

      // 重复导入相同事件仍为 20 秒。
      final year = DateTime.fromMillisecondsSinceEpoch(
        events.first.startedAtMs + _offset * 60000,
        isUtc: true,
      ).year;
      final summary = ViewingStats.summarize(
        events: [...events, ...events],
        memberId: 'm',
        year: year,
      );
      expect(summary.totalActiveMs, 20000);
    });

    test('跨年按本地午夜拆分为各 5 秒', () {
      final localStart = DateTime.utc(2025, 12, 31, 23, 59, 55);
      final startedAt = localStart.millisecondsSinceEpoch - _offset * 60000;
      final event = _event(startedAtMs: startedAt);
      final first = ViewingStats.summarize(
        events: [event],
        memberId: 'm',
        year: 2025,
      );
      final second = ViewingStats.summarize(
        events: [event],
        memberId: 'm',
        year: 2026,
      );
      expect(first.totalActiveMs, 5000);
      expect(second.totalActiveMs, 5000);
      expect(ViewingStats.years(events: [event], memberId: 'm'), [2026, 2025]);
    });

    test('无痕、非法与重复事件不增加时长', () {
      final base = _event(startedAtMs: 1700000000000);
      final incognito = _event(
        id: 'e2',
        startedAtMs: 1700000000000,
        incognito: true,
      );
      final invalid = _event(id: 'e3', startedAtMs: 0, activeMs: 0);
      final summary = ViewingStats.summarize(
        events: [base, base, incognito, invalid],
        memberId: 'm',
        year: 2023,
      );
      expect(summary.totalActiveMs, 10000);
      expect(summary.countedEvents, 1);
      expect(summary.excludedIncognito, 1);
      expect(summary.excludedInvalid, 1);
    });
  });

  group('ViewingStatsPage', () {
    final local = DateTime.utc(2025, 6, 1, 12);
    final startedAt = local.millisecondsSinceEpoch - _offset * 60000;
    final events = <ViewingEvent>[
      _event(id: 'a', workId: 'w1', startedAtMs: startedAt),
      _event(
        id: 'b',
        workId: 'w2',
        startedAtMs: startedAt + 10000,
        activeMs: 5000,
      ),
      _event(
        id: 'c',
        workId: 'w3',
        startedAtMs: startedAt + 20000,
        activeMs: 100000,
      ),
      _event(
        id: 'd',
        workId: 'w1',
        startedAtMs: startedAt + 30000,
        activeMs: 30000,
        incognito: true,
      ),
    ];

    Widget page({
      List<ViewingEvent>? source,
      bool Function(String workId)? allowsWork,
    }) => MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: ViewingStatsPage(
        events: source ?? events,
        memberId: 'm',
        workTitle: (workId) => '作品-$workId',
        allowsWork: allowsWork ?? (workId) => true,
        nowMs: startedAt,
        utcOffsetMinutes: _offset,
      ),
    );

    testWidgets('受限作品在汇总前剔除，标题与计数不泄露', (tester) async {
      await tester.pumpWidget(page(allowsWork: (workId) => workId != 'w3'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('viewing-stats-page')), findsOneWidget);
      expect(find.text('15 秒'), findsOneWidget);
      expect(find.text('2 部'), findsOneWidget);
      expect(find.text('作品-w3'), findsNothing);
      expect(find.text('作品-w1'), findsOneWidget);
      expect(find.byKey(const Key('viewing-stats-work-w3')), findsNothing);
    });

    testWidgets('无数据与无痕状态可辨', (tester) async {
      await tester.pumpWidget(page(source: const []));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('viewing-stats-empty')), findsOneWidget);

      await tester.pumpWidget(
        page(
          source: [_event(id: 'i', startedAtMs: startedAt, incognito: true)],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('viewing-stats-incognito')), findsOneWidget);
    });

    testWidgets('年份切换只统计对应年份', (tester) async {
      final nextYear = DateTime.utc(2026, 1, 2, 12);
      final nextStart = nextYear.millisecondsSinceEpoch - _offset * 60000;
      await tester.pumpWidget(
        page(
          source: [
            _event(id: 'a', workId: 'w1', startedAtMs: startedAt),
            _event(
              id: 'e26',
              workId: 'w2',
              startedAtMs: nextStart,
              activeMs: 40000,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      // 默认选中最新年份。
      expect(
        find.descendant(
          of: find.byKey(const Key('viewing-stats-total')),
          matching: find.text('40 秒'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('viewing-stats-year-2025')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('viewing-stats-total')),
          matching: find.text('10 秒'),
        ),
        findsOneWidget,
      );
      expect(find.text('作品-w1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('viewing-stats-year-2026')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('viewing-stats-total')),
          matching: find.text('40 秒'),
        ),
        findsOneWidget,
      );
      expect(find.text('作品-w2'), findsOneWidget);
    });
  });
}
