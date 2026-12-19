// MISA-04-02 A 侧 C 接入：明确许可门禁、成员完整备份事务、观看事件持久化。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/content_filter.dart';
import 'package:kniephos/services/family_profiles/family_allowances.dart';
import 'package:kniephos/services/family_profiles/member_backup.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_backup_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/services/viewing/viewing_event_store.dart';
import 'package:kniephos/services/viewing_stats/viewing_stats.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(
  key: 'siteA',
  name: '甲源',
  type: 0,
  api: 'https://a.example/api',
);

const _vod = VodItem(
  id: 'X',
  name: '合成剧',
  sourceKey: 'siteA',
  sourceName: '甲源',
);

Future<AppState> _app() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(),
    PySpiderService(),
    JarSpiderService(http: http),
  );
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final runtime = await ViewerMemberRuntime.bootstrap(store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return app;
}

Future<ViewerId> _child(AppState app) async {
  final id = ViewerId('viewer-child');
  expect(
    await app.createViewerMember(
      id: id.value,
      displayName: '小童',
      kind: ViewerKind.child,
      maxRating: 10,
      allowSearch: false,
      allowDownloads: false,
    ),
    isNotNull,
  );
  expect(await app.switchViewerMember(id), isTrue);
  return id;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('明确许可只放宽未知分级，不越过搜索/下载/关键词限制', () async {
    final app = await _app();
    app.activeProfileId = 'sub1';
    final child = await _child(app);
    const other = VodItem(
      id: 'X',
      name: '合成剧',
      sourceKey: 'siteB',
      sourceName: '乙源',
    );
    expect(app.familyAllowsVod(_vod, surface: 'history'), isFalse);

    final book = FamilyAllowanceBook.empty().grant((
      memberId: child.value,
      profileId: app.activeProfileId ?? '',
      workId: 'siteA|X',
      grantedAtMs: 1,
    ));
    await app.store.writeRawMeta(
      AppState.kFamilyAllowanceStoreKey,
      jsonEncode(book.toJson()),
    );
    app.refreshFamilyVisibility();
    expect(app.familyAllowsVod(_vod, surface: 'history'), isTrue);
    // 明确许可不放开被关闭的搜索/下载。
    expect(app.familyAllowsVod(_vod, surface: 'search'), isFalse);
    expect(app.familyAllowsVod(_vod, surface: 'download'), isFalse);
    // 同名不同站点不继承。
    expect(app.familyAllowsVod(other, surface: 'history'), isFalse);

    // 关键词命中优先于许可。
    await app.setContentFilter(
      ContentFilterSettings(
        enabled: true,
        keywords: const ['合成'],
        passwordHash: hashContentFilterPassword('2468'),
      ),
    );
    expect(app.familyAllowsVod(_vod, surface: 'history'), isFalse);
  });

  test('成员完整备份：导出非当前成员、重复导入去重、错成员拒绝、失败回滚', () async {
    final app = await _app();
    final admin = app.activeViewerId;
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    const viewerB = ViewerId('viewer-b');

    // 给乙准备数据（当前仍在甲，显式写乙）。
    await app.store.writeFavoritesForViewer(viewerB, [
      const FavoriteItem(
        key: 'siteA|X',
        name: '合成剧',
        createdAt: 1,
        updatedAt: 2,
        sourceKey: 'siteA',
        sourceName: '甲源',
        vodId: 'X',
      ),
    ]);
    await app.store.writeHistoryRawForViewer(viewerB, [
      const HistoryItem(
        key: 'siteA|X',
        name: '合成剧',
        updatedAt: 2,
        sourceKey: 'siteA',
        vodId: 'X',
        episodeName: '第2集',
        positionMs: 1000,
        durationMs: 2000,
      ),
    ]);
    final watch = EpisodeWatchStateStore(app.store, viewerId: viewerB);
    await watch.markWatchedManual(
      key: 'v|siteA|X|S1E2|vunknown',
      durationMs: 2000,
    );
    await VideoBookmarkStore(app.store, viewerId: viewerB).add(
      const VideoBookmark(
        id: 'bm1',
        workKey: 'v|siteA|X',
        episodeKey: 'v|siteA|X|S1E2|vunknown',
        episodeName: '第2集',
        positionMs: 500,
        durationMs: 2000,
        label: '书签',
        createdAtMs: 5,
      ),
    );
    await ViewingEventStore(app.store, viewerId: viewerB).append([
      (
        id: 'e1',
        memberId: 'viewer-b',
        profileId: '',
        workId: 'v|siteA|X',
        episodeId: 'S1E2',
        sessionId: 's1',
        startedAtMs: 1000,
        endedAtMs: 11000,
        activeMs: 10000,
        utcOffsetMinutes: 480,
        source: 'player',
        incognito: false,
      ),
    ]);

    final service = MemberBackupService(app.store);
    final doc = service.build(viewerB);
    expect(doc.memberId, 'viewer-b');
    expect(doc.favorites.length, 1);
    expect(doc.history.length, 1);
    expect(doc.episodeStates.length, 1);
    expect(doc.bookmarks.length, 1);
    expect(doc.viewingEvents.length, 1);
    final encoded = jsonEncode(doc.toJson());
    expect(encoded, isNot(contains('"url"')));
    expect(encoded, isNot(contains('"headers"')));

    // 恢复到同一成员：重复导入不增加条目。
    final first = await service.restore(doc, target: viewerB);
    expect(first.ok, isTrue);
    final second = await service.restore(doc, target: viewerB);
    expect(second.ok, isTrue);
    expect(app.store.loadFavoritesForViewer(viewerB).length, 1);
    expect(app.store.loadHistoryForViewer(viewerB).length, 1);
    expect(
      EpisodeWatchStateStore(app.store, viewerId: viewerB).load().length,
      1,
    );
    expect(
      VideoBookmarkStore(app.store, viewerId: viewerB).loadAll().length,
      1,
    );
    expect(ViewingEventStore(app.store, viewerId: viewerB).load().length, 1);

    // 真实文件写出 → 新隔离存储读回 → 解析 → 恢复。
    final dir = await Directory.systemTemp.createTemp('misatv_member_backup_');
    final file = File('${dir.path}/member-b.json');
    await file.writeAsString(jsonEncode(doc.toJson()));
    final parsed = MemberBackupDocument.parse(
      jsonDecode(await file.readAsString()),
      expectedMemberId: 'viewer-b',
    );
    expect(parsed.ok, isTrue);
    final fresh = await _app();
    await fresh.createViewerMember(id: 'viewer-b', displayName: '乙');
    final freshResult = await MemberBackupService(fresh.store)
        .restore(parsed.document!, target: viewerB);
    expect(freshResult.ok, isTrue);
    expect(fresh.store.loadFavoritesForViewer(viewerB).length, 1);
    expect(fresh.store.loadHistoryForViewer(viewerB).length, 1);
    expect(
      EpisodeWatchStateStore(fresh.store, viewerId: viewerB).load().length,
      1,
    );
    expect(
      VideoBookmarkStore(fresh.store, viewerId: viewerB).loadAll().length,
      1,
    );
    expect(ViewingEventStore(fresh.store, viewerId: viewerB).load().length, 1);
    await dir.delete(recursive: true);

    // 错成员拒绝。
    final wrong = await service.restore(doc, target: admin);
    expect(wrong.ok, isFalse);

    // 故障注入：任一写入失败则整批回滚。
    final before = app.store.loadFavoritesForViewer(viewerB);
    app.store.debugWriteHook = (key, write) async {
      if (key.contains('episodeWatchStates')) return false;
      return write();
    };
    await app.store.writeFavoritesForViewer(viewerB, const []);
    final failed = await service.restore(doc, target: viewerB);
    expect(failed.ok, isFalse);
    expect(app.store.loadFavoritesForViewer(viewerB), isEmpty);
    app.store.debugWriteHook = null;
    await app.store.writeFavoritesForViewer(viewerB, before);
  });

  test('观看事件按成员去重，汇总不因重复导入增加', () async {
    final app = await _app();
    final store = ViewingEventStore(app.store, viewerId: app.activeViewerId);
    final event = (
      id: 'v1',
      memberId: app.activeViewerId.value,
      profileId: '',
      workId: 'v|siteA|X',
      episodeId: 'S1E1',
      sessionId: 's1',
      startedAtMs: 1000,
      endedAtMs: 11000,
      activeMs: 10000,
      utcOffsetMinutes: 480,
      source: 'player',
      incognito: false,
    );
    expect(await store.append([event]), isTrue);
    expect(await store.append([event]), isTrue);
    final events = store.load();
    expect(events.length, 1);
    final summary = ViewingStats.summarize(
      events: events,
      memberId: app.activeViewerId.value,
      year: DateTime.fromMillisecondsSinceEpoch(
        1000 + 480 * 60000,
        isUtc: true,
      ).year,
    );
    expect(summary.totalActiveMs, 10000);
    expect(summary.countedEvents, 1);
  });
}
