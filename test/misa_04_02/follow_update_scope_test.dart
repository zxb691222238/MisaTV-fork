// MISA-04-02 A1：追更检查的跨档案写入边界。
//
// 覆盖：检查中切档/切回、检查中并发改组与改名、FollowBook 写入挂起时切档、
// 失败/空收藏后可重试。目标是生产入口 checkFavoriteUpdates，不手改内部状态。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(
  key: 'siteA',
  name: '甲源',
  type: 0,
  api: 'https://a.example/api',
);

class _DelayedDetailSource extends SourceService {
  _DelayedDetailSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final List<Completer<VodDetail?>> requests = [];

  @override
  Future<VodDetail?> detail(SourceBean site, String id, {String name = ''}) {
    final completer = Completer<VodDetail?>();
    requests.add(completer);
    return completer.future;
  }
}

Future<({AppState app, _DelayedDetailSource source})> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _DelayedDetailSource(http);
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
  return (app: app, source: source);
}

FavoriteItem _favorite({String title = '甲标题'}) => FavoriteItem(
  key: 'siteA|X',
  name: '合成剧',
  createdAt: 1,
  updatedAt: 1,
  sourceKey: 'siteA',
  sourceName: '甲源',
  vodId: 'X',
  title: title,
  remarks: '更新至16集',
);

VodDetail _detail({int count = 16}) => VodDetail(
  id: 'X',
  name: '合成剧',
  remarks: '更新至$count集',
  sourceKey: 'siteA',
  flags: const ['A'],
  episodes: {
    'A': [for (var i = 1; i <= count; i++) Episode(name: '第$i集', url: 'A$i')],
  },
);

String _workId(AppState app) => playbackWorkKey(
  subscriptionKey: app.activeProfileId ?? '',
  sourceKey: 'siteA',
  vodId: 'X',
);

Future<Completer<VodDetail?>> _nextRequest(
  _DelayedDetailSource source,
  int index,
) async {
  for (var i = 0; i < 300; i++) {
    if (source.requests.length > index) return source.requests[index];
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('检查没有发起详情请求');
}

Future<void> _waitFor(bool Function() predicate) async {
  for (var i = 0; i < 300; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('等待条件超时');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('检查中切到乙再切回甲：旧结果丢弃，切回不复活', () async {
    final env = await _makeApp();
    final app = env.app;
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    app.favorites = [_favorite(title: '甲标题')];
    await app.store.saveFavorites(app.favorites);
    final adminId = app.activeViewerId;

    final check = app.checkFavoriteUpdates(force: true);
    final request = await _nextRequest(env.source, 0);
    // 请求挂起时切乙，再切回甲；旧任务已绑定甲，但它开始时的代次已失效。
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    app.favorites = [_favorite(title: '乙标题')];
    await app.store.saveFavorites(app.favorites);
    expect(await app.switchViewerMember(adminId), isTrue);
    expect(app.favorites.single.title, '甲标题');
    request.complete(_detail());
    expect(await check, 0);

    expect(app.favorites.single.updateSignature, isEmpty);
    expect(app.favorites.single.hasUpdate, isFalse);
    expect(app.favoriteChecking, isFalse);
    expect(app.loadFollowBook().hasBaseline(_workId(app)), isFalse);
  });

  test('检查中并发改组/改名：提交后都保留', () async {
    final env = await _makeApp();
    final app = env.app;
    app.favorites = [_favorite()];
    final workId = _workId(app);

    final check = app.checkFavoriteUpdates(force: true);
    final request = await _nextRequest(env.source, 0);
    var book = app.loadFollowBook().createGroup(id: 'g1', name: '追更');
    expect(await app.persistFollowBook(book), isTrue);
    await app.updateFavorite('siteA|X', title: '检查中改名', note: '检查中备注');

    request.complete(_detail());
    expect(await check, 0);
    final after = app.loadFollowBook();
    expect(after.groupById('g1')?.name, '追更');
    expect(after.hasBaseline(workId), isTrue);
    expect(app.favorites.single.title, '检查中改名');
    expect(app.favorites.single.note, '检查中备注');
  });

  test('FollowBook 写入挂起时切档：只写原成员槽位，不串乙', () async {
    final env = await _makeApp();
    final app = env.app;
    app.favorites = [_favorite()];
    final adminId = app.activeViewerId;
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );

    final gate = Completer<void>();
    var paused = false;
    app.store.debugWriteHook = (key, write) async {
      if (!paused && key.contains(LocalStore.kFollowBooks)) {
        paused = true;
        await gate.future;
      }
      return write();
    };

    final check = app.checkFavoriteUpdates(force: true);
    final request = await _nextRequest(env.source, 0);
    request.complete(_detail());
    await _waitFor(() => paused);
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    gate.complete();
    expect(await check, 0);

    // 原归属槽位有基线；乙的槽位与收藏都没有被写入。
    final adminBook = app.followBookForSession(
      adminId,
      app.activeProfileId ?? '',
    );
    expect(adminBook.hasBaseline(_workId(app)), isTrue);
    app.store.debugWriteHook = null;
    expect(app.favorites, isEmpty);
    expect(
      app
          .followBookForSession(
            const ViewerId('viewer-b'),
            app.activeProfileId ?? '',
          )
          .hasBaseline(_workId(app)),
      isFalse,
    );
  });

  test('批量标记失败回滚整批，重试成功', () async {
    final env = await _makeApp();
    final app = env.app;
    final workId = _workId(app);
    final e1 = '$workId|S1E1|vunknown';
    final e2 = '$workId|S1E2|vunknown';

    var writes = 0;
    app.store.debugWriteHook = (key, write) async {
      if (key.contains(LocalStore.kEpisodeWatchStates)) {
        writes++;
        if (writes == 2) return false;
      }
      return write();
    };
    expect(
      await app.applyFollowWatchedChanges(workId, {e1: true, e2: true}),
      isFalse,
    );
    var records = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(records.containsKey(e1), isFalse);
    expect(records.containsKey(e2), isFalse);

    app.store.debugWriteHook = null;
    expect(
      await app.applyFollowWatchedChanges(workId, {e1: true, e2: true}),
      isTrue,
    );
    records = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(records[e1]!.status, EpisodeWatchStatus.watched);
    expect(records[e2]!.status, EpisodeWatchStatus.watched);
  });

  test('空收藏直接返回，失败/切档后可再次刷新', () async {
    final env = await _makeApp();
    final app = env.app;
    expect(await app.checkFavoriteUpdates(force: true), 0);
    expect(app.favoriteChecking, isFalse);

    app.favorites = [_favorite()];
    final check = app.checkFavoriteUpdates(force: true);
    final request = await _nextRequest(env.source, 0);
    request.completeError(TimeoutException('模拟超时'));
    expect(await check, 0);
    expect(app.favoriteChecking, isFalse);

    final retry = app.checkFavoriteUpdates(force: true);
    final second = await _nextRequest(env.source, 1);
    second.complete(_detail());
    expect(await retry, 0);
    expect(app.loadFollowBook().hasBaseline(_workId(app)), isTrue);
  });
}
