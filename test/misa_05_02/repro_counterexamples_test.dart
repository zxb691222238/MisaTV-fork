// MISA-05-02 A：反例与修复后回归（跨档案清理、起播位置、跨窗口缓存、通知取消）。
//
// 修复前的反例观察已保存在 A/logs/a1-repro-counterexamples.log；本文件保留
// 修复后的断言，避免把反例当通过。
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/core/platform/portable_app_data_io.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/services/follow_reminders/system_follow_notification_bridge.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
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
}

VideoDownloadRecord _record(String id, String memberId, String path) =>
    VideoDownloadRecord(
      id: id,
      title: id,
      url: '',
      sourceUrl: '',
      filePath: path,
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
      verification: DownloadVerification.verified,
      persistSource: false,
      createdAt: 1,
      updatedAt: 1,
    );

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

  test('修复后：作用域清理只清当前档案，其他档案记录保留', () async {
    final store = await LocalStore.create();
    await store.saveVideoDownloadRecords([
      _record('a1', 'viewer-a', '/tmp/a1.mp4'),
      _record('b1', 'viewer-b', '/tmp/b1.mp4'),
    ]);
    final manager = VideoDownloadManager(
      store,
      currentMemberIdProvider: () => 'viewer-a',
      allowsDownloadOperationProvider: (_) => true,
    )..loadIfNeeded();
    expect(manager.records.length, 2);
    final plan = await manager.previewScopeClear(memberId: 'viewer-a');
    expect(plan.rejected, isFalse);
    expect(plan.items.map((item) => item.recordId), ['a1']);
    expect(plan.otherMemberCount, 1);
    final result = await manager.executeScopeClear(
      plan,
      actingMemberId: 'viewer-a',
    );
    expect(result.rejected, isFalse);
    expect(result.outcomes.single.removedRecord, isTrue);
    // 修复后：甲清除自己的记录，乙的记录仍在。
    expect(manager.records.map((record) => record.id), ['b1']);
  });

  testWidgets('修复后：已有 120000ms 进度时下载入口续播该位置', (tester) async {
    final app = await _app();
    final dir = Directory.systemTemp.createTempSync('misa-0502-repro-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/17.mp4');
    file.writeAsBytesSync(List<int>.filled(512, 7));
    final viewer = app.activeViewerId;
    final workKey = 'p1|site|show';
    await EpisodeWatchStateStore(app.store, viewerId: viewer).recordProgress(
      key: '$workKey|S-E17|vstandard',
      positionMs: 120000,
      durationMs: 600000,
      incognito: false,
    );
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
    unawaited(
      openPersistentPlayback(
        tester.element(find.text('宿主')),
        app,
        PersistentPlaybackRequest(
          requestId: 'repro',
          memberId: viewer.value,
          scopeKind: 'subscription',
          subscriptionId: 'p1',
          workId: 'site|show',
          episodeToken: 'S-E17',
          versionId: 'standard',
          sourceKind: PersistentPlaybackSource.download,
          resourceRef: 'a1',
          startPositionMs: 0,
        ),
        resolveResource: (request) async =>
            PersistentPlaybackResource(localPath: file.path),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PlayerPage), findsOneWidget);
    final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
    // 修复后：入口按成员/订阅/作品/集/版本查到 120000ms，不再从 0 开始。
    expect(page.session.startPositionMs, 120000);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 26));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('反例：两份独立偏好缓存不会自动看到另一实例的写入', () async {
    final dir = Directory.systemTemp.createTempSync('misa-0502-cache-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final writer = PortablePrefsStore(dir.path);
    final reader = PortablePrefsStore(dir.path);
    await writer.setValue('String', 'flutter.k', 'v1');
    expect((await reader.getAll())['flutter.k'], 'v1');
    await writer.setValue('String', 'flutter.k', 'v2');
    // 修复前：reader 仍返回缓存的 v1，必须显式 invalidate/reload。
    expect((await reader.getAll())['flutter.k'], 'v1');
    reader.invalidateCache();
    expect((await reader.getAll())['flutter.k'], 'v2');
  });

  test('修复后：通知 show 与 cancel 使用同一业务键', () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('misatv/notifications');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'show' ? true : null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    final item = FollowReminderItem(
      key: 'scope\u0000site|show\u0000S-E17',
      scope: 'scope',
      workId: 'site|show',
      workTitle: '合成剧',
      episodeToken: 'S-E17',
      episodeLabel: '第17集',
      schedule: FollowReminderSchedule(
        trust: FollowScheduleTrust.confirmed,
        detectedAt: DateTime(2026, 12, 19),
      ),
      title: '追剧更新',
      body: '第17集',
      kidsMode: false,
    );
    final payload = FollowNotificationPayload(
      scope: 'scope',
      workId: 'site|show',
      episodeToken: 'S-E17',
      reminderKey: item.key,
    );
    expect(
      await const SystemFollowNotificationBridge().show(item, payload),
      isTrue,
    );
    await const SystemFollowNotificationBridge().cancel([item.key]);
    final showArgs = Map<String, Object?>.from(calls[0].arguments as Map);
    final cancelArgs = Map<String, Object?>.from(calls[1].arguments as Map);
    final showId = showArgs['id']?.toString() ?? '';
    final cancelIds = (cancelArgs['ids'] as List?)?.cast<String>() ?? const [];
    // 修复后：show 传业务键，cancel 传同一业务键，原生可匹配。
    expect(showId, item.key);
    expect(cancelIds, [item.key]);
  });
}
