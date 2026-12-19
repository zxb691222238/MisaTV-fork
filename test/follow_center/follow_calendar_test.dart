/// Calendar rules: today updates, weekly strip, buckets, unscheduled works and
/// local date boundaries (midnight, week edges, year edge, UTC normalization).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

void main() {
  group('calendar buckets and summary', () {
    final now = DateTime(2026, 12, 18, 10, 30); // Friday
    final works = <FollowWork>[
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
            scheduledAt: DateTime(2026, 12, 21),
          ),
          ep(id: 'e6', order: 6),
          ep(
            id: 'sp1',
            order: 7,
            regular: false,
            scheduledAt: DateTime(2026, 12, 18, 20),
          ),
          ep(
            id: 'u1',
            order: 8,
            trusted: false,
            scheduledAt: DateTime(2026, 12, 18, 20),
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
      followWork(
        id: 'w4',
        title: '已看无排期',
        episodes: <FollowEpisode>[ep(id: 'b1', order: 1, watched: true)],
      ),
    ];

    test('week is Monday..Sunday around now; buckets are separated', () {
      final calendar = buildFollowCalendar(
        works: works,
        book: FollowBook.empty(),
        now: now,
      );
      expect(calendar.today, DateTime(2026, 12, 18));
      expect(calendar.weekStart, DateTime(2026, 12, 14));
      expect(calendar.weekEnd, DateTime(2026, 12, 20));
      expect(calendar.days, hasLength(7));
      expect(calendar.days.map((d) => d.date).toList(), <DateTime>[
        DateTime(2026, 12, 14),
        DateTime(2026, 12, 15),
        DateTime(2026, 12, 16),
        DateTime(2026, 12, 17),
        DateTime(2026, 12, 18),
        DateTime(2026, 12, 19),
        DateTime(2026, 12, 20),
      ]);

      // Specials and untrusted episodes are excluded from calendar entries.
      expect(calendar.weekEntries.map((e) => e.episode.id).toList(), <String>[
        'e4',
        'e1',
        'e2',
        'e3',
      ]);
      expect(
        calendar.weekEntries.any(
          (e) => e.episode.id == 'sp1' || e.episode.id == 'u1',
        ),
        isFalse,
      );
      // Next week's episode is not in the current week.
      expect(calendar.weekEntries.any((e) => e.episode.id == 'e5'), isFalse);

      // Today's summary.
      expect(calendar.todayEntries.map((e) => e.episode.id).toList(), <String>[
        'e1',
        'e2',
      ]);
      expect(calendar.todayUpdates.map((e) => e.episode.id).toList(), <String>[
        'e1',
      ]);
      expect(
        calendar.todayUnwatched.map((e) => e.episode.id).toList(),
        <String>['e1'],
      );
      expect(
        calendar.todayEstimated.map((e) => e.episode.id).toList(),
        <String>['e2'],
      );

      // Buckets.
      final byId = <String, FollowCalendarEntry>{
        for (final entry in calendar.weekEntries) entry.episode.id: entry,
      };
      expect(byId['e1']!.bucket, FollowScheduleBucket.available);
      expect(byId['e1']!.bucketLabel, '已上线');
      expect(byId['e1']!.watched, isFalse);
      expect(byId['e2']!.bucket, FollowScheduleBucket.estimated);
      expect(byId['e2']!.bucketLabel, '预计');
      expect(byId['e3']!.bucket, FollowScheduleBucket.upcoming);
      expect(byId['e3']!.bucketLabel, '待上线');
      expect(byId['e4']!.bucket, FollowScheduleBucket.available);
      expect(byId['e4']!.watched, isTrue);

      // Day buckets.
      final monday = calendar.days[0];
      expect(monday.availableEntries.map((e) => e.episode.id), <String>['e4']);
      expect(monday.unwatchedEntries, isEmpty);
      final friday = calendar.days[4];
      expect(friday.availableEntries.map((e) => e.episode.id), <String>['e1']);
      expect(friday.estimatedEntries.map((e) => e.episode.id), <String>['e2']);
      expect(friday.pendingEntries.map((e) => e.episode.id), <String>['e2']);
      final saturday = calendar.days[5];
      expect(saturday.upcomingEntries.map((e) => e.episode.id), <String>['e3']);
      expect(saturday.pendingEntries.map((e) => e.episode.id), <String>['e3']);

      // Lookup by date only works inside the displayed week.
      expect(calendar.dayFor(DateTime(2026, 12, 18))?.entries, hasLength(2));
      expect(calendar.dayFor(DateTime(2026, 12, 21)), isNull);
    });

    test('unscheduled works carry 暂无排期 data and skip fully watched ones', () {
      final calendar = buildFollowCalendar(
        works: works,
        book: FollowBook.empty(),
        now: now,
      );
      expect(calendar.unscheduledWorks.map((w) => w.work.id).toList(), <String>[
        'w1',
        'w2',
        'w3',
      ]);
      final w1 = calendar.unscheduledWorks[0];
      expect(w1.hasTrustedEpisodes, isTrue);
      expect(w1.undatedTotalCount, 1); // e6 only; specials/untrusted ignored
      expect(w1.undatedUnwatchedCount, 1);
      final w2 = calendar.unscheduledWorks[1];
      expect(w2.undatedTotalCount, 2);
      expect(w2.undatedUnwatchedCount, 2);
      final w3 = calendar.unscheduledWorks[2];
      expect(w3.hasTrustedEpisodes, isFalse);
      expect(w3.undatedTotalCount, 0);
      expect(w3.undatedUnwatchedCount, 0);
      // w4 is fully watched and has no dates: nothing to schedule.
      expect(calendar.unscheduledWorks.any((w) => w.work.id == 'w4'), isFalse);
    });

    test('estimated flag never hides real availability', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(
            id: 'e1',
            order: 1,
            available: true,
            estimated: true,
            scheduledAt: DateTime(2026, 12, 18, 8),
          ),
          ep(
            id: 'e2',
            order: 2,
            available: false,
            estimated: true,
            scheduledAt: DateTime(2026, 12, 18, 9),
          ),
          ep(
            id: 'e3',
            order: 3,
            available: false,
            estimated: false,
            scheduledAt: DateTime(2026, 12, 18, 10),
          ),
        ],
      );
      final calendar = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: now,
      );
      final buckets = <String, FollowScheduleBucket>{
        for (final entry in calendar.todayEntries)
          entry.episode.id: entry.bucket,
      };
      expect(buckets['e1'], FollowScheduleBucket.available);
      expect(buckets['e2'], FollowScheduleBucket.estimated);
      expect(buckets['e3'], FollowScheduleBucket.upcoming);
      expect(calendar.todayUpdates.map((e) => e.episode.id), <String>['e1']);
      expect(calendar.todayUnwatched.map((e) => e.episode.id), <String>['e1']);
      expect(calendar.todayEstimated.map((e) => e.episode.id), <String>[
        'e2',
        'e3',
      ]);
    });

    test('duplicate lines with the same episode id count once', () {
      final scheduled = DateTime(2026, 12, 18, 20);
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(id: 'e1', order: 1, available: false, scheduledAt: scheduled),
          ep(id: 'e1', order: 1, available: true, scheduledAt: scheduled),
          ep(id: 'e1', order: 1, watched: true, scheduledAt: scheduled),
        ],
      );
      final calendar = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: now,
      );
      expect(calendar.todayEntries, hasLength(1));
      final entry = calendar.todayEntries.single;
      expect(entry.bucket, FollowScheduleBucket.available);
      expect(entry.watched, isTrue);
      expect(calendar.todayUpdates, hasLength(1));
      expect(calendar.todayUnwatched, isEmpty);
    });

    test('empty works produce an empty calendar with no fake schedule', () {
      final calendar = buildFollowCalendar(
        works: const <FollowWork>[],
        book: FollowBook.empty(),
        now: now,
      );
      expect(calendar.weekEntries, isEmpty);
      expect(calendar.todayEntries, isEmpty);
      expect(calendar.todayUpdates, isEmpty);
      expect(calendar.todayUnwatched, isEmpty);
      expect(calendar.todayEstimated, isEmpty);
      expect(calendar.unscheduledWorks, isEmpty);
      expect(calendar.days.every((d) => !d.hasEntries), isTrue);
    });

    test('trusted update events mark entries and week event list', () {
      final book = FollowBook.empty().recordUpdateEvents(<FollowUpdateEvent>[
        FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e1',
          detectedAt: DateTime(2026, 12, 17).millisecondsSinceEpoch,
          scheduledAt: DateTime(2026, 12, 18, 20).millisecondsSinceEpoch,
        ),
        FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e5',
          detectedAt: DateTime(2026, 12, 20).millisecondsSinceEpoch,
          scheduledAt: DateTime(2026, 12, 21).millisecondsSinceEpoch,
        ),
        FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e6',
          detectedAt: DateTime(2026, 12, 16).millisecondsSinceEpoch,
        ),
      ]);
      final calendar = buildFollowCalendar(works: works, book: book, now: now);
      final friday = calendar.days[4];
      expect(
        friday.entries.firstWhere((e) => e.episode.id == 'e1').isNew,
        isTrue,
      );
      expect(
        friday.entries.firstWhere((e) => e.episode.id == 'e2').isNew,
        isFalse,
      );
      // e5 is next week; e6 is undated but detected this week.
      expect(
        calendar.newEventsThisWeek.map((e) => e.episodeId).toSet(),
        <String>{'e1', 'e6'},
      );
      // Next week's calendar sees e5 instead.
      final nextWeek = buildFollowCalendar(
        works: works,
        book: book,
        now: now,
        weekOffset: 1,
      );
      expect(
        nextWeek.newEventsThisWeek.map((e) => e.episodeId).toSet(),
        <String>{'e5'},
      );
    });
  });

  group('local date boundaries', () {
    test('midnight splits today and the next day', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(
            id: 'late',
            order: 1,
            scheduledAt: DateTime(2026, 12, 18, 23, 59, 59),
          ),
          ep(
            id: 'early',
            order: 2,
            scheduledAt: DateTime(2026, 12, 19, 0, 0, 0),
          ),
        ],
      );
      final beforeMidnight = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 18, 23, 59, 59),
      );
      expect(beforeMidnight.today, DateTime(2026, 12, 18));
      expect(beforeMidnight.todayUpdates.map((e) => e.episode.id), <String>[
        'late',
      ]);
      expect(beforeMidnight.days[4].entries.map((e) => e.episode.id), <String>[
        'late',
      ]);
      expect(beforeMidnight.days[5].entries.map((e) => e.episode.id), <String>[
        'early',
      ]);

      final atMidnight = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 19, 0, 0, 0),
      );
      expect(atMidnight.today, DateTime(2026, 12, 19));
      expect(atMidnight.todayUpdates.map((e) => e.episode.id), <String>[
        'early',
      ]);
      expect(atMidnight.todayEntries.map((e) => e.episode.id), <String>[
        'early',
      ]);
    });

    test('Sunday/Monday boundary and week offsets', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(
            id: 'sun',
            order: 1,
            scheduledAt: DateTime(2026, 12, 20, 23, 59, 59),
          ),
          ep(id: 'mon', order: 2, scheduledAt: DateTime(2026, 12, 21, 0, 0, 0)),
        ],
      );
      final sunday = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 20, 23, 30),
      );
      expect(sunday.weekStart, DateTime(2026, 12, 14));
      expect(sunday.weekEnd, DateTime(2026, 12, 20));
      expect(sunday.weekEntries.map((e) => e.episode.id), <String>['sun']);
      expect(sunday.todayUpdates.map((e) => e.episode.id), <String>['sun']);

      final monday = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 21, 0, 0),
      );
      expect(monday.weekStart, DateTime(2026, 12, 21));
      expect(monday.weekEnd, DateTime(2026, 12, 27));
      expect(monday.weekEntries.map((e) => e.episode.id), <String>['mon']);
      expect(monday.todayUpdates.map((e) => e.episode.id), <String>['mon']);

      // Offsets from Sunday: next week holds Monday's episode; previous week
      // is 12-07..12-13.
      final nextWeek = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 20, 23, 30),
        weekOffset: 1,
      );
      expect(nextWeek.weekStart, DateTime(2026, 12, 21));
      expect(nextWeek.weekEntries.map((e) => e.episode.id), <String>['mon']);
      // Today summary stays tied to the real today even when viewing next week.
      expect(nextWeek.today, DateTime(2026, 12, 20));
      expect(nextWeek.todayUpdates.map((e) => e.episode.id), <String>['sun']);

      final prevWeek = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 20, 23, 30),
        weekOffset: -1,
      );
      expect(prevWeek.weekStart, DateTime(2026, 12, 7));
      expect(prevWeek.weekEnd, DateTime(2026, 12, 13));
      expect(prevWeek.weekEntries, isEmpty);
    });

    test('cross-month and cross-year week range', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(id: 'newyear', order: 1, scheduledAt: DateTime(2027, 1, 1, 12)),
          ep(id: 'eve', order: 2, scheduledAt: DateTime(2026, 12, 31, 23, 59)),
        ],
      );
      final calendar = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: DateTime(2026, 12, 31, 12),
      );
      expect(calendar.weekStart, DateTime(2026, 12, 28));
      expect(calendar.weekEnd, DateTime(2027, 1, 3));
      expect(calendar.days.first.date, DateTime(2026, 12, 28));
      expect(calendar.days.last.date, DateTime(2027, 1, 3));
      expect(calendar.weekEntries.map((e) => e.episode.id).toList(), <String>[
        'eve',
        'newyear',
      ]);
      expect(calendar.todayUpdates.map((e) => e.episode.id), <String>['eve']);
      expect(
        formatFollowWeekRange(calendar.weekStart, calendar.weekEnd),
        '2026年12月28日 – 2027年1月3日',
      );
      expect(
        formatFollowWeekRange(DateTime(2026, 12, 14), DateTime(2026, 12, 20)),
        '12月14日 – 12月20日',
      );
      expect(formatFollowWeekday(DateTime(2026, 12, 18)), '周五');
      expect(formatFollowDayTitle(DateTime(2026, 12, 18)), '12月18日 周五');
    });

    test('UTC input is normalized to local dates consistently', () {
      final utcNow = DateTime.utc(2026, 12, 18, 12, 0);
      final localNow = utcNow.toLocal();
      final localDay = DateTime(localNow.year, localNow.month, localNow.day);
      final utcScheduled = DateTime.utc(2026, 12, 18, 12, 0);
      final localScheduled = utcScheduled.toLocal();
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(id: 'e1', order: 1, scheduledAt: utcScheduled),
        ],
      );
      final calendar = buildFollowCalendar(
        works: <FollowWork>[work],
        book: FollowBook.empty(),
        now: utcNow,
      );
      expect(calendar.today, localDay);
      final entry = calendar.todayEntries.single;
      expect(entry.scheduledLocal, localScheduled);
      expect(entry.date, localDay);
      expect(calendar.todayUpdates, hasLength(1));
    });
  });

  group('formatting helpers', () {
    test('duration, percent and clock formatting', () {
      expect(formatFollowDuration(0), '00:00');
      expect(formatFollowDuration(65000), '01:05');
      expect(formatFollowDuration(3723000), '1:02:03');
      expect(followProgressPercent(0, 100), 0);
      expect(followProgressPercent(50, 200), 25);
      expect(followProgressPercent(250, 200), 100);
      expect(followProgressPercent(10, 0), 0);
      expect(formatFollowClock(DateTime(2026, 12, 18, 9, 5)), '09:05');
    });
  });
}
