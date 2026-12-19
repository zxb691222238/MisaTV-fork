/// Calendar rules for the MISA 04B follow center.
///
/// All day boundaries use local calendar dates. Real availability and
/// estimated / confirmed future dates are kept in separate buckets; missing
/// schedule data is reported as "暂无排期" through [FollowCalendar
/// .unscheduledWorks] instead of being guessed.
library;

import 'follow_book.dart';
import 'follow_models.dart';

/// How a dated episode is presented on the calendar.
enum FollowScheduleBucket {
  /// `available == true` with a trusted date: 已上线.
  available,

  /// Not available yet and the date is estimated: 预计上线.
  estimated,

  /// Not available yet and the date is confirmed: 待上线.
  upcoming,
}

/// One dated trusted regular episode on the calendar.
class FollowCalendarEntry {
  const FollowCalendarEntry({
    required this.work,
    required this.episode,
    required this.scheduledLocal,
    required this.date,
    required this.bucket,
    required this.isNew,
  });

  final FollowWork work;
  final FollowEpisode episode;

  /// Scheduled local date-time (normalized with `toLocal()`).
  final DateTime scheduledLocal;

  /// Local calendar day at midnight.
  final DateTime date;

  final FollowScheduleBucket bucket;

  /// True when [FollowBook.updateEvents] holds a trusted new-episode event
  /// for this work/episode pair.
  final bool isNew;

  bool get watched => episode.watched == true;

  bool get available => bucket == FollowScheduleBucket.available;

  bool get estimated => bucket == FollowScheduleBucket.estimated;

  /// Whether the date itself is confirmed (true) or estimated (false).
  ///
  /// The calendar only receives real dates from the host; a local detection
  /// timestamp is never used as an air date.
  bool get confirmedSchedule => !episode.estimated;

  bool get estimatedSchedule => episode.estimated;

  String get bucketLabel => switch (bucket) {
    FollowScheduleBucket.available => '已上线',
    FollowScheduleBucket.estimated => '预计',
    FollowScheduleBucket.upcoming => '待上线',
  };
}

/// Calendar data for one local day.
class FollowCalendarDay {
  const FollowCalendarDay({
    required this.date,
    required this.entries,
    this.detectedEvents = const <FollowUpdateEvent>[],
  });

  final DateTime date;
  final List<FollowCalendarEntry> entries;

  /// Trusted new-episode events whose local *detection* date is this day.
  /// They are shown in the "实际检测到新增" column and never invent an air
  /// date.
  final List<FollowUpdateEvent> detectedEvents;

  bool get hasEntries => entries.isNotEmpty || detectedEvents.isNotEmpty;

  /// Trusted schedule column: dated entries with a confirmed (non-estimated)
  /// date.
  List<FollowCalendarEntry> get confirmedEntries =>
      List.unmodifiable(entries.where((e) => e.confirmedSchedule));

  /// Estimated schedule column: dated entries whose date is only estimated.
  List<FollowCalendarEntry> get estimatedScheduleEntries =>
      List.unmodifiable(entries.where((e) => e.estimatedSchedule));

  List<FollowCalendarEntry> get availableEntries => List.unmodifiable(
    entries.where((e) => e.bucket == FollowScheduleBucket.available),
  );

  List<FollowCalendarEntry> get estimatedEntries => List.unmodifiable(
    entries.where((e) => e.bucket == FollowScheduleBucket.estimated),
  );

  List<FollowCalendarEntry> get upcomingEntries => List.unmodifiable(
    entries.where((e) => e.bucket == FollowScheduleBucket.upcoming),
  );

  /// Entries that are not marked watched yet.
  List<FollowCalendarEntry> get unwatchedEntries =>
      List.unmodifiable(entries.where((e) => !e.watched));

  /// Dated entries that are not available yet (estimated + upcoming).
  List<FollowCalendarEntry> get pendingEntries => List.unmodifiable(
    entries.where((e) => e.bucket != FollowScheduleBucket.available),
  );
}

