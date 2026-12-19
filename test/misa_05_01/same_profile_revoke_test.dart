// MISA-05-01 A2：同一儿童档案播放中撤回明确许可，立即停播并退出。
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/family_profiles/family_allowances.dart';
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
const _detail = VodDetail(
  id: 'show',
  name: '合成剧',
  sourceKey: 'site',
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
  int pauseCalls = 0;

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
  Future<void> pause(int playerId) async {
    pauseCalls++;
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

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

  testWidgets('同一儿童档案播放中撤回许可：暂停、停止统计并退出播放器', (tester) async {
    final app = await _app();
    expect(
      await app.createViewerMember(
        id: 'child-1',
        displayName: '小童',
        kind: ViewerKind.child,
        maxRating: 10,
        allowSearch: false,
        allowDownloads: false,
      ),
      isNotNull,
    );
    expect(await app.switchViewerMember(const ViewerId('child-1')), isTrue);
    app.activeProfileId = 'sub1';
    final book = FamilyAllowanceBook.empty().grant((
      memberId: 'child-1',
      profileId: 'sub1',
      workId: 'site|show',
      grantedAtMs: 1,
    ));
    await app.store.writeRawMeta(
      AppState.kFamilyAllowanceStoreKey,
      jsonEncode(book.toJson()),
    );
    app.refreshFamilyVisibility();
    expect(app.familyAllowsVod(_vod, surface: 'history'), isTrue);

    final platform = _VideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: const Scaffold(body: Text('宿主页')),
        ),
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => PlayerPage(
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
              viewerId: app.activeViewerId,
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    platform.initialized();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    platform.playing();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(PlayerPage), findsOneWidget);
    final pauseBefore = platform.pauseCalls;

    // 同一档案撤权：不切换成员，只清空明确许可。
    app.store.writeRawMeta(
      AppState.kFamilyAllowanceStoreKey,
      jsonEncode(FamilyAllowanceBook.empty().toJson()),
    );
    app.refreshFamilyVisibility();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(app.activeViewerId.value, 'child-1');
    expect(platform.pauseCalls, greaterThan(pauseBefore));
    expect(find.byType(PlayerPage), findsNothing);
    expect(app.isPlayingSomething, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('独立窗口轮询共享许可：撤权后 3 秒内停播', (tester) async {
    final app = await _app();
    await app.createViewerMember(
      id: 'child-2',
      displayName: '小童二',
      kind: ViewerKind.child,
      maxRating: 10,
      allowSearch: false,
      allowDownloads: false,
    );
    await app.switchViewerMember(const ViewerId('child-2'));
    app.activeProfileId = 'sub1';
    await app.store.writeRawMeta(
      AppState.kFamilyAllowanceStoreKey,
      jsonEncode(
        FamilyAllowanceBook.empty().grant((
          memberId: 'child-2',
          profileId: 'sub1',
          workId: 'site|show',
          grantedAtMs: 1,
        )).toJson(),
      ),
    );
    app.refreshFamilyVisibility();
    final platform = _VideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: const Scaffold(body: Text('宿主页')),
        ),
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => PlayerPage(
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
              viewerId: app.activeViewerId,
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    platform.initialized();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    platform.playing();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final pauseBefore = platform.pauseCalls;
    // 模拟另一引擎写共享许可：不调用 refresh/notify，只靠轮询发现。
    await app.store.writeRawMeta(
      AppState.kFamilyAllowanceStoreKey,
      jsonEncode(FamilyAllowanceBook.empty().toJson()),
    );
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(platform.pauseCalls, greaterThan(pauseBefore));
    expect(find.byType(PlayerPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

const _vod = VodItem(id: 'show', name: '合成剧', sourceKey: 'site');
