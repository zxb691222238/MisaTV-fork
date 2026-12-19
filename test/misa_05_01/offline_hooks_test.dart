// MISA-05-01 A4：B 的离线下载记录经 A 的统一入口真实打开。
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/playback/offline_playback_hooks.dart';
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

VideoDownloadRecord _record({
  required String id,
  required String filePath,
  String memberId = 'viewer-default',
  DownloadVerification verification = DownloadVerification.verified,
}) => VideoDownloadRecord(
  id: id,
  title: '合成剧 第17集',
  url: '',
  sourceUrl: '',
  provider: 'site',
  directory: File(filePath).parent.path,
  filePath: filePath,
  status: VideoDownloadStatus.completed,
  schemaVersion: 2,
  ownership: DownloadOwnership.member,
  memberId: memberId,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: 'site|show',
  episodeToken: 'S-E17',
  sourceKey: 'site',
  vodId: 'show',
  resourceKind: DownloadResourceKind.offlineCopy,
  verification: verification,
  verifiedBytes: 512,
  persistSource: false,
  createdAt: 1,
  updatedAt: 1,
);

OfflinePlaybackRequest _request({
  String memberId = 'viewer-default',
  String resourceRef = 'task-17',
}) => OfflinePlaybackRequest(
  requestId: 'offline-$resourceRef',
  memberId: memberId,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  mediaScopeId: '',
  workId: 'site|show',
  episodeToken: 'S-E17',
  versionId: null,
  resourceRef: resourceRef,
  startPositionMs: 0,
  allowRecord: true,
  allowReport: true,
  launchedAtMs: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(OfflineDownloadHooks.clear);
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

  testWidgets('B 的已验证离线副本经统一入口真实打开', (tester) async {
    final app = await _app();
    final dir = Directory.systemTemp.createTempSync('misa-offline-hooks-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/17.mp4');
    file.writeAsBytesSync(List<int>.filled(512, 3));
    await app.store.saveVideoDownloadRecords([
      _record(id: 'task-17', filePath: file.path),
    ]);
    app.videoDownloads.loadIfNeeded();
    installOfflineDownloadHooks();
    bindOfflineDownloadApp(app);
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
    final opener = OfflineDownloadHooks.playbackOpener!;
    unawaited(opener(tester.element(find.text('宿主')), _request()));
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

  testWidgets('非归属成员不能打开别人的离线副本', (tester) async {
    final app = await _app();
    final dir = Directory.systemTemp.createTempSync('misa-offline-owner-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/17.mp4');
    file.writeAsBytesSync(List<int>.filled(512, 3));
    await app.store.saveVideoDownloadRecords([
      _record(id: 'task-17', filePath: file.path, memberId: 'viewer-other'),
    ]);
    app.videoDownloads.loadIfNeeded();
    installOfflineDownloadHooks();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: Text('宿主'))),
      ),
    );
    final result = await OfflineDownloadHooks.playbackOpener!(
      tester.element(find.text('宿主')),
      _request(),
    );
    expect(result.status, OfflinePlaybackStatus.needsPermission);
    expect(find.byType(PlayerPage), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('未通过校验的下载记录不能离线播放', (tester) async {
    final app = await _app();
    final dir = Directory.systemTemp.createTempSync('misa-offline-verify-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/17.mp4');
    file.writeAsBytesSync(List<int>.filled(512, 3));
    await app.store.saveVideoDownloadRecords([
      _record(
        id: 'task-17',
        filePath: file.path,
        verification: DownloadVerification.unverified,
      ),
    ]);
    app.videoDownloads.loadIfNeeded();
    installOfflineDownloadHooks();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: Text('宿主'))),
      ),
    );
    final result = await OfflineDownloadHooks.playbackOpener!(
      tester.element(find.text('宿主')),
      _request(),
    );
    expect(result.status, OfflinePlaybackStatus.missingMedia);
    expect(find.byType(PlayerPage), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('来源刷新拒绝已切换的旧成员', (tester) async {
    final app = await _app();
    installOfflineDownloadHooks();
    bindOfflineDownloadApp(app);
    final result = await OfflineDownloadHooks.sourceRefresh!(
      OfflineSourceRefreshRequest(
        requestId: 'refresh-1',
        memberId: 'viewer-ghost',
        scopeKind: 'subscription',
        subscriptionId: 'sub1',
        mediaScopeId: '',
        workId: 'site|show',
        episodeToken: 'S-E17',
        versionId: null,
        provider: 'site',
        reason: 'resume',
        requestedAtMs: 1,
      ),
    );
    expect(result?.failureCode, 'needsPermission');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