/// A work that has no usable schedule data for some/all upcoming episodes.
class FollowUnscheduledWork {
  const FollowUnscheduledWork({
    required this.work,
    required this.hasTrustedEpisodes,
    required this.undatedTotalCount,
    required this.undatedUnwatchedCount,
  });

  final FollowWork work;

  /// False when the work has no trusted regular episodes at all (missing
  /// source data), so the calendar shows "暂无排期" rather than guessing.
  final bool hasTrustedEpisodes;

  /// Trusted regular episodes without a trusted date.
  final int undatedTotalCount;

  /// Unwatched trusted regular episodes without a trusted date.
  final int undatedUnwatchedCount;
}

/// Immutable calendar snapshot for a week (Monday to Sunday, local time).
class FollowCalendar {
  const FollowCalendar({
    required this.now,
    required this.today,
    required this.weekStart,
    required this.weekEnd,
    required this.weekOffset,
    required this.days,
    required this.todayEntries,
    required this.todayUpdates,
    required this.todayUnwatched,
    required this.todayEstimated,
    required this.weekEntries,
    required this.unscheduledWorks,
    required this.newEventsThisWeek,
    this.detectedEventsThisWeek = const <FollowUpdateEvent>[],
  });

  final DateTime now;

  /// Local midnight of [now].
  final DateTime today;

  /// Monday 00:00 of the displayed week.
  final DateTime weekStart;

  /// Sunday 00:00 of the displayed week.
  final DateTime weekEnd;

  final int weekOffset;

  /// Seven days from Monday to Sunday.
  final List<FollowCalendarDay> days;

  /// All dated entries scheduled today (local date), in or out of the
  /// displayed week.
  final List<FollowCalendarEntry> todayEntries;

  /// Entries that are really available today ("今日更新").
  final List<FollowCalendarEntry> todayUpdates;

  /// Today's available entries not marked watched ("更新未看").
  final List<FollowCalendarEntry> todayUnwatched;

  /// Entries scheduled today that are not available yet (estimated or
  /// confirmed upcoming).
  final List<FollowCalendarEntry> todayEstimated;

  /// All dated entries inside the displayed week.
  final List<FollowCalendarEntry> weekEntries;

  /// Works with missing schedule data; rendered as "暂无排期".
  final List<FollowUnscheduledWork> unscheduledWorks;

  /// Trusted update events whose effective date falls in the displayed week.
  final List<FollowUpdateEvent> newEventsThisWeek;

  /// Trusted update events whose local detection date falls in the displayed
  /// week ("实际检测到新增" column). Kept separate from air-date buckets.
  final List<FollowUpdateEvent> detectedEventsThisWeek;

  /// Confirmed-schedule entries in the displayed week ("可信排期").
  List<FollowCalendarEntry> get confirmedThisWeek =>
      List.unmodifiable(weekEntries.where((e) => e.confirmedSchedule));

  /// Estimated-schedule entries in the displayed week ("预计排期").
  List<FollowCalendarEntry> get estimatedScheduleThisWeek =>
      List.unmodifiable(weekEntries.where((e) => e.estimatedSchedule));

  /// Returns the calendar day matching [date]'s local date, if it is in the
  /// displayed week.
  FollowCalendarDay? dayFor(DateTime date) {
    final key = _dayKey(_localDate(date));
    for (final day in days) {
      if (_dayKey(day.date) == key) return day;
    }
    return null;
  }
}

