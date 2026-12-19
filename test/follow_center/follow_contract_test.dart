/// Contract test: imports ONLY the single public module entry.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

void main() {
  test('public entry exports frozen 04B data shapes and callbacks', () {
    const FollowEpisode episode = (
      id: 'e1',
      label: '第1集',
      order: 1,
      regular: true,
      trusted: true,
      available: true,
      watched: null,
      positionMs: 0,
      durationMs: 0,
      lastPlayedAt: null,
      scheduledAt: null,
      estimated: false,
    );
    final FollowWork work = (
      id: 'w1',
      title: '示例剧',
      subtitle: null,
      ended: false,
      episodes: <FollowEpisode>[episode],
    );

    Future<bool> onSave(FollowBook next) async => true;
    Future<void> onOpen(String workId, String? episodeId, int startMs) async {}
    Future<bool> onMark(String workId, Map<String, bool?> changes) async =>
        true;
    Future<void> onRefresh() async {}

    final Widget widget = FollowCenter(
      key: const ValueKey<String>('contract'),
      scope: 'member-1|sub-1',
      works: <FollowWork>[work],
      book: FollowBook.empty(),
      now: DateTime(2026, 12, 18, 10),
      tv: false,
      onSave: onSave,
      onOpen: onOpen,
      onMark: onMark,
      onRefresh: onRefresh,
    );
    expect(widget, isA<StatefulWidget>());

    // Optional compatible field used by hosts with an in-app theme switch.
    final FollowCenter withBrightness = FollowCenter(
      scope: 'member-1|sub-1',
      works: <FollowWork>[work],
      book: FollowBook.empty(),
      now: DateTime(2026, 12, 18, 10),
      tv: true,
      onSave: onSave,
      onOpen: onOpen,
      onMark: onMark,
      onRefresh: onRefresh,
      brightness: Brightness.light,
    );
    expect(withBrightness.tv, isTrue);
    expect(withBrightness.brightness, Brightness.light);
  });

  test('FollowBook API: empty, json round-trip, merge, read-only prefs', () {
    final FollowBook book = FollowBook.empty();
    expect(book.autoMarkWatched, isA<bool>());
    expect(book.autoArchiveEnded, isA<bool>());
    expect(book.autoMarkWatched, isTrue);
    expect(book.autoArchiveEnded, isFalse);

    final Map<String, dynamic> json = book.toJson();
    final FollowBook parsed = FollowBook.fromJson(json);
    expect(parsed.toJson(), json);

    final FollowBook merged = parsed.merge(book);
    expect(merged.toJson(), json);

    final FollowBook next = book.withPreferences(
      autoMarkWatched: false,
      autoArchiveEnded: true,
      at: 100,
    );
    expect(next.autoMarkWatched, isFalse);
    expect(next.autoArchiveEnded, isTrue);

    final FollowBook withGroup = next.createGroup(
      id: 'g1',
      name: '周末',
      at: 110,
    );
    expect(withGroup.groups.single.name, '周末');
    expect(
      withGroup.renameGroup('g1', '周末追', at: 120).groups.single.name,
      '周末追',
    );
    expect(withGroup.deleteGroup('g1', at: 130).groups, isEmpty);
    expect(kFollowGroupNameMaxLength, 24);
  });

  test('compareFollowEpisodes returns the frozen record shape', () {
    final FollowWork work = (
      id: 'w1',
      title: '示例剧',
      subtitle: null,
      ended: null,
      episodes: <FollowEpisode>[
        (
          id: 'e1',
          label: '第1集',
          order: 1,
          regular: true,
          trusted: true,
          available: true,
          watched: null,
          positionMs: 0,
          durationMs: 0,
          lastPlayedAt: null,
          scheduledAt: null,
          estimated: false,
        ),
      ],
    );
    final ({Set<String> nextKnown, Set<String> added}) first =
        compareFollowEpisodes(
          known: const <String>{},
          current: work,
          initialized: false,
        );
    expect(first.nextKnown, <String>{'e1'});
    expect(first.added, isEmpty);

    final ({Set<String> nextKnown, Set<String> added}) second =
        compareFollowEpisodes(
          known: first.nextKnown,
          current: work,
          initialized: true,
        );
    expect(second.added, isEmpty);
    expect(second.nextKnown, <String>{'e1'});
  });

  test('rule, calendar, event and exception types are exported', () {
    final FollowBook book = FollowBook.empty();
    final FollowWork work = (
      id: 'w1',
      title: '示例剧',
      subtitle: null,
      ended: false,
      episodes: <FollowEpisode>[],
    );
    final FollowWorkSummary summary = summarizeFollowWork(
      work: work,
      book: book,
    );
    expect(summary.target.kind, isA<FollowContinueKind>());
    expect(summary.target.reason, isA<FollowChoiceReason>());
    expect(summary.effectiveStatus, FollowStatus.wantToWatch);

    final FollowCalendar calendar = buildFollowCalendar(
      works: <FollowWork>[work],
      book: book,
      now: DateTime(2026, 12, 18),
    );
    expect(calendar.days, hasLength(7));
    expect(calendar.unscheduledWorks, hasLength(1));

    final ({FollowBook book, Set<String> added, List<FollowUpdateEvent> events})
    scan = scanFollowUpdates(
      book: book,
      work: work,
      now: DateTime(2026, 12, 18),
    );
    expect(scan.added, isEmpty);
    expect(scan.events, isEmpty);

    const FollowUpdateEvent event = FollowUpdateEvent(
      workId: 'w1',
      episodeId: 'e1',
      detectedAt: 1,
    );
    expect(
      book.recordUpdateEvents(<FollowUpdateEvent>[event]).updateEvents,
      hasLength(1),
    );
    expect(
      const FollowBookFormatException('x'),
      isA<FollowBookFormatException>(),
    );
    expect(
      const FollowBookValidationException('x'),
      isA<FollowBookValidationException>(),
    );
    expect(normalizeFollowGroupName('  a   b '), 'a b');
  });
}
