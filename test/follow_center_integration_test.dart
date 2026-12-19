// MISA-04-01 A 侧 B 接入回归：
// 1) 作品快照只来自当前成员+订阅的收藏与真实观看状态；
// 2) 追剧批量标记直接写播放器共用的 EpisodeWatchStateStore；
// 3) FollowBook 按成员+订阅持久化，损坏原文不被覆盖；
// 4) 更新检查改用 compareFollowEpisodes：首次只建基线、备注/倒序不算更新、
//    双线路同一新集只记一次；
// 5) 追剧中心页面用真实 AppState 渲染收藏卡片。
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    as flutter_l10n
    show GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/follow_center/follow_host_store.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_store.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/detail_page.dart';
import 'package:kniephos/ui/pages/follow_center_page.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';
import 'package:material_ui/material_ui.dart';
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

FavoriteItem _favorite() => const FavoriteItem(
  key: 'siteA|X',
  name: '合成剧',
  createdAt: 1,
  updatedAt: 1,
  sourceKey: 'siteA',
  sourceName: '甲源',
  vodId: 'X',
  remarks: '更新至16集',
);

String _workId(AppState app) => playbackWorkKey(
  subscriptionKey: app.activeProfileId ?? '',
  sourceKey: 'siteA',
  vodId: 'X',
);

VodDetail _detail({
  required int count,
  String remarks = '',
  bool twoFlags = false,
  bool reversed = false,
}) {
  final flags = twoFlags ? const ['A', 'B'] : const ['A'];
  return VodDetail(
    id: 'X',
    name: '合成剧',
    remarks: remarks,
    sourceKey: 'siteA',
    flags: flags,
    episodes: {
      for (final flag in flags)
        flag: () {
          final list = [
            for (var i = 1; i <= count; i++)
              Episode(name: '第$i集', url: '$flag$i'),
          ];
          return reversed ? list.reversed.toList() : list;
        }(),
    },
  );
}