/// Builds the calendar snapshot.
///
/// [weekOffset] is relative to the week containing [now] (0 = current week,
/// -1 = previous week, 1 = next week). Only trusted regular episodes with a
/// non-empty id are considered; specials and untrusted episodes are ignored.
FollowCalendar buildFollowCalendar({
  required List<FollowWork> works,
  required FollowBook book,
  required DateTime now,
  int weekOffset = 0,
}) {
  final localNow = now.toLocal();
  final today = DateTime(localNow.year, localNow.month, localNow.day);
  final weekStart = _addDays(
    today,
    -(today.weekday - DateTime.monday) + weekOffset * 7,
  );
  final weekEnd = _addDays(weekStart, 6);

  final byDay = <int, List<FollowCalendarEntry>>{};
  final unscheduledWorks = <FollowUnscheduledWork>[];

  for (final work in works) {
    final trusted = _dedupeTrustedRegular(work.episodes);
    if (trusted.isEmpty) {
      unscheduledWorks.add(
        FollowUnscheduledWork(
          work: work,
          hasTrustedEpisodes: false,
          undatedTotalCount: 0,
          undatedUnwatchedCount: 0,
        ),
      );
      continue;
    }
    var undatedTotal = 0;
    var undatedUnwatched = 0;
    for (final episode in trusted) {
      final scheduled = episode.scheduledAt;
      if (scheduled == null) {
        undatedTotal++;
        if (episode.watched != true) undatedUnwatched++;
        continue;
      }
      final local = scheduled.toLocal();
      final date = DateTime(local.year, local.month, local.day);
      final bucket = episode.available
          ? FollowScheduleBucket.available
          : (episode.estimated
                ? FollowScheduleBucket.estimated
                : FollowScheduleBucket.upcoming);
      final entry = FollowCalendarEntry(
        work: work,
        episode: episode,
        scheduledLocal: local,
        date: date,
        bucket: bucket,
        isNew: book.updateEventFor(work.id, episode.id) != null,
      );
      byDay.putIfAbsent(_dayKey(date), () => []).add(entry);
    }
    if (undatedTotal > 0 && undatedUnwatched > 0) {
      unscheduledWorks.add(
        FollowUnscheduledWork(
          work: work,
          hasTrustedEpisodes: true,
          undatedTotalCount: undatedTotal,
          undatedUnwatchedCount: undatedUnwatched,
        ),
      );
    }
  }

  for (final list in byDay.values) {
    list.sort(_compareEntries);
  }

  // Detection events are grouped by their local detection date; they never
  // become an air date for an episode without a trusted schedule.
  final detectedByDay = <int, List<FollowUpdateEvent>>{};
  for (final event in book.updateEvents) {
    final detected = DateTime.fromMillisecondsSinceEpoch(event.detectedAt)
        .toLocal();
    final day = DateTime(detected.year, detected.month, detected.day);
    detectedByDay.putIfAbsent(_dayKey(day), () => []).add(event);
  }

  final days = <FollowCalendarDay>[];
  final weekEntries = <FollowCalendarEntry>[];
  final detectedWeek = <FollowUpdateEvent>[];
  for (var i = 0; i < 7; i++) {
    final date = _addDays(weekStart, i);
    final entries = List<FollowCalendarEntry>.unmodifiable(
      byDay[_dayKey(date)] ?? const <FollowCalendarEntry>[],
    );
    final detected = List<FollowUpdateEvent>.unmodifiable(
      detectedByDay[_dayKey(date)] ?? const <FollowUpdateEvent>[],
    );
    days.add(
      FollowCalendarDay(date: date, entries: entries, detectedEvents: detected),
    );
    weekEntries.addAll(entries);
    detectedWeek.addAll(detected);
  }

  final todayEntries = List<FollowCalendarEntry>.unmodifiable(
    byDay[_dayKey(today)] ?? const <FollowCalendarEntry>[],
  );
  final todayUpdates = List<FollowCalendarEntry>.unmodifiable(
    todayEntries.where((e) => e.bucket == FollowScheduleBucket.available),
  );
  final todayUnwatched = List<FollowCalendarEntry>.unmodifiable(
    todayUpdates.where((e) => !e.watched),
  );
  final todayEstimated = List<FollowCalendarEntry>.unmodifiable(
    todayEntries.where((e) => e.bucket != FollowScheduleBucket.available),
  );

  final weekStartMs = weekStart.millisecondsSinceEpoch;
  final weekEndExclusiveMs = _addDays(weekStart, 7).millisecondsSinceEpoch;
  final newEvents = book.updateEvents.where((event) {
    final effective = event.scheduledAt ?? event.detectedAt;
    return effective >= weekStartMs && effective < weekEndExclusiveMs;
  }).toList();

  return FollowCalendar(
    now: now,
    today: today,
    weekStart: weekStart,
    weekEnd: weekEnd,
    weekOffset: weekOffset,
    days: List<FollowCalendarDay>.unmodifiable(days),
    todayEntries: todayEntries,
    todayUpdates: todayUpdates,
    todayUnwatched: todayUnwatched,
    todayEstimated: todayEstimated,
    weekEntries: List<FollowCalendarEntry>.unmodifiable(weekEntries),
    unscheduledWorks: List<FollowUnscheduledWork>.unmodifiable(
      unscheduledWorks,
    ),
    newEventsThisWeek: List<FollowUpdateEvent>.unmodifiable(newEvents),
    detectedEventsThisWeek: List<FollowUpdateEvent>.unmodifiable(detectedWeek),
  );
}

