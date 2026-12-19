// MISA-05-02 E2：真实下载 16/17 → 关测试源 → 新管理器重载 → 从下载入口续播。
//
// 用本机回环 HTTP 服务与生产 VideoDownloadManager；不是预填“已完成”记录。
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
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_identity.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/playback/offline_playback_hooks.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 1, api: '');
const _workId = 'site|show';
// 默认样本为两段纯色 H.264 视频（蓝、橙，160×90，1 fps，600 秒）。
// 本机实播验收可指定含 EP16.mp4 和 EP17.mp4 的独立样本目录。
final _mediaDir =
    Platform.environment['MISA_E2E_MEDIA_DIR'] ?? 'test/fixtures/offline';
final _ep16 = '$_mediaDir/EP16.mp4';
final _ep17 = '$_mediaDir/EP17.mp4';

class _VideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> opened = [];
  Duration position = Duration.zero;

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
  Future<Duration> getPosition(int playerId) async => position;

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
}

class _Source extends SourceService {
  _Source(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
}

Future<AppState> _app(LocalStore store) async {
  final http = AppHttp();
  final source = _Source(http);
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return app;
}

DownloadRequestIdentity _identity(String token) => DownloadRequestIdentity(
  memberId: 'viewer-default',
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: _workId,
  episodeToken: token,
  versionId: 'standard',
  sourceKey: 'site',
  vodId: 'show',
  provider: 'site',
);

VideoDownloadRecord _cleanupRecord(
  String id,
  String memberId,
  String filePath, {
  bool retained = false,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
}) => VideoDownloadRecord(
  id: id,
  title: id,
  url: '',
  sourceUrl: '',
  filePath: filePath,
  status: VideoDownloadStatus.completed,
  schemaVersion: 2,
  ownership: DownloadOwnership.member,
  memberId: memberId,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: _workId,
  episodeToken: 'S-E17',
  sourceKey: 'site',
  vodId: 'show',
  resourceKind: kind,
  retained: retained,
  persistSource: false,
  createdAt: 1,
  updatedAt: 1,
);

Future<HttpServer> _serve(List<String> requests) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final files = <String, File>{
    '/vod/EP16.mp4': File(_ep16),
    '/vod/EP17.mp4': File(_ep17),
  };
  server.listen((request) async {
    requests.add('${request.method} ${request.uri.path}');
    final file = files[request.uri.path];
    if (file == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final length = file.lengthSync();
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null && range.startsWith('bytes=')) {
      final spec = range.substring(6).split('-');
      final start = int.tryParse(spec.first) ?? 0;
      final end = spec.length > 1 && spec[1].isNotEmpty
          ? int.tryParse(spec[1]) ?? length - 1
          : length - 1;
      final safeEnd = end.clamp(start, length - 1);
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$safeEnd/$length',
      );
      request.response.headers.contentLength = safeEnd - start + 1;
      await request.response.addStream(file.openRead(start, safeEnd + 1));
    } else {
      request.response.headers.contentLength = length;
      request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      await request.response.addStream(file.openRead());
    }
    await request.response.close();
  });
  return server;
}

