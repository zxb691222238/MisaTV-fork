/// Widget tests for the weekly calendar view: today summary, week strip,
/// available vs estimated sections, 暂无排期, week navigation and events.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

List<FollowWork> _calendarWorks() {
  return <FollowWork>[
    followWork(
      id: 'w1',
      title: '剧A',
      episodes: <FollowEpisode>[
        ep(id: 'e1', order: 1, scheduledAt: DateTime(2026, 12, 18, 20)),
        ep(
          id: 'e2',
          order: 2,
          available: false,
          estimated: true,
          scheduledAt: DateTime(2026, 12, 18, 21),
        ),
        ep(
          id: 'e3',
          order: 3,
          available: false,
          estimated: false,
          scheduledAt: DateTime(2026, 12, 19, 10),
        ),
        ep(
          id: 'e4',
          order: 4,
          watched: true,
          scheduledAt: DateTime(2026, 12, 14, 9),
        ),
        ep(
          id: 'e5',
          order: 5,
          available: false,
          estimated: false,
          scheduledAt: DateTime(2026, 12, 21),
        ),
      ],
    ),
    followWork(
      id: 'w2',
      title: '无排期剧',
      episodes: <FollowEpisode>[
        ep(id: 'a1', order: 1),
        ep(id: 'a2', order: 2),
      ],
    ),
    followWork(id: 'w3', title: '无剧集', episodes: const <FollowEpisode>[]),
  ];
}

