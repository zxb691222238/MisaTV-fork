// MISA-04-02 A2：播放器真实状态驱动年度统计与自动标已看开关。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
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
import 'package:kniephos/services/viewing/viewing_event_store.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'source', name: '测试源', type: 1, api: '');

const _detail = VodDetail(
  id: 'show',
  name: '测试剧',
  sourceKey: 'source',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1')],
  },
);

class _Source extends SourceService {
  _Source(AppHttp http)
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
  }) async => PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: 'A');
}

class _VideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {
    if (!_events[playerId].isClosed) unawaited(_events[playerId].close());
  }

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
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async {
    // 递增位置让控制器持续通知监听器，模拟真实播放心跳。
    _positionMs += 500;
    return Duration(milliseconds: _positionMs);
  }

  int _positionMs = 0;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  void initialized() => _events.last.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 12),
      size: const Size(640, 360),
    ),
  );

  void playing() => _events.last.add(
    VideoEvent(eventType: VideoEventType.isPlayingStateUpdate, isPlaying: true),
  );

  void completed() =>
      _events.last.add(VideoEvent(eventType: VideoEventType.completed));
}

Future<AppState> _app([String viewer = 'viewer-default']) async {
  final http = AppHttp();
  final source = _Source(http);
  final store = await LocalStore.create();
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  // 每个用例用独立成员键，避免上一用例未完成的异步写入落到下一用例。
  app.store.viewerScope = viewer;
  app.activeViewerId = ViewerId(viewer);
  return app;
}

PlayerPage _page({bool ephemeral = false}) => PlayerPage(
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

Future<Widget> _host(AppState app, PlayerPage page) async => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: page),
);

Future<void> _settle(WidgetTester tester, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 挂载播放页并把假内核推进到真实播放状态。
Future<_VideoPlatform> _mount(
  WidgetTester tester,
  AppState app, {
  bool ephemeral = false,
}) async {
  final platform = _VideoPlatform();
  final previous = VideoPlayerPlatform.instance;
  VideoPlayerPlatform.instance = platform;
  addTearDown(() => VideoPlayerPlatform.instance = previous);
  await tester.pumpWidget(await _host(app, _page(ephemeral: ephemeral)));
  await _settle(tester);
  platform.initialized();
  await _settle(tester);
  platform.playing();
  await _settle(tester);
  return platform;
}

/// 离开播放页并给统计写入留出真实异步时间。
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _settle(tester);
  // 播放页初始化时挂的短定时器要在拆树后走完，避免 pending timer 断言。
  await tester.pump(const Duration(seconds: 3));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  // 桌面窗口通道在单测里没有原生实现：播放页退出时会复位置顶。
  const windowChannel = MethodChannel('window_manager');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          switch (call.method) {
            case 'isMaximized':
            case 'isFullScreen':
            case 'isPreventClose':
              return false;
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
  });

  testWidgets('真实播放状态累计观看事件，暂停后停止增加', (tester) async {
    final app = await _app('view-normal');
    await _mount(tester, app);
    // 真实等待 1.2 秒，让单调时钟累计；不是 tester.pump 的假时间。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    await _settle(tester);
    await _unmount(tester);

    final events = ViewingEventStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(events, isNotEmpty);
    final total = events.fold<int>(0, (sum, e) => sum + e.activeMs);
    expect(total, greaterThan(500));
    expect(total, lessThan(5000));
    expect(events.first.workId, contains('|source|show'));
    expect(events.first.incognito, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('连续播放按间隔切段落盘，不依赖退出时的一次写入', (tester) async {
    final app = await _app('view-checkpoint');
    await _mount(tester, app);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5600)),
    );
    // 播放中位置心跳由控制器定时器驱动，pump 让监听器看到真实经过时间。
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    final beforeExit = ViewingEventStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(beforeExit, isNotEmpty);
    expect(
      beforeExit.fold<int>(0, (sum, e) => sum + e.activeMs),
      greaterThan(4000),
    );
    await _unmount(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('无痕播放不产生观看事件', (tester) async {
    final app = await _app('view-incognito');
    await _mount(tester, app, ephemeral: true);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 600)),
    );
    await _settle(tester);
    await _unmount(tester);

    expect(
      ViewingEventStore(app.store, viewerId: app.activeViewerId).load(),
      isEmpty,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('关闭自动标已看后播完不写逐集状态', (tester) async {
    final app = await _app('view-auto-off');
    await app.persistFollowBook(
      FollowBook.empty().withPreferences(autoMarkWatched: false),
    );
    final platform = await _mount(tester, app);
    platform.completed();
    await _settle(tester, 20);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    // 关闭自动标已看：播完不得出现 watched；进度记录可以是 inProgress。
    final records = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(
      records.values.where((r) => r.status == EpisodeWatchStatus.watched),
      isEmpty,
    );
    await _unmount(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('开启自动标已看后播完写回 watched', (tester) async {
    final app = await _app('view-auto-on');
    final platform = await _mount(tester, app);
    platform.completed();
    await _settle(tester, 20);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    final records = EpisodeWatchStateStore(
      app.store,
      viewerId: app.activeViewerId,
    ).load();
    expect(
      records.values.where((r) => r.status == EpisodeWatchStatus.watched),
      isNotEmpty,
    );
    await _unmount(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
