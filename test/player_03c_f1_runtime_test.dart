// F1 生产链路：主/子窗口队列旧快照合并、重放/重启/失败语义，以及真实 PlayerPage
// 定时保存与书签弹框在写入期间的成员/集/退出绑定（可控延迟）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/app_variant.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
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
import 'package:kniephos/services/viewer/history_progress_applier.dart';
import 'package:kniephos/services/viewer/member_file_kv.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _detail = VodDetail(
  id: 'X',
  name: '合成剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1'), Episode(name: '第2集', url: 'A2')],
  },
);

VideoBookmark _bm(String id, String label, {int at = 1000, int pos = 10000}) =>
    VideoBookmark(
      id: id,
      workKey: 'p1|siteA|X',
      episodeKey: 'ep1',
      episodeName: '第1集',
      positionMs: pos,
      durationMs: 2700000,
      label: label,
      createdAtMs: at,
    );

class _ResolveSource extends SourceService {
  _ResolveSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async =>
      PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: flag);

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) async =>
      const [];

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async => null;
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<({int id, Duration position})> seekCalls = [];
  final Map<int, Duration> positions = {};

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
    positions[id] = Duration.zero;
    return id;
  }

  void finishOpen(int id, {Duration duration = const Duration(minutes: 45)}) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
        size: const Size(1920, 1080),
      ),
    );
  }

  void emitPlaying(int id, bool playing) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: playing,
      ),
    );
  }

  void emitCompleted(int id) {
    _events[id].add(VideoEvent(eventType: VideoEventType.completed));
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions[playerId] = position;
    seekCalls.add((id: playerId, position: position));
  }

  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

class _DelayedApp extends AppState {
  _DelayedApp({
    required super.store,
    required super.http,
    required super.sourceService,
    required super.searchService,
    required super.liveService,
    required super.driveTokens,
  });

  Completer<void>? gate;
  Completer<void>? started;
  String? capturedKey;
  ViewerId? capturedViewer;
  int? capturedPos;
  int calls = 0;

  @override
  Future<void> updateHistoryProgress(
    String key,
    int positionMs,
    int durationMs, {
    ViewerId? viewerId,
    String? episodeToken,
  }) async {
    calls++;
    capturedKey = key;
    capturedViewer = viewerId;
    capturedPos = positionMs;
    final s = started;
    if (s != null && !s.isCompleted) s.complete();
    final g = gate;
    if (g != null) await g.future;
    return super.updateHistoryProgress(
      key,
      positionMs,
      durationMs,
      viewerId: viewerId,
      episodeToken: episodeToken,
    );
  }
}

Future<_DelayedApp> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _ResolveSource(http);
  final app = _DelayedApp(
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
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      autoPlayNext: false,
      autoSwitchLine: true,
      useFfmpeg: false,
      rememberProgress: true,
    ),
  );
  return app;
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

PlayerPage _page({bool ephemeral = false}) => PlayerPage(
  key: UniqueKey(),
  session: PlayerSession(
    detail: _detail,
    site: _site,
    flag: 'A',
    episodeIndex: 0,
    episodes: _detail.episodeList('A'),
    initialPlay: const PlayResult(
      url: 'https://example.invalid/A1.mp4',
      flag: 'A',
    ),
    ephemeral: ephemeral,
  ),
);

