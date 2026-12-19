// MISA-06-02 A2：Windows 播放器接线：音量标准化默认关、切换即时下发、
// 关闭恢复原输出；滤镜属性与用户音量/静音互不改写。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/audio_loudness_processor.dart';
import 'package:kniephos/services/player/player_kernel_hooks.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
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
  final List<StreamController<VideoEvent>> events = [];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = events.length;
    events.add(StreamController<VideoEvent>());
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {
    if (!events[playerId].isClosed) unawaited(events[playerId].close());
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
  Future<Duration> getPosition(int playerId) async =>
      const Duration(seconds: 30);

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  void initialized() => events.last.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 240),
      size: const Size(640, 360),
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
    name: '响度测试剧',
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
    PlayerKernelHooks.debugSetProperty = null;
  });

  testWidgets('默认关；开启立即下发滤镜图；关闭写空图恢复原输出', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 587);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('misa-0602-audio-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/video.mp4')..writeAsBytesSync([0, 1, 2]);
    final app = await _app();
    final platform = _Platform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final applied = <String>[];
    PlayerKernelHooks.debugSetProperty = (controller, name, value) {
      if (name == 'audio.avfilter') applied.add(value);
    };

    await _openPlayer(tester, app, file.path);
    platform.initialized();
    await tester.pump(const Duration(milliseconds: 300));
    expect(applied, contains(''));

    await app.setPlayerSettings(
      app.playerSettings.copyWith(audioNormalize: true),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(applied, contains(AudioLoudnessProcessor.filterGraph));

    // 开启后手调音量不影响滤镜；关闭只写空图，不改音量。
    final volumeBefore = app.playerSettings.volume;
    await app.setPlayerSettings(
      app.playerSettings.copyWith(audioNormalize: false),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(applied.last, '');
    expect(app.playerSettings.volume, volumeBefore);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