void main() {
  setUpAll(loadFollowTestFonts);

  testWidgets('today summary, day selection and separated sections', (
    tester,
  ) async {
    final host = FollowHost(
      scope: 's',
      works: _calendarWorks(),
      now: DateTime(2026, 12, 18, 10, 30),
    );
    await pumpFollowCenter(tester, host);
    // Header summary is also visible on the list page.
    expect(find.text('共 3 部 · 今日更新 1 · 更新未看 1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('follow-tab-calendar')));
    await tester.pump();
    expect(find.text('12月14日 – 12月20日'), findsOneWidget);

    // Summary cards.
    expect(find.text('今日更新'), findsOneWidget);
    expect(find.text('更新未看'), findsOneWidget);
    expect(find.text('今日预计'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('follow-summary-today')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('follow-summary-unwatched')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('follow-summary-estimated')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );

    // Today (Friday, index 4) is selected by default.
    expect(find.text('12月18日 周五'), findsOneWidget);
    expect(find.text('已上线'), findsOneWidget);
    expect(find.text('预计 / 待上线'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e3')),
      findsNothing,
    );
    expect(find.text('20:00'), findsNothing); // time is combined with label
    expect(find.text('第1集 · 20:00'), findsOneWidget);
    expect(find.text('第2集 · 21:00'), findsOneWidget);
    expect(find.text('未看'), findsWidgets);
    expect(find.text('预计'), findsOneWidget);

    // Play an available entry.
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-calendar-play-w1-e1')),
    );
    await tester.pump();
    expect(host.openCalls.single.workId, 'w1');
    expect(host.openCalls.single.episodeId, 'e1');
    expect(host.openCalls.single.startMs, 0);

    // Saturday: only the upcoming episode.
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-calendar-day-5')),
    );
    await tester.pump();
    expect(find.text('12月19日 周六'), findsOneWidget);
    expect(find.text('已上线'), findsNothing);
    expect(find.text('预计 / 待上线'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e3')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e1')),
      findsNothing,
    );
    expect(find.text('待上线'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-play-w1-e3')),
      findsNothing,
    );

    // Monday: already watched entry is still listed with 已看.
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-calendar-day-0')),
    );
    await tester.pump();
    expect(find.text('12月14日 周一'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e4')),
      findsOneWidget,
    );
    expect(find.text('已看'), findsOneWidget);

    // Wednesday has no entries.
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-calendar-day-2')),
    );
    await tester.pump();
    expect(find.text('12月16日 周三'), findsOneWidget);
    expect(find.text('当天暂无更新'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-day-empty')),
      findsOneWidget,
    );
  });

  testWidgets('unscheduled works are listed as 暂无排期', (tester) async {
    final host = FollowHost(
      scope: 's',
      works: _calendarWorks(),
      now: DateTime(2026, 12, 18, 10, 30),
    );
    await pumpFollowCenter(tester, host);
    await tester.tap(find.byKey(const ValueKey<String>('follow-tab-calendar')));
    await tester.pump();
    expect(find.text('暂无排期'), findsOneWidget); // section label
    expect(
      find.byKey(const ValueKey<String>('follow-unscheduled-w2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('follow-unscheduled-w3')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('follow-unscheduled-w1')),
      findsNothing,
    );
    expect(find.text('无排期剧'), findsOneWidget);
    expect(find.text('2 集未定档 · 暂无排期'), findsOneWidget);
    expect(find.text('无剧集'), findsOneWidget);
    expect(find.text('暂无排期 · 暂无剧集信息'), findsOneWidget);
  });

  testWidgets('week navigation keeps today summary and resets selected day', (
    tester,
  ) async {
    final host = FollowHost(
      scope: 's',
      works: _calendarWorks(),
      now: DateTime(2026, 12, 18, 10, 30),
    );
    await pumpFollowCenter(tester, host);
    await tester.tap(find.byKey(const ValueKey<String>('follow-tab-calendar')));
    await tester.pump();
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-calendar-day-5')),
    );
    await tester.pump();
    expect(find.text('12月19日 周六'), findsOneWidget);

    // Next week: Monday 12-21 selected by default, today summary unchanged.
    await _tap(tester, find.byKey(const ValueKey<String>('follow-week-next')));
    await tester.pump();
    expect(find.text('12月21日 – 12月27日'), findsOneWidget);
    expect(find.text('12月21日 周一'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e5')),
      findsOneWidget,
    );
    expect(find.text('待上线'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('follow-summary-today')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );

    // Previous week from here -> current week, today selected again.
    await _tap(tester, find.byKey(const ValueKey<String>('follow-week-prev')));
    await tester.pump();
    expect(find.text('12月14日 – 12月20日'), findsOneWidget);
    expect(find.text('12月18日 周五'), findsOneWidget);

    // Previous again -> 12-07..12-13, no entries.
    await _tap(tester, find.byKey(const ValueKey<String>('follow-week-prev')));
    await tester.pump();
    expect(find.text('12月7日 – 12月13日'), findsOneWidget);
    expect(find.text('当天暂无更新'), findsOneWidget);

    // Back to current week.
    await _tap(tester, find.byKey(const ValueKey<String>('follow-week-today')));
    await tester.pump();
    expect(find.text('12月14日 – 12月20日'), findsOneWidget);
    expect(find.text('12月18日 周五'), findsOneWidget);
  });

  testWidgets(
    'trusted new events show 上新 and scope change resets week offset',
    (tester) async {
      final book = FollowBook.empty().recordUpdateEvents(<FollowUpdateEvent>[
        FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e1',
          detectedAt: DateTime(2026, 12, 17).millisecondsSinceEpoch,
          scheduledAt: DateTime(2026, 12, 18, 20).millisecondsSinceEpoch,
        ),
      ]);
      final host = FollowHost(
        scope: 'A',
        works: _calendarWorks(),
        book: book,
        now: DateTime(2026, 12, 18, 10, 30),
      );
      await pumpFollowCenter(tester, host);
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-tab-calendar')),
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e1')),
          matching: find.text('上新'),
        ),
        findsOneWidget,
      );
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-week-next')),
      );
      await tester.pump();
      expect(find.text('12月21日 – 12月27日'), findsOneWidget);

      // Scope change resets to list page and week offset 0.
      host.scope = 'B';
      host.book = FollowBook.empty();
      host.works = _calendarWorks();
      host.notify();
      await tester.pump();
      expect(find.text('12月21日 – 12月27日'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-tab-calendar')),
      );
      await tester.pump();
      expect(find.text('12月14日 – 12月20日'), findsOneWidget);
      expect(find.text('12月18日 周五'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('follow-calendar-entry-w1-e1')),
          matching: find.text('上新'),
        ),
        findsNothing,
      );
    },
  );

  testWidgets('narrow calendar has no overflow and captures evidence', (
    tester,
  ) async {
    final host = FollowHost(
      scope: 's',
      brightness: Brightness.dark,
      works: _calendarWorks(),
      now: DateTime(2026, 12, 18, 10, 30),
    );
    await pumpFollowCenter(tester, host, size: const Size(360, 740));
    await tester.tap(find.byKey(const ValueKey<String>('follow-tab-calendar')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('12月14日 – 12月20日'), findsOneWidget);
    await captureFollowScreenshot(tester, 'narrow_calendar_dark');

    host.brightness = Brightness.light;
    await tester.pumpWidget(followTestApp(host));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('follow-tab-calendar')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await captureFollowScreenshot(tester, 'narrow_calendar_light');
  });
}
