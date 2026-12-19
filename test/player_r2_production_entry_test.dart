import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart' show SiteConfig, SourceBean;
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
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
  name: '合成剧X',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'https://raw.invalid/secret-raw-play')],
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
  }) async => PlayResult(url: 'https://example.invalid/secret-a1.mp4');
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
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

  void finishOpen(int id, Duration duration) {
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

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions[playerId] = position;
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
  Future<void> play(int playerId) async => emitPlaying(playerId, true);

  @override
  Future<void> pause(int playerId) async => emitPlaying(playerId, false);

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _makeApp({
  required ViewerDurableKv kv,
  required bool secondary,
}) async {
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
  final runtime = await ViewerMemberRuntime.bootstrap(
    store,
    kv: kv,
    secondaryWindow: secondary,
  );
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  app.history = store.loadHistory()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  app.historyTombstones = store.loadHistoryTombstones();
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      useFfmpeg: false,
      autoPlayNext: false,
      rememberProgress: true,
    ),
  );
  return app;
}

Future<void> _pump(WidgetTester tester, int steps, {int ms = 20}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('misatv-r2-entry-');
    supportDir = await Directory.systemTemp.createTemp('misatv-r2-support-');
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

  testWidgets('R2 生产保存入口：真实 PlayerPage 打开+定时进度 → 子窗队列 → 主窗处理 → 落盘 → 重新加载', (
    tester,
  ) async {
    final mainKv = FileViewerKv(dir);
    final main = await _makeApp(kv: mainKv, secondary: false);
    // 主窗已有 X（旧进度）与 Y；子窗不得覆盖 Y 或整表。
    await main.recordHistory(
      detail: _detail,
      site: _site,
      flag: 'A',
      episodeName: '第1集',
      episodeIndex: 0,
      url: 'https://existing.invalid/X.mp4',
      positionMs: 5000,
      durationMs: 2700000,
      totalEpisodes: 1,
    );
    const detailZ = VodDetail(
      id: 'Z',
      name: '合成剧Z',
      year: '2025',
      type: '电视剧',
      sourceKey: 'siteB',
      flags: ['A'],
      episodes: {
        'A': [Episode(name: '正片', url: 'https://raw.invalid/Z1')],
      },
    );
    await main.recordHistory(
      detail: detailZ,
      site: const SourceBean(key: 'siteB', name: '乙源', type: 1, api: ''),
      flag: 'A',
      episodeName: '正片',
      episodeIndex: 0,
      url: 'https://existing.invalid/Z.mp4',
      positionMs: 7000,
      durationMs: 600000,
      totalEpisodes: 1,
    );
    final binding = await main.prepareStandalonePlaybackBinding(
      detail: _detail,
      site: _site,
      flag: 'A',
      episodeIndex: 0,
      episodeName: '第1集',
      totalEpisodes: 1,
    );
    expect(binding, isNotNull);

    // 子窗口：独立运行时读到同一份跨引擎存储（FileViewerKv）+ 共享偏好基线。
    final childKv = FileViewerKv(dir);
    final child = await _makeApp(kv: childKv, secondary: true);
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      AppScope(
        state: child,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: PlayerPage(
            key: UniqueKey(),
            session: PlayerSession(
              detail: _detail,
              site: _site,
              flag: 'A',
              episodeIndex: 0,
              episodes: _detail.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://media.invalid/secret-a1.mp4?token=secret',
                flag: 'A',
                headers: {
                  'Referer': 'https://ref.invalid/secret',
                  'Cookie': 'sid=secret-cookie',
                },
              ),
              startPositionMs: 0,
              viewerId: ViewerId(binding!.viewerId),
              viewerSessionId: binding.sessionId,
            ),
          ),
        ),
      ),
    );
    await _pump(tester, 10);
    platform.finishOpen(0, const Duration(minutes: 45));
    await _pump(tester, 10);
    platform.emitPlaying(0, true);
    await _pump(tester, 6);

    // 播放到 10:00，等待 5 秒定时保存触发真实 _saveProgress 入口。
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 900));
    await _pump(tester, 6);
    await tester.pump(const Duration(seconds: 5));
    await _pump(tester, 20);

    // 子窗口只写队列：独立条目、无整表历史、无原始媒体地址/请求头/Cookie。
    final queueKeys = childKv
        .keys()
        .where((k) => k.startsWith(kViewerQueuePrefix))
        .toList();
    expect(queueKeys.length, greaterThanOrEqualTo(2), reason: '打开事件 + 定时进度事件');
    for (final key in queueKeys) {
      final raw = childKv.read(key)!;
      expect(raw.contains('secret'), isFalse, reason: '队列不得携带原始媒体地址/请求头');
      expect(raw.contains('existing.invalid'), isFalse);
      expect(raw.contains('"headers"'), isFalse);
      expect(raw.contains('Cookie'), isFalse);
      expect(raw.contains('"history"'), isFalse);
      expect(raw.length, lessThan(2000));
    }
    // 共享历史此时仍是主窗口的旧值（子窗没有整表覆盖）。
    final sharedBefore = (await SharedPreferences.getInstance()).getString(
      LocalStore.kHistory,
    );
    expect(sharedBefore, contains('existing.invalid/X.mp4'));
    expect(sharedBefore, isNot(contains('secret')));

    // 主窗口处理队列并落盘（不依赖子窗通知内容，只读共享队列）。
    await main.handleChildWindowSync();
    final last = await main.viewerRuntime!.processPending();
    expect(last.accepted, 0, reason: '已处理过的队列幂等，不再重复应用');
    expect(main.viewerRuntime!.storage.pendingQueue, isEmpty);

    // 重新加载（模拟新进程从持久化读）。
    final reloaded = await LocalStore.create();
    final items = reloaded.loadHistory();
    final byKey = {for (final h in items) h.key: h};
    expect(byKey.containsKey('siteB|Z'), isTrue, reason: '主窗口其他条目保留');
    expect(byKey['siteB|Z']?.positionMs, 7000);
    final x = byKey['siteA|X'];
    expect(x, isNotNull);
    expect(x!.positionMs, 600000, reason: '真实播放器定时保存进度经队列落到历史');
    expect(x.durationMs, 2700000);
    expect(x.episodeName, '第1集');
    expect(x.url, 'https://existing.invalid/X.mp4', reason: '增量进度不改写已有地址');
    expect(x.url, isNot(contains('secret')));
    expect(
      await child.viewerRuntime!.isEventAcked('c-${binding.sessionId}-1'),
      isTrue,
    );
    expect(
      await child.viewerRuntime!.isEventAcked('c-${binding.sessionId}-2'),
      isTrue,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
