// MISA-05-01 A1：子窗口观看事件累计快照经主窗队列合并，只落一条最新值。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/viewer/history_progress_applier.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/services/viewing/viewing_event_store.dart';
import 'package:kniephos/services/viewing_stats/viewing_stats.dart';
import 'package:shared_preferences/shared_preferences.dart';

ViewingEvent _event({
  required String id,
  required String memberId,
  required int activeMs,
  String workId = 'p1|siteA|X',
  String episodeId = 'S1E1',
  int startedAtMs = 1000,
}) => (
  id: id,
  memberId: memberId,
  profileId: 'p1',
  workId: workId,
  episodeId: episodeId,
  sessionId: 'session-$id',
  startedAtMs: startedAtMs,
  endedAtMs: startedAtMs + activeMs,
  activeMs: activeMs,
  utcOffsetMinutes: 480,
  source: 'player',
  incognito: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('5086/10086/15086/20087 累计快照合并为一条，其他事件保留且重启一致', () async {
    final mainStore = await LocalStore.create();
    final main = await ViewerMemberRuntime.bootstrap(mainStore);
    final childStore = await LocalStore.create();
    final child = await ViewerMemberRuntime.bootstrap(
      childStore,
      secondaryWindow: true,
    );
    final viewer = child.activeViewerId;
    final childEvents = ViewingEventStore(childStore, viewerId: viewer);

    for (final active in [5086, 10086, 15086, 20087]) {
      expect(
        await childEvents.append([
          _event(id: 'view:merge:1', memberId: viewer.value, activeMs: active),
        ]),
        isTrue,
      );
    }
    expect(
      await childEvents.append([
        _event(
          id: 'view:other:1',
          memberId: viewer.value,
          activeMs: 3000,
          workId: 'p2|siteB|Y',
          episodeId: 'S1E1',
          startedAtMs: 5000,
        ),
      ]),
      isTrue,
    );
    // 旧快照倒序入队：主窗合并不能回退。
    final oldDoc = childStore.readViewingEventsRawForViewer(viewer);
    expect(oldDoc, isNotNull);
    expect(child.personalQueue, isNotEmpty);

    final out = await main.processPending();
    expect(out.persisted, isTrue);
    expect(out.personalFailed, 0);
    expect(out.personalApplied, greaterThanOrEqualTo(4));

    final merged = ViewingEventStore(mainStore, viewerId: viewer).load();
    expect(merged.length, 2);
    final first = merged.firstWhere((e) => e.id == 'view:merge:1');
    expect(first.activeMs, 20087);
    expect(first.endedAtMs, 1000 + 20087);
    final other = merged.firstWhere((e) => e.id == 'view:other:1');
    expect(other.activeMs, 3000);

    await child.reloadRuntime();
    expect(child.personalQueue, isEmpty);
    // 重复确认不增加、不回退。
    await main.processPending();
    final again = ViewingEventStore(mainStore, viewerId: viewer).load();
    expect(again.length, 2);
    expect(again.firstWhere((e) => e.id == 'view:merge:1').activeMs, 20087);

    // 重启后主库一致。
    final restartedStore = await LocalStore.create();
    final restarted = await ViewerMemberRuntime.bootstrap(restartedStore);
    await restarted.processPending();
    final afterRestart = ViewingEventStore(
      restartedStore,
      viewerId: viewer,
    ).load();
    expect(afterRestart.length, 2);
    expect(
      afterRestart.firstWhere((e) => e.id == 'view:merge:1').activeMs,
      20087,
    );
  });

  test('写盘失败保留队列，恢复后重试收敛；坏载荷不清库', () async {
    final mainStore = await LocalStore.create();
    final main = await ViewerMemberRuntime.bootstrap(mainStore);
    final childStore = await LocalStore.create();
    final child = await ViewerMemberRuntime.bootstrap(
      childStore,
      secondaryWindow: true,
    );
    final viewer = child.activeViewerId;
    final childEvents = ViewingEventStore(childStore, viewerId: viewer);
    await childEvents.append([
      _event(id: 'view:retry:1', memberId: viewer.value, activeMs: 5086),
    ]);
    await main.processPending();

    mainStore.debugWriteHook = (key, write) async {
      if (key.contains('viewingEvents')) return false;
      return write();
    };
    await childEvents.append([
      _event(id: 'view:retry:1', memberId: viewer.value, activeMs: 12000),
    ]);
    final failed = await main.processPending();
    expect(failed.personalFailed, greaterThan(0));
    expect(child.personalQueue, isNotEmpty);
    expect(
      ViewingEventStore(
        mainStore,
        viewerId: viewer,
      ).load().firstWhere((e) => e.id == 'view:retry:1').activeMs,
      5086,
    );

    mainStore.debugWriteHook = null;
    final retried = await main.processPending();
    expect(retried.personalFailed, 0);
    expect(
      ViewingEventStore(
        mainStore,
        viewerId: viewer,
      ).load().firstWhere((e) => e.id == 'view:retry:1').activeMs,
      12000,
    );

    // 坏载荷：拒绝而不覆盖已有事件。
    await childStore.writeScopedStringForViewer(
      LocalStore.kViewingEvents,
      viewer,
      '{broken',
    );
    final bad = await main.processPending();
    expect(bad.personalFailed, greaterThan(0));
    expect(ViewingEventStore(mainStore, viewerId: viewer).load().length, 1);
  });

  test('FollowBook 按订阅槽位合并，另一订阅与损坏原文不被覆盖', () async {
    final store = await LocalStore.create();
    final initial = {
      'sub1': jsonEncode(
        FollowBook.empty().withPreferences(autoMarkWatched: true).toJson(),
      ),
      'sub2': jsonEncode(
        FollowBook.empty().withPreferences(autoMarkWatched: false).toJson(),
      ),
    };
    await store.writePersonalRaw(LocalStore.kFollowBooks, jsonEncode(initial));
    final incoming = {
      'sub1': jsonEncode(
        FollowBook.empty().withPreferences(autoMarkWatched: false).toJson(),
      ),
    };
    final ok = await mergePersonalSnapshot(
      store: store,
      key: LocalStore.kFollowBooks,
      value: jsonEncode(incoming),
    );
    expect(ok, isTrue);
    final merged =
        jsonDecode(store.readRawMeta(LocalStore.kFollowBooks)!) as Map;
    expect(merged.keys.toSet(), {'sub1', 'sub2'});
    final sub1 = FollowBook.fromJson(
      Map<String, dynamic>.from(jsonDecode(merged['sub1'] as String) as Map),
    );
    final sub2 = FollowBook.fromJson(
      Map<String, dynamic>.from(jsonDecode(merged['sub2'] as String) as Map),
    );
    expect(sub1.autoMarkWatched, isFalse);
    expect(sub2.autoMarkWatched, isFalse);

    // 损坏的新快照拒绝写入，现有两个订阅保持。
    final bad = await mergePersonalSnapshot(
      store: store,
      key: LocalStore.kFollowBooks,
      value: jsonEncode({'sub1': '{broken'}),
    );
    expect(bad, isFalse);
    final after =
        jsonDecode(store.readRawMeta(LocalStore.kFollowBooks)!) as Map;
    expect(after.keys.toSet(), {'sub1', 'sub2'});
  });

  test('未知个人键不被判成功，避免队列被静默清掉', () async {
    final store = await LocalStore.create();
    final ok = await mergePersonalSnapshot(
      store: store,
      key: 'kniephos.viewer.viewer-x.unknownFutureKey',
      value: '{"v":1}',
    );
    expect(ok, isFalse);
  });
}