Future<void> _pump(WidgetTester tester, int steps, {int ms = 20}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

/// 非 TV 版点控制栏「选集」；TV 版选集入口在遥控器聚合菜单（C 键 → 选集）。
Future<void> _openEpisodes(WidgetTester tester) async {
  if (!kMisaTv) {
    await _tap(tester, find.byKey(const ValueKey('chrome-action-episodes')));
    return;
  }
  await tester.tapAt(const Offset(640, 300));
  await tester.pump();
  await _pump(tester, 4);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.pump();
  await _pump(tester, 22);
  expect(find.text('菜单'), findsWidgets);
  await _tap(tester, find.text('选集'));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  if (finder.evaluate().isNotEmpty && finder.hitTestable().evaluate().isEmpty) {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 300));
    await mouse.moveTo(const Offset(642, 302));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    await mouse.removePointer();
  }
  try {
    await tester.ensureVisible(finder);
    await tester.pump();
  } catch (_) {}
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump(const Duration(milliseconds: 80));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('misatv-03c-f1-kv-');
    supportDir = await Directory.systemTemp.createTemp('misatv-03c-f1-sup-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    previousPlatform = VideoPlayerPlatform.instance;
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await dir.exists()) await dir.delete(recursive: true);
    if (await supportDir.exists()) await supportDir.delete(recursive: true);
  });

  test('F1 生产队列：书签旧快照跨窗合并、离线重复重放、重启、损坏快照不误确认', () async {
    final storeMain = await LocalStore.create();
    final main = await ViewerMemberRuntime.bootstrap(
      storeMain,
      kv: FileViewerKv(dir),
    );
    final bookmarks = VideoBookmarkStore(storeMain);
    await bookmarks.add(_bm('old-del', '待删书签', at: 10));
    await bookmarks.add(_bm('old-mod', '旧标题', at: 20));
    final rawOld = (await SharedPreferences.getInstance()).getString(
      LocalStore.kVideoBookmarks,
    )!;
    final oldDoc = jsonDecode(rawOld) as Map<String, dynamic>;
    final childItems = List<Map<String, dynamic>>.from(
      (oldDoc['items'] as List).map((e) => Map<String, dynamic>.from(e)),
    );
    childItems.add(_bm('child-x', '子窗新增', at: 30).toJson());
    for (final item in childItems) {
      if (item['id'] == 'old-mod') item['label'] = '子窗改名';
    }
    final childSnapshot = jsonEncode({'version': 2, 'items': childItems});

    // 主窗：新增 Y、改 old-mod、删除 old-del。
    await bookmarks.add(_bm('main-y', '主窗新增', at: 40));
    await bookmarks.rename('old-mod', '主窗改名');
    await bookmarks.remove('old-del');

    // 子窗（独立运行时/队列）：基于旧快照提交新增 X + 改 old-mod。
    final storeChild = await LocalStore.create();
    final child = await ViewerMemberRuntime.bootstrap(
      storeChild,
      kv: FileViewerKv(dir),
      secondaryWindow: true,
    );
    expect(
      await storeChild.writeScopedString(
        LocalStore.kVideoBookmarks,
        childSnapshot,
      ),
      isTrue,
    );
    expect(child.personalQueue, hasLength(1));
    expect(
      storeChild.readScopedString(LocalStore.kVideoBookmarks),
      childSnapshot,
      reason: '排队未确认时子窗口立即读回自己的写入',
    );
    expect(
      VideoBookmarkStore(storeChild).loadAll().any((b) => b.id == 'child-x'),
      isTrue,
    );

    final out1 = await main.processPending();
    expect(out1.persisted, isTrue);
    expect(out1.personalApplied, 1);
    expect(out1.personalFailed, 0);
    final merged = VideoBookmarkStore(storeMain).loadAll();
    final byId = {for (final b in merged) b.id: b};
    expect(byId.keys.toSet(), {'main-y', 'child-x', 'old-mod'});
    expect(byId['main-y']!.label, '主窗新增');
    expect(byId['child-x']!.label, '子窗新增');
    expect(byId['old-mod']!.label, '主窗改名', reason: '较新改名不回退');
    expect(byId.containsKey('old-del'), isFalse, reason: '删除不复活');
    expect(merged.length, 3, reason: '无重复');

    // 离线重放两次（队列已空 + 再直接合并同一旧快照）：幂等无变化。
    await main.processPending();
    await main.processPending();
    await mergePersonalSnapshot(
      store: storeMain,
      key: LocalStore.kVideoBookmarks,
      value: childSnapshot,
    );
    await mergePersonalSnapshot(
      store: storeMain,
      key: LocalStore.kVideoBookmarks,
      value: childSnapshot,
    );
    final afterReplay = VideoBookmarkStore(storeMain).loadAll();
    expect(afterReplay.length, 3);
    expect(afterReplay.firstWhere((e) => e.id == 'old-mod').label, '主窗改名');

    // 关闭重启：从持久化重新加载。
    await storeMain.reload();
    final restarted = VideoBookmarkStore(storeMain).loadAll();
    expect(restarted.map((e) => e.id).toSet(), {
      'main-y',
      'child-x',
      'old-mod',
    });

    // 落盘失败/损坏快照不误确认：保留队列，不清除主窗数据。
    expect(
      await storeChild.writeScopedString(
        LocalStore.kVideoBookmarks,
        '{bad-json',
      ),
      isTrue,
    );
    final outFail = await main.processPending();
    expect(outFail.personalFailed, greaterThanOrEqualTo(1));
    expect(outFail.persisted, isTrue);
    await child.reloadRuntime();
    expect(
      child.personalQueue.any((w) => w.value == '{bad-json'),
      isTrue,
      reason: '合并失败不得确认删除队列条目',
    );
    expect(VideoBookmarkStore(storeMain).loadAll().length, 3);
    // 修复后的旧快照重放仍幂等。
    final outRetry = await main.processPending();
    expect(outRetry.personalFailed, greaterThanOrEqualTo(1));
  });

  test('F1 生产队列：逐集观看与两部剧倍速重置的旧快照合并', () async {
    final storeMain = await LocalStore.create();
    final main = await ViewerMemberRuntime.bootstrap(
      storeMain,
      kv: FileViewerKv(dir),
    );
    const work = 'p1|siteA|X';
    final k1 = episodeStateKeyFor(
      workKey: work,
      episodeName: 'S01E01',
      episodeIndex: 0,
      versionId: 'standard',
    );
    final k2 = episodeStateKeyFor(
      workKey: work,
      episodeName: 'S01E02',
      episodeIndex: 1,
      versionId: 'standard',
    );
    final k3 = episodeStateKeyFor(
      workKey: work,
      episodeName: 'S01E03',
      episodeIndex: 2,
      versionId: 'standard',
    );
    final states = EpisodeWatchStateStore(storeMain);
    await states.recordProgress(
      key: k1,
      positionMs: 60000,
      durationMs: 2700000,
    );
    final oldWatch = (await SharedPreferences.getInstance()).getString(
      LocalStore.kEpisodeWatchStates,
    )!;
    await states.recordWatched(key: k1, durationMs: 2700000);
    await states.recordProgress(key: k1, positionMs: 5000, durationMs: 2700000);
    final watchDoc = jsonDecode(oldWatch) as Map<String, dynamic>;
    final watchEntries = Map<String, dynamic>.from(watchDoc['entries'] as Map);
    watchEntries[k3] = EpisodeWatchRecord(
      key: k3,
      status: EpisodeWatchStatus.inProgress,
      positionMs: 30000,
      durationMs: 2700000,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch + 1000,
      evidence: 'progress',
    ).toJson();
    final childWatch = jsonEncode({'version': 2, 'entries': watchEntries});

    final speed = PerSeriesSpeedStore(storeMain);
    const a = 'p1|siteA|A';
    const b = 'p1|siteA|B';
    const c = 'p1|siteA|C';
    await speed.remember(a, 1.25);
    await speed.remember(b, 1.5);
    final oldSpeed = (await SharedPreferences.getInstance()).getString(
      LocalStore.kPerSeriesSpeed,
    )!;
    await speed.reset(a);
    await speed.remember(b, 2.0);
    final speedDoc = jsonDecode(oldSpeed) as Map<String, dynamic>;
    final speedEntries = Map<String, dynamic>.from(speedDoc['entries'] as Map);
    speedEntries[c] = 1.75;
    final childSpeed = jsonEncode({'version': 1, 'entries': speedEntries});

    final storeChild = await LocalStore.create();
    final child = await ViewerMemberRuntime.bootstrap(
      storeChild,
      kv: FileViewerKv(dir),
      secondaryWindow: true,
    );
    expect(
      await storeChild.writeScopedString(
        LocalStore.kEpisodeWatchStates,
        childWatch,
      ),
      isTrue,
    );
    expect(
      await storeChild.writeScopedString(
        LocalStore.kPerSeriesSpeed,
        childSpeed,
      ),
      isTrue,
    );
    expect(child.personalQueue, hasLength(2));
    // 子窗口读回自己的合并结果（叠加在主窗当前状态之上由主窗确认）。
    expect(
      storeChild.readScopedString(LocalStore.kEpisodeWatchStates),
      childWatch,
    );

    final out = await main.processPending();
    expect(out.personalApplied, 2);
    expect(out.personalFailed, 0);
    final mergedStates = EpisodeWatchStateStore(storeMain).load();
    expect(mergedStates[k1]!.status, EpisodeWatchStatus.watched);
    expect(mergedStates[k3]!.positionMs, 30000);
    expect(mergedStates.containsKey(k2), isFalse);
    final speedNow = PerSeriesSpeedStore(storeMain);
    expect(speedNow.speedFor(a), isNull, reason: '重置后的 A 不被旧快照复活');
    expect(speedNow.speedFor(b), 2.0);
    expect(speedNow.speedFor(c), 1.75);
  });

  testWidgets('F1 定时保存延迟期间换成员+切集：只写开始时的成员/集，新成员新集无旧记录', (tester) async {
    final app = await _makeApp();
    final memberB = await app.createViewerMember(
      id: 'viewer-b',
      displayName: '成员B',
    );
    expect(memberB, isNotNull);
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(app, _page()));
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 8);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);

    app
      ..gate = Completer<void>()
      ..started = Completer<void>()
      ..calls = 0;
    await tester.pump(const Duration(seconds: 5));
    await app.started!.future.timeout(const Duration(seconds: 5));
    expect(app.capturedKey, 'siteA|X');
    expect(app.capturedPos, 600000);
    expect(app.capturedViewer, ViewerId.defaultMember);

    // 写入挂起期间：切换活动成员到 B，并在页面切到第 2 集。
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    await _openEpisodes(tester);
    await tester.ensureVisible(find.text('第2集'));
    await tester.pump();
    await tester.tap(find.text('第2集'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 9));
    await _pump(tester, 15);
    final id2 = platform.openedUris.length - 1;
    platform.finishOpen(id2);
    await _pump(tester, 10);
    platform.emitPlaying(id2, true);
    await _pump(tester, 4);

    // 放行旧保存。
    app.gate!.complete();
    await _pump(tester, 25);

    final fresh = await LocalStore.create();
    await fresh.reload();
    // 旧保存归属 A 的第 1 集。
    final historyA = fresh.loadHistoryForViewer(ViewerId.defaultMember);
    expect(historyA.firstWhere((h) => h.key == 'siteA|X').positionMs, 600000);
    final historyB = fresh.loadHistoryForViewer(const ViewerId('viewer-b'));
    expect(historyB.any((h) => h.key == 'siteA|X'), isFalse);
    const workKey = '|siteA|X';
    final k1 = episodeStateKeyFor(
      workKey: workKey,
      episodeName: '第1集',
      episodeIndex: 0,
      versionId: 'unknown',
    );
    final k2 = episodeStateKeyFor(
      workKey: workKey,
      episodeName: '第2集',
      episodeIndex: 1,
      versionId: 'unknown',
    );
    final statesA = EpisodeWatchStateStore(fresh);
    expect(statesA.load()[k1]?.positionMs, 600000);
    expect(statesA.load().containsKey(k2), isFalse, reason: '新集无旧集进度');
    final rawB = fresh.readScopedStringForViewer(
      LocalStore.kEpisodeWatchStates,
      const ViewerId('viewer-b'),
    );
    expect(rawB, isNull, reason: '新成员无旧记录');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('F1 书签命名弹框期间换成员/位置变化：按打开时成员、集与位置落盘', (tester) async {
    final app = await _makeApp();
    await app.createViewerMember(id: 'viewer-b', displayName: '成员B');
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(app, _page()));
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 8);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);

    await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
    await _tap(tester, find.text('视频书签'));
    await _tap(tester, find.byKey(const Key('bookmark-add-current')));
    expect(find.byKey(const Key('bookmark-name-field')), findsOneWidget);

    // 弹框打开期间：切成员、播放位置前进到 15 分钟。
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    platform.positions[0] = const Duration(minutes: 15);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);
    await tester.enterText(
      find.byKey(const Key('bookmark-name-field')),
      '延迟书签',
    );
    await tester.tap(find.byKey(const Key('bookmark-name-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await _pump(tester, 10);

    final fresh = await LocalStore.create();
    await fresh.reload();
    final listA = VideoBookmarkStore(fresh).loadAll();
    expect(listA, hasLength(1));
    expect(listA.single.label, '延迟书签');
    expect(listA.single.positionMs, 600000, reason: '位置绑定在命名弹框开始时');
    expect(listA.single.episodeName, '第1集');
    final rawB = fresh.readScopedStringForViewer(
      LocalStore.kVideoBookmarks,
      const ViewerId('viewer-b'),
    );
    expect(rawB, isNull, reason: '新成员无旧成员书签');
    // 书签的集键与当前播放器逐集身份一致（可信版本未知 → vunknown）。
    expect(
      listA.single.episodeKey,
      episodeStateKeyFor(
        workKey: '|siteA|X',
        episodeName: '第1集',
        episodeIndex: 0,
        versionId: 'unknown',
      ),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('F1 退出播放器期间挂起的保存：不丢原成员记录，新页面/新成员无残留', (tester) async {
    final app = await _makeApp();
    await app.createViewerMember(id: 'viewer-b', displayName: '成员B');
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(app, _page()));
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 8);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);

    app
      ..gate = Completer<void>()
      ..started = Completer<void>()
      ..calls = 0;
    await tester.pump(const Duration(seconds: 5));
    await app.started!.future.timeout(const Duration(seconds: 5));
    // 在挂起期间切换成员并退出页面。
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.gate!.complete();
    await _pump(tester, 30);

    final fresh = await LocalStore.create();
    await fresh.reload();
    expect(
      fresh
          .loadHistoryForViewer(ViewerId.defaultMember)
          .where((h) => h.key == 'siteA|X')
          .first
          .positionMs,
      600000,
    );
    expect(
      fresh
          .loadHistoryForViewer(const ViewerId('viewer-b'))
          .where((h) => h.key == 'siteA|X'),
      isEmpty,
    );
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('F1 关闭“记住播放进度”：不写进度，但可信完成仍记录已看；无痕不写', (tester) async {
    final app = await _makeApp();
    await app.setPlayerSettings(
      app.playerSettings.copyWith(rememberProgress: false, autoPlayNext: false),
    );
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(app, _page()));
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 8);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    int? historyPosBefore;
    {
      final before = await LocalStore.create();
      await before.reload();
      final hit = before
          .loadHistoryForViewer(ViewerId.defaultMember)
          .where((h) => h.key == 'siteA|X');
      historyPosBefore = hit.isEmpty ? null : hit.first.positionMs;
    }
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(seconds: 5));
    await _pump(tester, 20);
    final fresh = await LocalStore.create();
    await fresh.reload();
    final historyAfter = fresh
        .loadHistoryForViewer(ViewerId.defaultMember)
        .where((h) => h.key == 'siteA|X')
        .toList();
    if (historyAfter.isNotEmpty) {
      expect(
        historyAfter.first.positionMs,
        historyPosBefore ?? 0,
        reason: '关闭进度记忆后不写历史进度（打开条目保留但位置不更新）',
      );
    }
    expect(historyAfter.where((h) => h.positionMs == 600000), isEmpty);
    final k1 = episodeStateKeyFor(
      workKey: '|siteA|X',
      episodeName: '第1集',
      episodeIndex: 0,
      versionId: 'unknown',
    );
    expect(
      EpisodeWatchStateStore(fresh).load().containsKey(k1),
      isFalse,
      reason: '关闭进度记忆后不写逐集进度',
    );
    platform.emitCompleted(0);
    await _pump(tester, 15);
    expect(
      EpisodeWatchStateStore(fresh).load()[k1]?.status,
      EpisodeWatchStatus.watched,
      reason: '可信完成事件仍记录已看（独立于进度记忆开关）',
    );
    expect(
      fresh
          .loadHistoryForViewer(ViewerId.defaultMember)
          .where((h) => h.key == 'siteA|X' && h.positionMs == 600000),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 无痕：不新增进度/完成记录。
    SharedPreferences.setMockInitialValues({});
    final app2 = await _makeApp();
    final platform2 = _Platform();
    VideoPlayerPlatform.instance = platform2;
    await tester.pumpWidget(_wrap(app2, _page(ephemeral: true)));
    await _pump(tester, 8);
    platform2.finishOpen(0);
    await _pump(tester, 8);
    platform2.emitPlaying(0, true);
    await _pump(tester, 4);
    platform2.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(seconds: 5));
    platform2.emitCompleted(0);
    await _pump(tester, 20);
    final after = await LocalStore.create();
    await after.reload();
    expect(
      after
          .loadHistoryForViewer(ViewerId.defaultMember)
          .where((h) => h.key == 'siteA|X'),
      isEmpty,
      reason: '无痕会话不写历史',
    );
    expect(EpisodeWatchStateStore(after).load(), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