/// Formats a local date as `M月d日` (used by the calendar header).
String formatFollowMonthDay(DateTime date) {
  final local = date.toLocal();
  return '${local.month}月${local.day}日';
}

/// Weekday label for a local date: 周一 … 周日.
String formatFollowWeekday(DateTime date) {
  const labels = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  final weekday = date.toLocal().weekday;
  return labels[weekday - 1];
}

DateTime _localDate(DateTime value) {
  final local = value.toLocal();
  return DateTime(local.year, local.month, local.day);
}

DateTime _addDays(DateTime date, int days) {
  return DateTime(date.year, date.month, date.day + days);
}

int _dayKey(DateTime date) => date.year * 10000 + date.month * 100 + date.day;

List<FollowEpisode> _dedupeTrustedRegular(List<FollowEpisode> episodes) {
  final byId = <String, List<FollowEpisode>>{};
  for (final episode in episodes) {
    if (!episode.regular || !episode.trusted) continue;
    if (episode.id.trim().isEmpty) continue;
    byId.putIfAbsent(episode.id, () => []).add(episode);
  }
  final out = <FollowEpisode>[];
  for (final group in byId.values) {
    if (group.length == 1) {
      out.add(group.first);
      continue;
    }
    // Same trusted episode across several lines: merge availability, watched
    // evidence and the first trusted date.
    final available = group.any((e) => e.available);
    bool? watched;
    if (group.any((e) => e.watched == true)) {
      watched = true;
    } else if (group.any((e) => e.watched == false)) {
      watched = false;
    }
    final source = group.first;
    final withDate = group.firstWhere(
      (e) => e.scheduledAt != null,
      orElse: () => source,
    );
    out.add((
      id: source.id,
      label: source.label,
      order: source.order,
      regular: true,
      trusted: true,
      available: available,
      watched: watched,
      positionMs: source.positionMs,
      durationMs: source.durationMs,
      lastPlayedAt: source.lastPlayedAt,
      scheduledAt: withDate.scheduledAt,
      estimated: withDate.estimated,
    ));
  }
  return out;
}

int _compareEntries(FollowCalendarEntry a, FollowCalendarEntry b) {
  final byTime = a.scheduledLocal.compareTo(b.scheduledLocal);
  if (byTime != 0) return byTime;
  final byTitle = a.work.title.compareTo(b.work.title);
  if (byTitle != 0) return byTitle;
  final orderA = a.episode.order;
  final orderB = b.episode.order;
  if (orderA != null && orderB != null) {
    final byOrder = orderA.compareTo(orderB);
    if (byOrder != 0) return byOrder;
  } else if (orderA != null) {
    return -1;
  } else if (orderB != null) {
    return 1;
  }
  final byId = a.episode.id.compareTo(b.episode.id);
  if (byId != 0) return byId;
  return a.work.id.compareTo(b.work.id);
}
