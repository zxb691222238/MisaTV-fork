// F4 倒计时取消/权限/最多切一集；F5 逐集身份/版本/成员；F6 宽桌面右侧抽屉与焦点/Esc。
import 'dart:async';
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
import 'package:kniephos/services/player/player_kernel_hooks.dart';
import 'package:kniephos/services/player/subtitle_offset_files.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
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
  flags: ['A', 'B'],
  episodes: {
    'A': [
      Episode(name: '第1集', url: 'A1'),
      Episode(name: '第2集', url: 'A2'),
      Episode(name: '第3集', url: 'A3'),
    ],
    'B': [
      Episode(name: '第1集', url: 'B1'),
      Episode(name: '第2集', url: 'B2'),
      Episode(name: '第3集', url: 'B3'),
    ],
  },
);

const _seasonDetail = VodDetail(
  id: 'X',
  name: '两季剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [
      Episode(name: 'S01E16', url: 'E16S1'),
      Episode(name: 'S02E16', url: 'E16S2'),
    ],
  },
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

  void finishOpen(
    int id, {
    Duration duration = const Duration(minutes: 45),
    Size size = const Size(1920, 1080),
  }) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
        size: size,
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

Future<AppState> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _ResolveSource(http);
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
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      autoPlayNext: true,
      autoSwitchLine: true,
      useFfmpeg: false,
      rememberProgress: true,
      immersiveMode: false,
    ),
  );
  return app;
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

