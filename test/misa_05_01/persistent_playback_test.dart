// MISA-05-01 A4：统一持久化播放入口的权限、缺失与真实打开。
import 'dart:async';
import 'dart:io';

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
import 'package:kniephos/services/playback/persistent_playback.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/ui/persistent_playback.dart';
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

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async => PlayResult(url: rawUrl, flag: flag);
}

class _VideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> opened = [];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    opened.add(options.dataSource.uri);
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
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  void initialized() => _events.last.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 10),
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

PersistentPlaybackRequest _request({
  String memberId = 'viewer-default',
  String workId = 'site|show',
  String sourceKind = 'download',
  int startMs = 0,
}) => PersistentPlaybackRequest(
  requestId: 'req-1',
  memberId: memberId,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: workId,
  episodeToken: 'S-E17',
  sourceKind: PersistentPlaybackSource.values.firstWhere(
    (e) => e.name == sourceKind,
  ),
  resourceRef: 'task-17',
  startPositionMs: startMs,
);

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

  testWidgets('受限成员请求被拒绝，不进入播放器', (tester) async {
    final app = await _app();
    await app.createViewerMember(
      id: 'child-1',
      displayName: '小童',
      kind: ViewerKind.child,
      maxRating: 10,
      allowSearch: false,
      allowDownloads: false,
    );
    await app.switchViewerMember(const ViewerId('child-1'));
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: Text('宿主'))),
      ),
    );
    final result = await openPersistentPlayback(
      tester.element(find.text('宿主')),
      app,
      _request(memberId: 'child-1'),
      resolveResource: (request) async =>
          const PersistentPlaybackResource(localPath: 'C:/x.mp4'),
    );
    expect(result.status, PersistentPlaybackStatus.needsPermission);
    expect(find.byType(PlayerPage), findsNothing);
  });

  testWidgets('本地文件缺失返回 missingMedia，不打开播放器', (tester) async {
    final app = await _app();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: Text('宿主'))),
      ),
    );
    final result = await openPersistentPlayback(
      tester.element(find.text('宿主')),
      app,
      _request(),
      resolveResource: (request) async => const PersistentPlaybackResource(
        localPath: 'C:/definitely/missing/17.mp4',
        workTitle: '合成剧',
        episodeLabel: '第17集',
      ),
    );
    expect(result.status, PersistentPlaybackStatus.missingMedia);
    expect(find.byType(PlayerPage), findsNothing);
  });

  testWidgets('真实本地文件经统一入口打开播放器', (tester) async {
    final app = await _app();
    final dir = Directory.systemTemp.createTempSync('misa-persistent-play-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/17.mp4');
    file.writeAsBytesSync(List<int>.filled(512, 7));
    final platform = _VideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: Text('宿主'))),
      ),
    );
    final context = tester.element(find.text('宿主'));
    unawaited(
      openPersistentPlayback(
        context,
        app,
        _request(startMs: 120000),
        resolveResource: (request) async => PersistentPlaybackResource(
          localPath: file.path,
          workTitle: '合成剧',
          episodeLabel: '第17集',
          versionId: 'standard',
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PlayerPage), findsOneWidget);
    expect(platform.opened, isNotEmpty);
    platform.initialized();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 26));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
