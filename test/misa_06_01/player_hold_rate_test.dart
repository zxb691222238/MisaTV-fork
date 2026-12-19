// MISA-06-01 V1/V2：长按画面按设置倍率临时加速，松手恢复；轻提示只在
// 实际加速时出现在顶边，不遮挡画面中央。
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/playback/tv_assist_action_router.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 1, api: '');

class _Source extends SourceService {
  _Source(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<double> speeds = <double>[];
  final List<double> volumes = <double>[];
  int playCalls = 0;
  int pauseCalls = 0;
  double positionSeconds = 30;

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
  Future<void> setVolume(int playerId, double volume) async {
    volumes.add(volume);
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    speeds.add(speed);
  }

  @override
  Future<void> play(int playerId) async {
    playCalls++;
  }

  @override
  Future<void> pause(int playerId) async {
    pauseCalls++;
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async =>
      Duration(milliseconds: (positionSeconds * 1000).round());

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  void initialized({Duration duration = const Duration(seconds: 240)}) =>
      _events.last.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: duration,
          size: const Size(640, 360),
        ),
      );

  void playing(bool value) => _events.last.add(
    VideoEvent(
      eventType: VideoEventType.isPlayingStateUpdate,
      isPlaying: value,
    ),
  );
}

Future<AppState> _app() async {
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
  final runtime = await ViewerMemberRuntime.bootstrap(store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return app;
}

Future<void> _openPlayer(WidgetTester tester, AppState app, String path) async {
  final episodes = [Episode(name: '第1集', url: path)];
  final detail = VodDetail(
    id: 'show',
    name: '长按测试剧',
    flags: ['线路'],
    episodes: {'线路': episodes},
    sourceKey: 'site',
  );
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: MaterialApp(
        home: PlayerPage(
          session: PlayerSession(
            detail: detail,
            site: _site,
            flag: '线路',
            episodeIndex: 0,
            episodes: episodes,
            initialPlay: PlayResult(url: path),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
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

  testWidgets('设置 2× 时长按实际 2×，松手恢复 1×；提示在顶边不占中间', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 587);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('misa-0601-hold-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/video.mp4')..writeAsBytesSync([0, 1, 2]);
    final app = await _app();
    app.setPlayerSettings(app.playerSettings.copyWith(holdToSpeedRate: 2.0));
    final platform = _Platform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await _openPlayer(tester, app, file.path);
    platform.initialized();
    await tester.pump(const Duration(milliseconds: 300));
    // 等控制栏自动收起，长按才走顶边小标分支。
    await tester.pump(const Duration(seconds: 4));

    await tester.longPressAt(const Offset(640, 300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(platform.speeds, contains(2.0));
    expect(platform.speeds.last, 1.0);

    final center = tester.getCenter(find.byType(PlayerPage));
    final gesture = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final chip = find.byKey(const ValueKey('hold-rate-chip'));
    expect(chip, findsOneWidget);
    expect(find.textContaining('2×'), findsWidgets);
    final chipRect = tester.getRect(chip);
    expect(chipRect.center.dx, greaterThan(900), reason: '小标靠右上角');
    expect(chipRect.width, lessThan(160), reason: '按内容收缩，不横跨全宽');
    expect(chipRect.center.dy, lessThan(120), reason: '位于顶边安全区');

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(platform.speeds.last, 1.0);
    expect(chip, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('关闭长按、普通倍速更高、快速松手都不改变普通倍速', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 587);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('misa-0601-hold2-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/video.mp4')..writeAsBytesSync([0, 1, 2]);
    final app = await _app();
    app.setPlayerSettings(
      app.playerSettings.copyWith(holdToSpeedRate: 0, speed: 2.0),
    );
    final platform = _Platform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await _openPlayer(tester, app, file.path);
    platform.initialized();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 4));
    final before = platform.speeds.length;
    final center = tester.getCenter(find.byType(PlayerPage));
    final gesture = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    expect(platform.speeds.length, before);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));

    app.setPlayerSettings(app.playerSettings.copyWith(holdToSpeedRate: 1.5));
    final before2 = platform.speeds.length;
    final gesture2 = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    expect(platform.speeds.length, before2);
    expect(platform.speeds.where((s) => s == 1.5), isEmpty);
    await gesture2.up();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('按住时切后台/失焦立即恢复普通倍速，不残留加速状态', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 587);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('misa-0601-hold3-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/video.mp4')..writeAsBytesSync([0, 1, 2]);
    final app = await _app();
    app.setPlayerSettings(app.playerSettings.copyWith(holdToSpeedRate: 2.0));
    final platform = _Platform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await _openPlayer(tester, app, file.path);
    platform.initialized();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 4));
    final center = tester.getCenter(find.byType(PlayerPage));
    final gesture = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    expect(platform.speeds, contains(2.0));
    expect(find.byKey(const ValueKey('hold-rate-chip')), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(milliseconds: 200));
    expect(platform.speeds.last, 1.0);
    expect(find.byKey(const ValueKey('hold-rate-chip')), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(platform.speeds.last, 1.0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('手机遥控暂停/继续/音量走当前真实播放器', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 587);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('misa-0601-remote-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/v.mp4')..writeAsBytesSync([0, 1, 2]);
    final app = await _app();
    final platform = _Platform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await _openPlayer(tester, app, file.path);
    platform.initialized();
    platform.playing(true);
    await tester.pump(const Duration(milliseconds: 300));

    final pause = await TvAssistActionRouter.dispatch(
      const TvAssistActionCommand(
        requestId: 'r1',
        action: TvAssistAction.pause,
      ),
    );
    expect(pause.executed, isTrue);
    expect(platform.pauseCalls, greaterThanOrEqualTo(1));
    final resume = await TvAssistActionRouter.dispatch(
      const TvAssistActionCommand(
        requestId: 'r2',
        action: TvAssistAction.resume,
      ),
    );
    expect(resume.executed, isTrue);
    expect(platform.playCalls, greaterThanOrEqualTo(1));
    final volume = await TvAssistActionRouter.dispatch(
      const TvAssistActionCommand(
        requestId: 'r3',
        action: TvAssistAction.volumeUp,
      ),
    );
    expect(volume.executed, isTrue);
    expect(platform.volumes, isNotEmpty);
    final next = await TvAssistActionRouter.dispatch(
      const TvAssistActionCommand(
        requestId: 'r4',
        action: TvAssistAction.nextEpisode,
      ),
    );
    expect(next.executed, isFalse, reason: '单集没有下一集');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('设置序列化：默认 1.5×、2.5× 往返、坏值回退', () {
    expect(const PlayerSettings().holdToSpeedRate, 1.5);
    final saved = const PlayerSettings().copyWith(holdToSpeedRate: 2.5);
    final restored = PlayerSettings.fromJson(saved.toJson());
    expect(restored.holdToSpeedRate, 2.5);
    expect(
      PlayerSettings.fromJson({'holdToSpeedRate': 9.9}).holdToSpeedRate,
      1.5,
    );
    expect(holdToSpeedRateLabel(0), '关闭');
    expect(holdToSpeedRateLabel(2), '2×');
  });
}