Future<void> _waitDone(VideoDownloadManager manager, String recordId) async {
  for (var i = 0; i < 300; i++) {
    final record = manager.byId(recordId);
    if (record == null) break;
    if (record.status == VideoDownloadStatus.completed ||
        record.status == VideoDownloadStatus.failed ||
        record.status == VideoDownloadStatus.cancelled) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <String>[];
  late Directory relayDir;
  late Directory cacheDir;
  late HttpServer server;
  late VideoDownloadManager manager;
  late String ep16Path;
  late String ep17Path;
  HttpOverrides? previousOverrides;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Flutter 测试绑定默认把所有 HttpClient 响应改成 400；真实下载用本机
    // 回环服务，必须在下载阶段暂时关闭这层测试覆盖。
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    relayDir = Directory.systemTemp.createTempSync('misa-0502-relay-');
    cacheDir = Directory.systemTemp.createTempSync('misa-0502-cache-');
    await LocalRelay.instance.start(
      fileRoot: relayDir.path,
      driveTokens: () => const <String, String>{},
      rules: () => const <dynamic>[],
      purifyEnabled: () => false,
      cacheDir: () => cacheDir.path,
      cacheEnabled: () => true,
      cacheLimitMb: () => 2048,
      guestDriveEnabled: () => false,
    );
    server = await _serve(requests);
    final store = await LocalStore.create();
    manager = VideoDownloadManager(store)..loadIfNeeded();
    final base = 'http://127.0.0.1:${server.port}/vod';
    manager.start(
      title: '合成剧 第16集',
      url: '$base/EP16.mp4',
      identity: _identity('S-E16'),
      resourceKind: DownloadResourceKind.offlineCopy,
    );
    manager.start(
      title: '合成剧 第17集',
      url: '$base/EP17.mp4',
      identity: _identity('S-E17'),
      resourceKind: DownloadResourceKind.offlineCopy,
    );
    await _waitDone(manager, manager.records.first.id);
    await _waitDone(manager, manager.records.last.id);
    final rec16 = manager.records.firstWhere((r) => r.title.contains('第16集'));
    final rec17 = manager.records.firstWhere((r) => r.title.contains('第17集'));
    ep16Path = rec16.filePath;
    ep17Path = rec17.filePath;
    expect(rec16.status, VideoDownloadStatus.completed);
    expect(rec17.status, VideoDownloadStatus.completed);
    expect(rec16.verification, DownloadVerification.verified);
    expect(rec17.verification, DownloadVerification.verified);
    await server.close(force: true);
    HttpOverrides.global = previousOverrides;
  });

  tearDownAll(() async {
    HttpOverrides.global = previousOverrides;
    manager.clearRecords();
    await LocalRelay.instance.stop();
    for (final dir in [relayDir, cacheDir]) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  setUp(() {
    const windowChannel = MethodChannel('window_manager');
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
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
  });

  test('真实下载 16/17 的摘要与源文件一致，源关闭后文件仍在', () async {
    final source16 = (await File(_ep16).readAsBytes());
    final source17 = (await File(_ep17).readAsBytes());
    expect(await File(ep16Path).readAsBytes(), source16);
    expect(await File(ep17Path).readAsBytes(), source17);
    expect(File(ep16Path).lengthSync(), source16.length);
    expect(File(ep17Path).lengthSync(), source17.length);
    expect(requests.any((r) => r.contains('/vod/EP16.mp4')), isTrue);
    expect(requests.any((r) => r.contains('/vod/EP17.mp4')), isTrue);
  });

  testWidgets('重启后从下载入口续播 17，真实打开本地文件并使用保存位置', (tester) async {
    final store = await LocalStore.create();
    await EpisodeWatchStateStore(
      store,
      viewerId: const ViewerId('viewer-default'),
    ).recordProgress(
      key: 'sub1|site|show|S-E17|vstandard',
      positionMs: 180000,
      durationMs: 240000,
    );
    final app = await _app(store);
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
    final record = app.videoDownloads.records.firstWhere(
      (r) => r.title.contains('第17集'),
    );
    final requestsBefore = requests.length;
    unawaited(
      OfflineDownloadHooks.playbackOpener!(
        tester.element(find.text('宿主')),
        OfflinePlaybackRequest(
          requestId: 'e2-17',
          memberId: 'viewer-default',
          scopeKind: 'subscription',
          subscriptionId: 'sub1',
          mediaScopeId: '',
          workId: _workId,
          episodeToken: 'S-E17',
          versionId: 'standard',
          resourceRef: record.id,
          startPositionMs: 0,
          allowRecord: true,
          allowReport: true,
          launchedAtMs: 1,
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PlayerPage), findsOneWidget);
    final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
    expect(page.session.startPositionMs, 180000);
    expect(page.session.detail.id, 'show');
    expect(requests.length, requestsBefore);
    expect(platform.opened, isNotEmpty);
    final opened = platform.opened.last ?? '';
    expect(opened, startsWith('file:///'));
    expect(Uri.decodeFull(opened), contains('合成剧 第17集.mp4'));
    platform.initialized();
    // 播放推进到 195s：第二次重启后应能读回这个新位置，而不是 180s/0s。
    platform.position = const Duration(milliseconds: 195000);
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    // 重启读取涉及真实文件 I/O，必须放在 runAsync 里推进真实事件循环。
    await tester.runAsync(() async {
      final restartedStore = await LocalStore.create();
      final saved = EpisodeWatchStateStore(
        restartedStore,
        viewerId: const ViewerId('viewer-default'),
      ).load()['sub1|site|show|S-E17|vstandard'];
      expect(saved?.positionMs, 195000);
      // 第二次重启：16/17 两条记录都还在，EP16 文件未被续播写回或清理覆盖。
      final restartedManager = VideoDownloadManager(restartedStore)
        ..loadIfNeeded();
      expect(
        restartedManager.records.where((r) => r.title.contains('第16集')),
        hasLength(1),
      );
      expect(
        restartedManager.records.where((r) => r.title.contains('第17集')),
        hasLength(1),
      );
      expect(
        await File(ep16Path).readAsBytes(),
        await File(_ep16).readAsBytes(),
      );
      expect(
        await File(ep17Path).readAsBytes(),
        await File(_ep17).readAsBytes(),
      );
    });
    // 走完播放器退出后的定时器，避免测试结束时仍有挂起计时器。
    await tester.pump(const Duration(seconds: 26));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('乙不能打开甲的离线副本', (tester) async {
    final store = await LocalStore.create();
    final record = manager.records.firstWhere((r) => r.title.contains('第17集'));
    await store.saveVideoDownloadRecords([record]);
    final appB = await _app(store);
    appB.activeViewerId = const ViewerId('viewer-b');
    appB.videoDownloads.loadIfNeeded();
    installOfflineDownloadHooks();
    bindOfflineDownloadApp(appB);
    await tester.pumpWidget(
      AppScope(
        state: appB,
        child: const MaterialApp(home: Scaffold(body: Text('宿主B'))),
      ),
    );
    final before = File(ep17Path).lengthSync();
    OfflinePlaybackOpenResult? result;
    unawaited(
      OfflineDownloadHooks
          .playbackOpener!(
            tester.element(find.text('宿主B')),
            OfflinePlaybackRequest(
              requestId: 'e2-b',
              memberId: 'viewer-b',
              scopeKind: 'subscription',
              subscriptionId: 'sub1',
              mediaScopeId: '',
              workId: _workId,
              episodeToken: 'S-E17',
              versionId: 'standard',
              resourceRef: record.id,
              startPositionMs: 0,
              allowRecord: true,
              allowReport: true,
              launchedAtMs: 3,
            ),
          )
          .then((value) => result = value),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(result?.status, OfflinePlaybackStatus.needsPermission);
    expect(File(ep17Path).lengthSync(), before);
  });

  test('作用域清理只删可清副本，保留项/乙任务/在播/外部原片不动', () async {
    final dir = Directory.systemTemp.createTempSync('misa-0502-clean-');
    addTearDown(() {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    String pathOf(String name) => '${dir.path}/$name.mp4';
    for (final name in ['keep', 'playing', 'other', 'original', 'clear']) {
      File(pathOf(name)).writeAsBytesSync(List<int>.filled(64, name.length));
    }
    final store = await LocalStore.create();
    await store.saveVideoDownloadRecords([
      _cleanupRecord('keep', 'viewer-default', pathOf('keep'), retained: true),
      _cleanupRecord('playing', 'viewer-default', pathOf('playing')),
      _cleanupRecord('other', 'viewer-b', pathOf('other')),
      _cleanupRecord(
        'original',
        'viewer-default',
        pathOf('original'),
        kind: DownloadResourceKind.externalOriginal,
      ),
      _cleanupRecord('clear', 'viewer-default', pathOf('clear')),
    ]);
    final guard = VideoDownloadManager(
      store,
      currentMemberIdProvider: () => 'viewer-default',
      allowsDownloadOperationProvider: (_) => true,
      inUsePathsProvider: () => {pathOf('playing')},
      managedRootsProvider: () => [dir.path],
    )..loadIfNeeded();
    final plan = await guard.previewScopeClear(
      memberId: 'viewer-default',
      deleteFiles: true,
    );
    expect(plan.rejected, isFalse);
    expect(plan.otherMemberCount, 1);
    expect(plan.actionableItems.map((item) => item.recordId), ['clear']);
    expect(
      plan.skippedItems.map((item) => item.skipReason),
      containsAll([
        DownloadDeleteBlockReason.protectedRetained,
        DownloadDeleteBlockReason.inUse,
        DownloadDeleteBlockReason.externalOriginal,
      ]),
    );
    final result = await guard.executeScopeClear(
      plan,
      actingMemberId: 'viewer-default',
    );
    expect(result.rejected, isFalse);
    expect(result.reclaimedBytes, 64);
    expect(File(pathOf('clear')).existsSync(), isFalse);
    for (final name in ['keep', 'playing', 'other', 'original']) {
      expect(File(pathOf(name)).existsSync(), isTrue, reason: name);
    }
    expect(
      guard.records.map((record) => record.id),
      containsAll(['keep', 'playing', 'other', 'original']),
    );
  });
}