PlayerPage _page({
  VodDetail detail = _detail,
  String flag = 'A',
  int episodeIndex = 0,
  String? versionId,
  ViewerId? viewerId,
}) {
  final eps = detail.episodeList(flag);
  return PlayerPage(
    key: UniqueKey(),
    session: PlayerSession(
      detail: detail,
      site: _site,
      flag: flag,
      episodeIndex: episodeIndex,
      episodes: eps,
      initialPlay: PlayResult(
        url: 'https://example.invalid/${eps[episodeIndex].url}.mp4',
        flag: flag,
      ),
      versionId: versionId,
      viewerId: viewerId,
    ),
  );
}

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
  if (finder.evaluate().isEmpty || finder.hitTestable().evaluate().isEmpty) {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 300));
    await mouse.moveTo(const Offset(642, 302));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await mouse.removePointer();
  }
  try {
    await tester.ensureVisible(finder);
    await tester.pump();
  } catch (_) {}
  if (finder.evaluate().isEmpty) {
    // 控制栏隐藏时点击画面唤出（仅在悬停无效时）。
    await tester.tapAt(const Offset(640, 300));
    await tester.pump();
    await _pump(tester, 6);
  }
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump(const Duration(milliseconds: 80));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-03c-f456-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          switch (call.method) {
            case 'isMaximized':
            case 'isFullScreen':
            case 'isMinimized':
            case 'isPreventClose':
            case 'isSkipTaskbar':
              return false;
            case 'getSize':
            case 'getPosition':
              return <double>[0, 0];
            case 'getBounds':
              return <String, double>{
                'x': 0,
                'y': 0,
                'width': 1280,
                'height': 800,
              };
            default:
              return null;
          }
        });
    previousPlatform = VideoPlayerPlatform.instance;
    PlayerKernelHooks.debugSetExternalSubtitle = null;
    PlayerKernelHooks.debugSnapshot = null;
    PlayerKernelHooks.debugSetProperty = null;
    SubtitleOffsetFiles.resetHooks();
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    PlayerKernelHooks.debugSetExternalSubtitle = null;
    PlayerKernelHooks.debugSnapshot = null;
    PlayerKernelHooks.debugSetProperty = null;
    SubtitleOffsetFiles.resetHooks();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
    if (await supportDir.exists()) {
      try {
        await supportDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  // ---------- F4 倒计时 ----------
  testWidgets('F4 片尾倒计时取消后真正完成不重启；权限撤销后到点不切集', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final app = await _makeApp();
    await app.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 0,
      outro: 60,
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

    // 到达片尾点（45min - 60s），真实片尾事件触发倒计时。
    platform.positions[0] = const Duration(minutes: 44, milliseconds: 500);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 5);
    expect(find.byKey(const Key('next-countdown-overlay')), findsOneWidget);
    await _tap(tester, find.byKey(const Key('next-countdown-cancel')));
    expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);

    // 取消后真正完成事件到达并推进超过原倒计时时间：不得重启或切集。
    platform.emitCompleted(0);
    await tester.pump(const Duration(seconds: 7));
    await _pump(tester, 10);
    expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
    expect(platform.openedUris.length, 1, reason: '取消后本次播放不重启倒计时');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 权限在倒计时途中撤销：到点前重验，不切集。
    SharedPreferences.setMockInitialValues({});
    final app2 = await _makeApp();
    await app2.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 0,
      outro: 60,
    );
    final platform2 = _Platform();
    VideoPlayerPlatform.instance = platform2;
    await tester.pumpWidget(_wrap(app2, _page()));
    await _pump(tester, 8);
    platform2.finishOpen(0);
    await _pump(tester, 8);
    platform2.emitPlaying(0, true);
    await _pump(tester, 4);
    platform2.positions[0] = const Duration(minutes: 44, milliseconds: 500);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 5);
    expect(find.byKey(const Key('next-countdown-overlay')), findsOneWidget);
    // 途中关闭自动连播。
    await app2.setPlayerSettings(
      app2.playerSettings.copyWith(autoPlayNext: false),
    );
    await _tap(tester, find.byKey(const Key('next-countdown-play-now')));
    await tester.pump(const Duration(seconds: 7));
    await _pump(tester, 10);
    expect(platform2.openedUris.length, 1, reason: '立即播放前重验权限，已关闭连播不切集');
    expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('F4 片尾与完成同时到达/手切/小窗/一起看变观众：每次最多切一集且取消安全', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    Future<_Platform> openWithOutro(AppState app) async {
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);
      platform.positions[0] = const Duration(minutes: 44, milliseconds: 500);
      await tester.pump(const Duration(milliseconds: 1200));
      await _pump(tester, 5);
      expect(find.byKey(const Key('next-countdown-overlay')), findsOneWidget);
      return platform;
    }

    // 1) 片尾倒计时 + 完成同时到达：只切一集。
    SharedPreferences.setMockInitialValues({});
    final app1 = await _makeApp();
    await app1.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 0,
      outro: 60,
    );
    final p1 = await openWithOutro(app1);
    p1.emitCompleted(0);
    // 5 秒倒计时结束 + 旧控制器释放等待（假平台 dispose 不返回，走 8 秒限时）。
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 9));
    await _pump(tester, 15);
    expect(p1.openedUris.length, 2, reason: '同时到达只切到第2集一次');
    expect(p1.openedUris.last, contains('A2'));
    p1.finishOpen(1);
    await _pump(tester, 10);
    p1.emitPlaying(1, true);
    await tester.pump(const Duration(seconds: 7));
    await _pump(tester, 10);
    expect(p1.openedUris.length, 2, reason: '旧会话不触发新一集再次自动切换');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 2) 倒计时中手动切集：取消倒计时，不重复切。
    SharedPreferences.setMockInitialValues({});
    final app2 = await _makeApp();
    await app2.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 0,
      outro: 60,
    );
    final p2 = await openWithOutro(app2);
    await _openEpisodes(tester);
    await tester.ensureVisible(find.text('第2集'));
    await tester.pump();
    await tester.tap(find.text('第2集'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 9));
    await _pump(tester, 12);
    expect(p2.openedUris.length, 2);
    expect(p2.openedUris.last, contains('A2'));
    await tester.pump(const Duration(seconds: 7));
    await _pump(tester, 10);
    expect(p2.openedUris.length, 2, reason: '手切只切一次，旧倒计时不追加');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 3) 进入小窗：不可见时安全取消，不在后台切集。
    SharedPreferences.setMockInitialValues({});
    final app3 = await _makeApp();
    await app3.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 0,
      outro: 60,
    );
    final p3 = await openWithOutro(app3);
    await _tap(tester, find.byTooltip('小窗播放（始终置顶）'));
    expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
    await tester.pump(const Duration(seconds: 7));
    await _pump(tester, 10);
    expect(p3.openedUris.length, 1, reason: '小窗中不可见倒计时已安全取消');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 4) 一起看房主变观众：倒计时途中角色变化，到点不得自动切集。
    SharedPreferences.setMockInitialValues({});
    final app4 = await _makeApp();
    await app4.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 0,
      outro: 60,
    );
    app4.watchParty
      ..hosting = true
      ..joined = false;
    final p4 = await openWithOutro(app4);
    app4.watchParty
      ..hosting = false
      ..joined = true;
    await tester.pump(const Duration(seconds: 7));
    await _pump(tester, 10);
    expect(p4.openedUris.length, 1, reason: '观众无权限自动切下一集');
    expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  // ---------- F5 逐集身份与版本 ----------
  testWidgets('F5 两季第16集/同片长不同剪辑/成员甲乙：已看、进度、书签与字幕偏移互相隔离', (tester) async {
    final app = await _makeApp();
    final memberB = await app.createViewerMember(
      id: 'viewer-b',
      displayName: '成员乙',
    );
    expect(memberB, isNotNull);
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    // 字幕文件与内核调用记录：用受控文件替身记录偏移副本内容（真实文件写入另有专项用例）。
    const subtitlePath = 'C:/virtual/sub.srt';
    const sourceSubtitleText = '1\n00:00:01,000 --> 00:00:02,000\n第一句\n';
    final virtualFiles = <String, String>{};
    var virtualSeq = 0;
    SubtitleOffsetFiles.debugReadText = (path) async =>
        path == subtitlePath ? sourceSubtitleText : null;
    SubtitleOffsetFiles
        .debugWriteShifted = (shifted, offsetMs, originalName) async {
      final path = 'memory://shifted/${++virtualSeq}_${offsetMs}_$originalName';
      virtualFiles[path] = shifted;
      return path;
    };
    final appliedPaths = <String>[];
    PlayerKernelHooks.debugSetExternalSubtitle = (_, path) {
      appliedPaths.add(path);
    };
    await app.savePlayerSubtitleChoice('siteA|X', '2', {
      'mode': 'local',
      'path': subtitlePath,
    });
    app.subtitleChoices = app.store.loadSubtitleChoices();
    expect(app.playerSubtitleChoiceFor('siteA|X', '2')?['path'], subtitlePath);
    const workKey = '|siteA|X';
    final standardKey = episodeStateKeyFor(
      workKey: workKey,
      episodeName: 'S02E16',
      episodeIndex: 1,
      versionId: 'standard',
    );
    final directorKey = episodeStateKeyFor(
      workKey: workKey,
      episodeName: 'S02E16',
      episodeIndex: 1,
      versionId: 'director',
    );
    final season1Key = episodeStateKeyFor(
      workKey: workKey,
      episodeName: 'S01E16',
      episodeIndex: 0,
      versionId: 'standard',
    );
    expect(standardKey, isNot(directorKey));
    // 预置：标准版 S02E16 字幕偏移 +500，导演剪辑版 -250。
    final offsetA = SubtitleOffsetStore(
      app.store,
      viewerId: ViewerId.defaultMember,
    );
    await offsetA.setOffset(
      SubtitleOffsetStore.keyFor(
        resource: 'siteA|X',
        episode: '2',
        versionId: 'standard',
      ),
      500,
    );
    await offsetA.setOffset(
      SubtitleOffsetStore.keyFor(
        resource: 'siteA|X',
        episode: '2',
        versionId: 'director',
      ),
      -250,
    );

    // 成员甲（默认）播放标准版 S02E16：完成 → 只记该集该版本已看。
    await tester.pumpWidget(
      _wrap(
        app,
        _page(detail: _seasonDetail, episodeIndex: 1, versionId: 'standard'),
      ),
    );
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 10);
    await _pump(tester, 10);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    // 自动恢复外挂字幕时按标准版偏移 +500 生成偏移副本。
    var tempPaths = appliedPaths.where((p) => p != subtitlePath).toList();
    expect(tempPaths, isNotEmpty);
    expect(
      virtualFiles[tempPaths.last],
      contains('00:00:01,500 --> 00:00:02,500'),
    );
    expect(sourceSubtitleText, contains('00:00:01,000 --> 00:00:02,000'));
    expect(virtualFiles.containsKey(subtitlePath), isFalse, reason: '不改写源字幕');
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(seconds: 5));
    await _pump(tester, 15);
    platform.emitCompleted(0);
    await _pump(tester, 15);
    final fresh1 = await LocalStore.create();
    await fresh1.reload();
    expect(
      EpisodeWatchStateStore(fresh1).load()[standardKey]?.status,
      EpisodeWatchStatus.watched,
    );
    expect(
      EpisodeWatchStateStore(fresh1).load().containsKey(season1Key),
      isFalse,
      reason: '同剧两季第16集互不迁移',
    );
    expect(
      EpisodeWatchStateStore(fresh1).load().containsKey(directorKey),
      isFalse,
    );
    // 书签（标准版）：记录片长 45 分钟。
    final bookmarkKey = episodeWatchKeyFor(
      workKey: workKey,
      episode: const Episode(name: 'S02E16', url: 'E16S2'),
      index: 1,
      versionId: 'standard',
    ).key;
    await tester.runAsync(
      () => VideoBookmarkStore(fresh1).add(
        VideoBookmark(
          id: 'bm-standard',
          workKey: workKey,
          episodeKey: bookmarkKey,
          episodeName: 'S02E16',
          positionMs: 600000,
          durationMs: 2700000,
          label: '标准版书签',
          createdAtMs: 1000,
        ),
      ),
    );
    expect(bookmarkKey, standardKey);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 同成员甲播放同片长的导演剪辑版：不得凭时长相同迁移已看/进度/偏移。
    final pDir = _Platform();
    VideoPlayerPlatform.instance = pDir;
    appliedPaths.clear();
    await tester.pumpWidget(
      _wrap(
        app,
        _page(detail: _seasonDetail, episodeIndex: 1, versionId: 'director'),
      ),
    );
    await _pump(tester, 8);
    pDir.finishOpen(0);
    await _pump(tester, 10);
    await _pump(tester, 10);
    pDir.emitPlaying(0, true);
    await _pump(tester, 6);
    tempPaths = appliedPaths.where((p) => p != subtitlePath).toList();
    expect(tempPaths, isNotEmpty);
    expect(
      virtualFiles[tempPaths.last],
      contains('00:00:00,750 --> 00:00:01,750'),
      reason: '导演剪辑版使用自己的 -250ms 偏移',
    );
    final fresh2 = await LocalStore.create();
    await fresh2.reload();
    expect(
      EpisodeWatchStateStore(fresh2).load().containsKey(directorKey),
      isFalse,
    );
    expect(
      EpisodeWatchStateStore(fresh2)
          .statusOf(key: directorKey, trustedIdentity: true),
      EpisodeWatchStatus.unwatched,
      reason: '显式可信版本无记录为未看，不继承标准版已看',
    );
    // 跨版本书签仍可见，跳转前必须确认（即使片长相同）。
    await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
    await _tap(tester, find.text('视频书签'));
    expect(find.text('标准版书签'), findsWidgets, reason: '旧/他版本剪辑书签仍可见');
    await _tap(tester, find.byKey(const ValueKey('bookmark-jump-bm-standard')));
    expect(find.text('时间轴可能不同'), findsOneWidget, reason: '同片长跨版本也要确认');
    pDir.seekCalls.clear();
    await _tap(tester, find.byKey(const Key('bookmark-jump-confirm')));
    expect(
      pDir.seekCalls.any((e) => e.position.inMilliseconds == 600000),
      isTrue,
    );
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 成员乙（viewer-b）：标准版同集同版本无甲的数据；偏移独立（0）。
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    final freshB = await LocalStore.create();
    await freshB.reload();
    expect(
      EpisodeWatchStateStore(
        freshB,
        viewerId: const ViewerId('viewer-b'),
      ).load().containsKey(standardKey),
      isFalse,
      reason: '乙无甲的已看记录',
    );
    expect(
      SubtitleOffsetStore(
        freshB,
        viewerId: const ViewerId('viewer-b'),
      ).offsetMsFor(
        SubtitleOffsetStore.keyFor(
          resource: 'siteA|X',
          episode: '2',
          versionId: 'standard',
        ),
      ),
      0,
      reason: '乙的字幕偏移为 0，不继承甲',
    );
    // 乙设置自己的字幕选择与偏移后，重新打开只读乙的设置。
    await app.savePlayerSubtitleChoice('siteA|X', '2', {
      'mode': 'local',
      'path': subtitlePath,
    });
    app.subtitleChoices = app.store.loadSubtitleChoices();
    await SubtitleOffsetStore(
      app.store,
      viewerId: const ViewerId('viewer-b'),
    ).setOffset(
      SubtitleOffsetStore.keyFor(
        resource: 'siteA|X',
        episode: '2',
        versionId: 'standard',
      ),
      100,
    );
    final pB = _Platform();
    VideoPlayerPlatform.instance = pB;
    appliedPaths.clear();
    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          detail: _seasonDetail,
          episodeIndex: 1,
          versionId: 'standard',
          viewerId: const ViewerId('viewer-b'),
        ),
      ),
    );
    await _pump(tester, 8);
    pB.finishOpen(0);
    await _pump(tester, 10);
    await _pump(tester, 10);
    tempPaths = appliedPaths.where((p) => p != subtitlePath).toList();
    expect(tempPaths, isNotEmpty);
    expect(
      virtualFiles[tempPaths.last],
      contains('00:00:01,100 --> 00:00:02,100'),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('F5 无可信版本：不默认合并 standard，状态保持未知', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await LocalStore.create();
    final unknown = episodeWatchKeyFor(
      workKey: '|siteA|X',
      episode: const Episode(name: 'S02E16', url: 'E16S2'),
      index: 1,
    );
    final standard = episodeWatchKeyFor(
      workKey: '|siteA|X',
      episode: const Episode(name: 'S02E16', url: 'E16S2'),
      index: 1,
      versionId: 'standard',
    );
    expect(unknown.key, isNot(standard.key));
    expect(unknown.trusted, isFalse, reason: '无可信版本时身份不可信，保持未知');
    expect(standard.trusted, isTrue);
    final states = EpisodeWatchStateStore(store);
    expect(
      states.statusOf(key: unknown.key, trustedIdentity: unknown.trusted),
      EpisodeWatchStatus.unknown,
    );
    await states.recordWatched(key: standard.key, durationMs: 2700000);
    expect(
      states.statusOf(key: unknown.key, trustedIdentity: unknown.trusted),
      EpisodeWatchStatus.unknown,
      reason: '标准版已看不自动迁移到未知版本',
    );
  });

  // ---------- F6 宽桌面右侧抽屉 ----------
  testWidgets(
    'F6 宽桌面选集/线路从右侧抽屉展示、切换后焦点回原入口、Esc 逐层关闭',
    (tester) async {
      final app = await _makeApp();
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

      // 选集右侧抽屉。
      await _tap(tester, find.byKey(const ValueKey('chrome-action-episodes')));
      await tester.pump(const Duration(milliseconds: 400));
      final drawer = find.byKey(const ValueKey('player-side-drawer'));
      expect(drawer, findsOneWidget, reason: '宽桌面选集使用右侧抽屉');
      final rect = tester.getRect(drawer);
      expect(rect.right, closeTo(1280, 1), reason: '抽屉贴右侧');
      expect(rect.left, greaterThan(700), reason: '抽屉从右侧滑入而非底部面板');
      expect(rect.height, greaterThan(600));
      expect(find.byKey(const ValueKey('episodes-current')), findsOneWidget);
      expect(find.textContaining('当前：第1集'), findsOneWidget);
      await _tap(tester, find.text('第2集'));
      await tester.pump(const Duration(seconds: 9));
      await _pump(tester, 15);
      expect(platform.openedUris.length, 2);
      expect(platform.openedUris.last, contains('A2'));
      platform.finishOpen(1);
      await _pump(tester, 10);
      platform.emitPlaying(1, true);
      await _pump(tester, 6);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'chrome-action-episodes',
        reason: '切换后焦点回到原入口按钮',
      );
      expect(drawer, findsNothing);

      // 线路右侧抽屉。
      await _tap(tester, find.byKey(const ValueKey('chrome-action-lines')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(drawer, findsOneWidget);
      expect(find.textContaining('当前线路：A'), findsOneWidget);
      await _tap(tester, find.text('B'));
      await tester.pump(const Duration(seconds: 9));
      await _pump(tester, 12);
      expect(platform.openedUris.last, contains('B2'), reason: '换线并定位同一集');
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 10);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'chrome-action-lines',
      );

      // Esc 关闭当前抽屉（逐层返回，不退出播放器）。
      await _tap(tester, find.byKey(const ValueKey('chrome-action-episodes')));
      expect(drawer, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(drawer, findsNothing, reason: 'Esc 先关闭抽屉而不退出播放器');
      expect(platform.openedUris, isNotEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    // TV 版选集/线路由遥控器聚合菜单的底部面板承载，不存在桌面右侧抽屉；
    // 下一条「F6 窄屏与 TV 语义」覆盖 TV 构建。
    skip: kMisaTv,
  );

  testWidgets('F6 窄屏与 TV 语义保持原底部面板/遥控器规则，不出现右侧抽屉', (tester) async {
    final app = await _makeApp();
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(600, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(app, _page()));
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 8);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    // 窄窗：从更多菜单或底栏打开选集，仍为底部面板。
    if (find
        .byKey(const ValueKey('chrome-action-episodes'))
        .evaluate()
        .isEmpty) {
      await _tap(tester, find.byKey(const ValueKey('narrow-more-button')));
      await _tap(tester, find.text('选集'));
    } else {
      await _tap(tester, find.byKey(const ValueKey('chrome-action-episodes')));
    }
    expect(find.byKey(const ValueKey('player-side-drawer')), findsNothing);
    expect(find.byKey(const ValueKey('episodes-current')), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // TV 语义（沉浸/遥控）：底部面板与焦点规则保持。
    SharedPreferences.setMockInitialValues({});
    final app2 = await _makeApp();
    await app2.setPlayerSettings(
      app2.playerSettings.copyWith(immersiveMode: true),
    );
    final platform2 = _Platform();
    VideoPlayerPlatform.instance = platform2;
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(_wrap(app2, _page()));
    await _pump(tester, 8);
    platform2.finishOpen(0);
    await _pump(tester, 8);
    platform2.emitPlaying(0, true);
    await _pump(tester, 4);
    await tester.tapAt(const Offset(640, 300));
    await tester.pump();
    await _pump(tester, 4);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pump();
    await _pump(tester, 22);
    expect(find.text('菜单'), findsWidgets);
    await _tap(tester, find.text('选集'));
    expect(find.byKey(const ValueKey('player-side-drawer')), findsNothing);
    expect(find.byKey(const ValueKey('episodes-current')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