Future<void> _completeNext(
  _DelayedDetailSource source,
  VodDetail? detail, {
  int index = 0,
}) async {
  for (var i = 0; i < 200 && source.requests.length <= index; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(source.requests.length, greaterThan(index));
  source.requests[index].complete(detail);
}

class _CatalogScript {
  _CatalogScript(this.responses);

  final List<VodDetail?> responses;
  int calls = 0;

  Future<VodDetail?> fetch(SourceBean site, String vodId, String name) async {
    final index = calls++;
    if (index < responses.length) return responses[index];
    return responses.isEmpty ? null : responses.last;
  }
}

FavoriteItem _favoriteWith({
  String remarks = '更新至17集',
  String vodId = 'X',
  String name = '合成剧',
}) => FavoriteItem(
  key: 'siteA|$vodId',
  name: name,
  createdAt: 1,
  updatedAt: 1,
  sourceKey: 'siteA',
  sourceName: '甲源',
  vodId: vodId,
  remarks: remarks,
);

VodDetail _twoLineDetail({
  int count = 17,
  String remarks = '更新至17集',
  bool withSeasonConflict = false,
}) {
  final lineA = <Episode>[
    for (var i = 1; i <= count; i++) Episode(name: '第$i集', url: 'A$i'),
  ];
  final lineB = <Episode>[
    for (var i = count; i >= 1; i--) Episode(name: '第$i集', url: 'B$i'),
    if (withSeasonConflict) const Episode(name: '第二季 第1集', url: 'B-S2E1'),
  ];
  return VodDetail(
    id: 'X',
    name: '合成剧',
    remarks: remarks,
    sourceKey: 'siteA',
    flags: const <String>['A', 'B'],
    episodes: <String, List<Episode>>{'A': lineA, 'B': lineB},
  );
}

/// Fresh detail whose line A now has episode 17 at index 0 (source reordered).
VodDetail _detailWith17First() {
  return VodDetail(
    id: 'X',
    name: '合成剧',
    remarks: '更新至17集',
    sourceKey: 'siteA',
    flags: const <String>['A', 'B'],
    episodes: <String, List<Episode>>{
      'A': <Episode>[
        const Episode(name: '第17集', url: 'A17'),
        for (var i = 1; i <= 16; i++) Episode(name: '第$i集', url: 'A$i'),
      ],
      'B': <Episode>[
        for (var i = 1; i <= 17; i++) Episode(name: '第$i集', url: 'B$i'),
      ],
    },
  );
}

Future<void> _markWatchedRange(
  AppState app,
  String workId,
  int from,
  int to,
) async {
  final watch = EpisodeWatchStateStore(app.store, viewerId: app.activeViewerId);
  for (var i = from; i <= to; i++) {
    await watch.markWatchedManual(key: '$workId|S-E$i|vunknown');
  }
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      flutter_l10n.GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: home,
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('作品快照只来自当前成员+订阅的收藏与观看状态', () async {
    final app = (await _makeApp()).app;
    app.favorites = [_favorite()];
    final workId = _workId(app);
    final store = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    );
    final e1 = '$workId|S1E1|vunknown';
    final e2 = '$workId|S1E2|vunknown';
    final e3 = '$workId|S1E3|vunknown';
    await store.markWatchedManual(key: e1);
    await store.markUnwatched(key: e2);
    await store.recordProgress(key: e3, positionMs: 60000, durationMs: 120000);

    final works = app.buildFollowWorks();
    expect(works.length, 1);
    expect(works.single.id, workId);
    expect(works.single.title, '合成剧');
    expect(works.single.episodes.map((e) => e.label), ['第1集', '第2集', '第3集']);
    expect(works.single.episodes[0].watched, isTrue);
    expect(works.single.episodes[1].watched, isFalse);
    expect(works.single.episodes[2].watched, isFalse);
    expect(works.single.episodes[2].positionMs, 60000);
    expect(works.single.episodes.every((e) => e.trusted), isTrue);
    expect(works.single.episodes.every((e) => e.available), isTrue);

    // 另一成员的收藏与观看状态都不串档。
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    expect(app.buildFollowWorks(), isEmpty);
  });

  test('追剧批量标记与撤销直接写播放器共用观看状态', () async {
    final app = (await _makeApp()).app;
    app.favorites = [_favorite()];
    final workId = _workId(app);
    final e1 = '$workId|S1E1|vunknown';
    final e2 = '$workId|S1E2|vunknown';

    expect(
      await app.applyFollowWatchedChanges(workId, {e1: true, e2: false}),
      isTrue,
    );
    var records = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(records[e1]!.status, EpisodeWatchStatus.watched);
    expect(records[e2]!.status, EpisodeWatchStatus.unwatched);
    expect(records[e2]!.manualUnwatchedAtMs, greaterThan(0));
    var works = app.buildFollowWorks();
    expect(works.single.episodes.firstWhere((e) => e.id == e1).watched, isTrue);

    // 撤销到未知：写显式 unknown，旧窗口重放不会把它当未看覆盖。
    expect(await app.applyFollowWatchedChanges(workId, {e1: null}), isTrue);
    records = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(records[e1]!.status, EpisodeWatchStatus.unknown);
    works = app.buildFollowWorks();
    expect(works.single.episodes.firstWhere((e) => e.id == e1).watched, isNull);
  });

  test('FollowBook 按成员+订阅持久化，损坏原文不被覆盖', () async {
    final app = (await _makeApp()).app;
    final book = FollowBook.empty().withPreferences(
      autoMarkWatched: false,
      autoArchiveEnded: true,
    );
    expect(await app.persistFollowBook(book), isTrue);
    final loaded = app.loadFollowBook();
    expect(loaded.autoMarkWatched, isFalse);
    expect(loaded.autoArchiveEnded, isTrue);
    expect(app.followBookCorrupt, isFalse);

    // 损坏原文：加载标记损坏，保存被拒绝，磁盘内容保持原样。
    await app.store.writeScopedString(LocalStore.kFollowBooks, '{broken');
    expect(app.loadFollowBook().autoMarkWatched, isTrue);
    expect(app.followBookCorrupt, isTrue);
    expect(await app.persistFollowBook(book), isFalse);
    expect(app.store.readScopedString(LocalStore.kFollowBooks), '{broken');

    // 另一成员是独立命名空间，看不到默认成员的 book。
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    expect(app.loadFollowBook().autoArchiveEnded, isFalse);
    expect(app.followBookCorrupt, isFalse);
  });

  test('更新检查使用可信基线：首次只建基线，备注/倒序不算，双线路新集只记一次', () async {
    final env = await _makeApp();
    final app = env.app;
    app.favorites = [_favorite()];
    final workId = _workId(app);

    var future = app.checkFavoriteUpdates(force: true);
    await _completeNext(
      env.source,
      _detail(count: 16, remarks: '更新至16集'),
      index: 0,
    );
    expect(await future, 0);
    expect(app.favorites.single.hasUpdate, isFalse);
    expect(app.loadFollowBook().hasBaseline(workId), isTrue);

    // 只改备注 + 倒序：不是新增。
    future = app.checkFavoriteUpdates(force: true);
    await _completeNext(
      env.source,
      _detail(count: 16, remarks: '更新至16集（顺序调整）', reversed: true),
      index: 1,
    );
    expect(await future, 0);
    expect(app.favorites.single.hasUpdate, isFalse);

    // 两条线路同时加第 17 集：只算一次新增，并留下一个上新事件。
    future = app.checkFavoriteUpdates(force: true);
    await _completeNext(
      env.source,
      _detail(count: 17, remarks: '更新至17集', twoFlags: true),
      index: 2,
    );
    expect(await future, 1);
    expect(app.favorites.single.hasUpdate, isTrue);
    final book = app.loadFollowBook();
    final events = book.updateEvents
        .where((e) => e.workId == workId)
        .toList(growable: false);
    expect(events.length, 1);
    expect(events.single.episodeId.endsWith('E17'), isTrue);
  });

  test('FollowBook 随设置备份导出与恢复', () async {
    final app = (await _makeApp()).app;
    final book = FollowBook.empty().withPreferences(
      autoMarkWatched: false,
      autoArchiveEnded: true,
    );
    expect(await app.persistFollowBook(book), isTrue);
    final backup = app.buildBackupData();
    expect((backup['followBooks'] ?? '').toString(), isNotEmpty);

    // 清空后按备份里的原始文档恢复：追剧偏好回来。
    await app.store.writeScopedString(LocalStore.kFollowBooks, '{}');
    expect(app.loadFollowBook().autoArchiveEnded, isFalse);
    expect(
      await app.store.writeFollowBooksDocRaw(backup['followBooks'].toString()),
      isTrue,
    );
    expect(app.loadFollowBook().autoMarkWatched, isFalse);
    expect(app.loadFollowBook().autoArchiveEnded, isTrue);
  });

  testWidgets('追剧中心页面用真实收藏与观看状态渲染卡片', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favorite()];
    final workId = _workId(app);
    await EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).markWatchedManual(key: '$workId|S1E1|vunknown');

    await tester.pumpWidget(_wrap(app, const FollowCenterPage()));
    await tester.pumpAndSettle();
    expect(find.text('追剧中心'), findsWidgets);
    expect(find.byKey(ValueKey('follow-card-$workId')), findsOneWidget);
    expect(find.text('合成剧'), findsWidgets);
  });

  testWidgets('B1 第17集可见，双线路顺序相反，点第17集提交精确 PlayerSession', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    await _markWatchedRange(app, workId, 1, 16);

    final script = _CatalogScript(<VodDetail?>[
      _twoLineDetail(),
      _twoLineDetail(),
    ]);
    final sessions = <PlayerSession>[];
    await tester.pumpWidget(
      _wrap(
        app,
        FollowCenterPage(
          key: const ValueKey<String>('page-b1'),
          catalogFetcher: script.fetch,
          playerLauncher: (context, appState, session) async {
            sessions.add(session);
          },
          clock: () => DateTime(2026, 12, 18, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('follow-card-$workId')), findsOneWidget);

    // 列表里能看到第 17 集，且双线路同集只出现一次。
    await tester.tap(find.byKey(ValueKey('follow-episodes-$workId')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('follow-episode-row-S-E17')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('follow-episode-row-S-E16')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('follow-episode-row-S-E17')),
      findsOneWidget,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('follow-episode-play-S-E17')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('follow-episode-play-S-E17')));
    await tester.pumpAndSettle();

    // 实际提交给播放器的是精确线路 + 集索引，而不是 autoPlay 旧下标。
    expect(sessions.length, 1);
    final session = sessions.single;
    expect(session.flag, 'A');
    expect(session.episodeIndex, 16);
    expect(session.episodes.length, 17);
    expect(session.episodes[16].name, '第17集');
    expect(session.startPositionMs, 0);
    expect(session.versionId, isNull);
    expect(find.byType(DetailPage), findsNothing);
  });

  testWidgets('B1 续播：索引按重新获取的详情重算，续播位置准确', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    await _markWatchedRange(app, workId, 1, 16);
    final watch = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    );
    await watch.recordProgress(
      key: '$workId|S-E17|vunknown',
      positionMs: 45000,
      durationMs: 120000,
    );

    // 首次加载 A 线第17集在末尾（索引16）；点击时重新获取的详情里 A 线把
    // 第17集排到了最前（索引0），必须用新详情重新核对，不能沿用旧下标。
    final script = _CatalogScript(<VodDetail?>[
      _twoLineDetail(),
      _detailWith17First(),
    ]);
    final sessions = <PlayerSession>[];
    await tester.pumpWidget(
      _wrap(
        app,
        FollowCenterPage(
          key: const ValueKey<String>('page-b1-resume'),
          catalogFetcher: script.fetch,
          playerLauncher: (context, appState, session) async {
            sessions.add(session);
          },
          clock: () => DateTime(2026, 12, 18, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ValueKey('follow-continue-$workId')));
    await tester.pumpAndSettle();
    expect(sessions.length, 1);
    final session = sessions.single;
    expect(session.flag, 'A');
    expect(session.episodeIndex, 0);
    expect(session.episodes[0].name, '第17集');
    expect(session.startPositionMs, 45000);
  });

  testWidgets('B2 同名不同季冲突进入详情手动选择，不自动播放', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至2集')];
    final workId = _workId(app);
    final conflict = _twoLineDetail(
      count: 2,
      remarks: '更新至2集',
      withSeasonConflict: true,
    );
    final script = _CatalogScript(<VodDetail?>[conflict, conflict]);
    final sessions = <PlayerSession>[];
    await tester.pumpWidget(
      _wrap(
        app,
        FollowCenterPage(
          key: const ValueKey<String>('page-b2-conflict'),
          catalogFetcher: script.fetch,
          playerLauncher: (context, appState, session) async {
            sessions.add(session);
          },
          clock: () => DateTime(2026, 12, 18, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ValueKey('follow-episodes-$workId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('follow-episode-play-S-E1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DetailPage), findsOneWidget);
    expect(sessions, isEmpty);
  });

  testWidgets('B2 打开时详情失败保留目录并提示，不启动播放器', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    await _markWatchedRange(app, workId, 1, 16);
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail(), null]);
    final sessions = <PlayerSession>[];
    await tester.pumpWidget(
      _wrap(
        app,
        FollowCenterPage(
          key: const ValueKey<String>('page-b2-stale'),
          catalogFetcher: script.fetch,
          playerLauncher: (context, appState, session) async {
            sessions.add(session);
          },
          clock: () => DateTime(2026, 12, 18, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ValueKey('follow-continue-$workId')));
    await tester.pumpAndSettle();
    expect(sessions, isEmpty);
    expect(find.byKey(const ValueKey('follow-launch-notice')), findsOneWidget);
    expect(find.text('当前详情暂不可用，请稍后重试'), findsOneWidget);

    // Remembered catalog is kept: episode 17 is still listed.
    await tester.tap(find.byKey(ValueKey('follow-episodes-$workId')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('follow-episode-row-S-E17')),
      findsOneWidget,
    );
  });

  testWidgets('B3 写入失败回滚不留半批；手动标记与撤销可用', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail()]);
    await tester.pumpWidget(
      _wrap(
        app,
        FollowCenterPage(
          key: const ValueKey<String>('page-b3-fail'),
          catalogFetcher: script.fetch,
          playerLauncher: (context, appState, session) async {},
          clock: () => DateTime(2026, 12, 18, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('follow-episodes-$workId')));
    await tester.pumpAndSettle();

    app.store.debugWriteHook = (key, write) async => false;
    await tester.tap(find.byKey(const ValueKey('follow-episode-toggle-S-E1')));
    await tester.pumpAndSettle();
    app.store.debugWriteHook = null;
    expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
    final scoped = FollowScopedStore(app.store);
    expect(
      scoped.loadWatchRecords(app.activeViewerId)['$workId|S-E1|vunknown'],
      isNull,
    );

    // Retry succeeds and writes one canonical record.
    await tester.tap(find.byKey(const ValueKey('follow-episode-toggle-S-E1')));
    await tester.pumpAndSettle();
    expect(
      scoped
          .loadWatchRecords(app.activeViewerId)['$workId|S-E1|vunknown']!
          .status,
      EpisodeWatchStatus.watched,
    );

    // Close the episode sheet (the notice bar is behind its barrier), then
    // undo restores the previous (unknown) state.
    await tester.tap(find.byKey(const ValueKey('follow-episodes-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('follow-undo')));
    await tester.pumpAndSettle();
    expect(
      scoped
          .loadWatchRecords(app.activeViewerId)['$workId|S-E1|vunknown']!
          .status,
      EpisodeWatchStatus.unknown,
    );
  });

  testWidgets('B3 保存中途切档：写入落在开始时档案，乙看不到甲的状态', (tester) async {
    final env = await _makeApp();
    final app = env.app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail()]);
    await tester.pumpWidget(
      _wrap(
        app,
        FollowCenterPage(
          key: const ValueKey<String>('page-b3-switch'),
          catalogFetcher: script.fetch,
          playerLauncher: (context, appState, session) async {},
          clock: () => DateTime(2026, 12, 18, 10),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final gate = Completer<bool>();
    String? hookedKey;
    app.store.debugWriteHook = (key, write) {
      hookedKey = key;
      return gate.future.then((ok) => ok ? write() : false);
    };

    await tester.tap(find.byKey(const ValueKey<String>('follow-new-group')));
    await tester.pump();
    final field = find.descendant(
      of: find.byKey(const ValueKey<String>('follow-group-input')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '周末');
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-group-confirm')),
    );
    await tester.pump();
    for (var i = 0; i < 30 && hookedKey == null; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(hookedKey, LocalStore.kFollowBooks);
    app.store.debugWriteHook = null;

    // Switch to member B while A's write is still in flight.
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    app.favorites = [_favoriteWith(vodId: 'Y', name: '乙剧', remarks: '更新至1集')];
    await tester.pump();
    await tester.pump();

    gate.complete(true);
    await tester.pumpAndSettle();

    // A's book was written into A's slot only; B's slot stays empty.
    final defaultRaw = app.store.readScopedStringForViewer(
      LocalStore.kFollowBooks,
      const ViewerId('viewer-default'),
    );
    expect(defaultRaw, isNotNull);
    expect(defaultRaw, contains('周末'));
    expect(
      app.store.readScopedStringForViewer(
        LocalStore.kFollowBooks,
        const ViewerId('viewer-b'),
      ),
      isNull,
    );
    // UI shows B's work and never A's group.
    expect(find.text('乙剧'), findsWidgets);
    expect(find.text('周末'), findsNothing);
  });

  testWidgets('B4 提醒：默认关闭，开启后新事件只送达一次，点击走同一播放路径', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    final scope = app.followScope;
    final bridge = FakeFollowNotificationBridge();
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail()]);
    final sessions = <PlayerSession>[];
    DateTime now() => DateTime(2026, 12, 18, 10);

    Widget page(String key) => FollowCenterPage(
      key: ValueKey<String>(key),
      catalogFetcher: script.fetch,
      playerLauncher: (context, appState, session) async {
        sessions.add(session);
      },
      notificationBridge: bridge,
      clock: now,
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-a')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    expect(find.text('本地提醒：已关闭'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-enabled')),
    );
    await tester.pumpAndSettle();
    expect(find.text('本地提醒：已开启'), findsOneWidget);
    await tester.tap(
      find.byKey(ValueKey<String>('follow-reminder-sub-$workId')),
    );
    await tester.pumpAndSettle();
    expect(find.text('已订阅'), findsOneWidget);

    // A trusted new episode is detected after reminders were enabled.
    final scoped = FollowScopedStore(app.store);
    expect(
      await scoped.saveBook(
        viewer: app.activeViewerId,
        profileId: app.activeProfileId ?? '',
        book: FollowBook.empty().recordUpdateEvents(<FollowUpdateEvent>[
          FollowUpdateEvent(
            workId: workId,
            episodeId: 'S-E17',
            detectedAt: 1000,
          ),
        ]),
      ),
      isTrue,
    );

    // Reopen the page (fresh state) so the new event is visible.
    await tester.pumpWidget(_wrap(app, page('page-b4-b')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    expect(find.text('待发提醒：1 条 · 已送达：0 条'), findsOneWidget);

    // Clicking the pending reminder uses the same launch path as cards.
    final reminderKey = FollowReminderState.reminderKey(
      scope: scope,
      workId: workId,
      episodeToken: 'S-E17',
    );
    await tester.tap(
      find.byKey(ValueKey<String>('follow-reminder-pending-$reminderKey')),
    );
    await tester.pumpAndSettle();
    expect(sessions.length, 1);
    expect(sessions.single.flag, 'A');
    expect(sessions.single.episodeIndex, 16);
    expect(sessions.single.episodes[16].name, '第17集');

    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-deliver')),
    );
    await tester.pumpAndSettle();
    expect(bridge.shown.length, 1);
    expect(bridge.payloads.single.episodeToken, 'S-E17');
    expect(bridge.payloads.single.workId, workId);
    expect(find.textContaining('已送达 1 条系统通知'), findsOneWidget);
    final stored = FollowReminderStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(stored.delivered.containsKey(reminderKey), isTrue);

    // A second tap on deliver does not post a duplicate.
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-deliver')),
    );
    await tester.pumpAndSettle();
    expect(bridge.shown.length, 1);
  });

  testWidgets('B4 提醒：权限未开启只显示应用内提示，不投递系统通知', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    final bridge = FakeFollowNotificationBridge(
      permissionValue: FollowNotificationPermission.denied,
    );
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail()]);

    Widget page(String key) => FollowCenterPage(
      key: ValueKey<String>(key),
      catalogFetcher: script.fetch,
      playerLauncher: (context, appState, session) async {},
      notificationBridge: bridge,
      clock: () => DateTime(2026, 12, 18, 10),
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-denied-a')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-enabled')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('follow-reminder-sub-$workId')),
    );
    await tester.pumpAndSettle();

    await FollowScopedStore(app.store).saveBook(
      viewer: app.activeViewerId,
      profileId: app.activeProfileId ?? '',
      book: FollowBook.empty().recordUpdateEvents(<FollowUpdateEvent>[
        FollowUpdateEvent(workId: workId, episodeId: 'S-E17', detectedAt: 1000),
      ]),
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-denied-b')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    expect(find.text('待发提醒：1 条 · 已送达：0 条'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-reminders-hint')),
      findsOneWidget,
    );
    expect(find.textContaining('通知权限未开启'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-deliver')),
    );
    await tester.pumpAndSettle();
    expect(bridge.shown, isEmpty);
    final stored = FollowReminderStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(stored.delivered, isEmpty);
  });

  testWidgets('B4 提醒：系统通知失败不记成功；恢复前台补查后送达', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    final bridge = FakeFollowNotificationBridge();
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail()]);

    Widget page(String key) => FollowCenterPage(
      key: ValueKey<String>(key),
      catalogFetcher: script.fetch,
      playerLauncher: (context, appState, session) async {},
      notificationBridge: bridge,
      clock: () => DateTime(2026, 12, 18, 10),
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-resume-a')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-enabled')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('follow-reminder-sub-$workId')),
    );
    await tester.pumpAndSettle();
    await FollowScopedStore(app.store).saveBook(
      viewer: app.activeViewerId,
      profileId: app.activeProfileId ?? '',
      book: FollowBook.empty().recordUpdateEvents(<FollowUpdateEvent>[
        FollowUpdateEvent(workId: workId, episodeId: 'S-E17', detectedAt: 1000),
      ]),
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-resume-b')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();

    // The OS rejects the notification: never recorded as delivered.
    bridge.accept = false;
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-deliver')),
    );
    await tester.pumpAndSettle();
    expect(bridge.shown, isEmpty);
    expect(find.textContaining('系统通知未送达'), findsOneWidget);
    expect(
      FollowReminderStore(
        app.store,
        viewerId: app.activeViewerId,
      ).load().delivered,
      isEmpty,
    );

    // App reopened: re-check permission and deliver the pending reminder.
    bridge.accept = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(bridge.shown.length, 1);
    expect(find.textContaining('重新打开后补查：已送达 1 条'), findsOneWidget);
  });

  testWidgets('B4 提醒：切档取消旧档案通知，乙档案提醒默认关闭', (tester) async {
    final app = (await _makeApp()).app;
    app.favorites = [_favoriteWith(remarks: '更新至17集')];
    final workId = _workId(app);
    final defaultScope = app.followScope;
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    final bridge = FakeFollowNotificationBridge();
    final script = _CatalogScript(<VodDetail?>[_twoLineDetail()]);

    Widget page(String key) => FollowCenterPage(
      key: ValueKey<String>(key),
      catalogFetcher: script.fetch,
      playerLauncher: (context, appState, session) async {},
      notificationBridge: bridge,
      clock: () => DateTime(2026, 12, 18, 10),
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-scope-a')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-enabled')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('follow-reminder-sub-$workId')),
    );
    await tester.pumpAndSettle();
    await FollowScopedStore(app.store).saveBook(
      viewer: app.activeViewerId,
      profileId: app.activeProfileId ?? '',
      book: FollowBook.empty().recordUpdateEvents(<FollowUpdateEvent>[
        FollowUpdateEvent(workId: workId, episodeId: 'S-E17', detectedAt: 1000),
      ]),
    );

    await tester.pumpWidget(_wrap(app, page('page-b4-scope-b')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-deliver')),
    );
    await tester.pumpAndSettle();
    expect(bridge.shown.length, 1);

    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    app.favorites = [_favoriteWith(vodId: 'Y', name: '乙剧', remarks: '更新至1集')];
    await tester.pumpAndSettle();
    expect(
      bridge.cancelled.any((key) => key.startsWith('$defaultScope\u0000')),
      isTrue,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-entry')),
    );
    await tester.pumpAndSettle();
    expect(find.text('本地提醒：已关闭'), findsOneWidget);
    expect(find.text('待发提醒：0 条 · 已送达：0 条'), findsOneWidget);
  });
}
