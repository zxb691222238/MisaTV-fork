// MISA-06-02 A2 · J4 TV 参数：聚合菜单 → 选集/工具 → 返回后焦点仍可用。
//
// 只在 MISA_TV=true 下执行；补 06-01 被跳过的桌面布局在 TV 语义下的等效行为。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/app_variant.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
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
      duration: const Duration(minutes: 45),
      size: const Size(640, 360),
    ),
  );

  void playing(bool value) => events.last.add(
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

Future<void> _pump(WidgetTester tester, [int times = 8]) async {
  for (var i = 0; i < times; i++) {
    await tester.pump(const Duration(milliseconds: 80));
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

  testWidgets(
    'TV 聚合菜单进入选集与工具，返回后焦点仍可用',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('misa-0602-tvmenu-');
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
      final episodes = [
        Episode(name: '第1集', url: file.path),
        Episode(name: '第2集', url: file.path),
      ];
      final detail = VodDetail(
        id: 'tv-menu',
        name: 'TV 菜单测试剧',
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
                initialPlay: PlayResult(url: file.path),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      platform.initialized();
      await _pump(tester);
      platform.playing(true);
      await _pump(tester);
      expect(kMisaTv, isTrue);

      // C 键聚合菜单；进入选集后返回，再进入工具后返回。
      Future<void> openMenu() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await _pump(tester, 6);
        expect(find.text('菜单'), findsWidgets);
      }

      await openMenu();
      await tester.tap(find.text('选集'));
      await _pump(tester, 6);
      expect(find.text('第2集'), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _pump(tester, 6);
      expect(find.text('菜单'), findsNothing);
      expect(FocusManager.instance.primaryFocus, isNotNull);

      await openMenu();
      await tester.tap(find.text('画面比例'));
      await _pump(tester, 6);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _pump(tester, 6);
      expect(find.text('菜单'), findsNothing);
      expect(FocusManager.instance.primaryFocus, isNotNull);

      // 返回后菜单仍可再次打开，焦点没有丢到不可见页面。
      await openMenu();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    },
    skip: !kMisaTv,
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
