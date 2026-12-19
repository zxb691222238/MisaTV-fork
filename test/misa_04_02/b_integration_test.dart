// MISA-04-02 A/B 联合：B 的目录计划直接落到 A 的播放器，打开第 17 集与续播位置。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_engine.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_store.dart';
import 'package:kniephos/services/follow_reminders/system_follow_notification_bridge.dart';
import 'package:kniephos/ui/pages/follow_center_page.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 0, api: '');
const _workId = '|site|show';
const _scope = 'viewer-default|';

const _detail = VodDetail(
  id: 'show',
  name: '两线合成剧',
  sourceKey: 'site',
  flags: ['L1', 'L2'],
  episodes: {
    'L1': [
      Episode(name: '第1集', url: 'https://example.invalid/L1-1.mp4'),
      Episode(name: '第2集', url: 'https://example.invalid/L1-2.mp4'),
      Episode(name: '第3集', url: 'https://example.invalid/L1-3.mp4'),
      Episode(name: '第4集', url: 'https://example.invalid/L1-4.mp4'),
      Episode(name: '第5集', url: 'https://example.invalid/L1-5.mp4'),
      Episode(name: '第6集', url: 'https://example.invalid/L1-6.mp4'),
      Episode(name: '第7集', url: 'https://example.invalid/L1-7.mp4'),
      Episode(name: '第8集', url: 'https://example.invalid/L1-8.mp4'),
      Episode(name: '第9集', url: 'https://example.invalid/L1-9.mp4'),
      Episode(name: '第10集', url: 'https://example.invalid/L1-10.mp4'),
      Episode(name: '第11集', url: 'https://example.invalid/L1-11.mp4'),
      Episode(name: '第12集', url: 'https://example.invalid/L1-12.mp4'),
      Episode(name: '第13集', url: 'https://example.invalid/L1-13.mp4'),
      Episode(name: '第14集', url: 'https://example.invalid/L1-14.mp4'),
      Episode(name: '第15集', url: 'https://example.invalid/L1-15.mp4'),
      Episode(name: '第16集', url: 'https://example.invalid/L1-16.mp4'),
    ],
    'L2': [
      Episode(name: '第17集', url: 'https://example.invalid/L2-17.mp4'),
      Episode(name: '第16集', url: 'https://example.invalid/L2-16.mp4'),
      Episode(name: '第15集', url: 'https://example.invalid/L2-15.mp4'),
      Episode(name: '第14集', url: 'https://example.invalid/L2-14.mp4'),
      Episode(name: '第13集', url: 'https://example.invalid/L2-13.mp4'),
      Episode(name: '第12集', url: 'https://example.invalid/L2-12.mp4'),
      Episode(name: '第11集', url: 'https://example.invalid/L2-11.mp4'),
      Episode(name: '第10集', url: 'https://example.invalid/L2-10.mp4'),
      Episode(name: '第9集', url: 'https://example.invalid/L2-9.mp4'),
      Episode(name: '第8集', url: 'https://example.invalid/L2-8.mp4'),
      Episode(name: '第7集', url: 'https://example.invalid/L2-7.mp4'),
      Episode(name: '第6集', url: 'https://example.invalid/L2-6.mp4'),
      Episode(name: '第5集', url: 'https://example.invalid/L2-5.mp4'),
      Episode(name: '第4集', url: 'https://example.invalid/L2-4.mp4'),
      Episode(name: '第3集', url: 'https://example.invalid/L2-3.mp4'),
      Episode(name: '第2集', url: 'https://example.invalid/L2-2.mp4'),
      Episode(name: '第1集', url: 'https://example.invalid/L2-1.mp4'),
    ],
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
  }) async =>
      PlayResult(url: 'https://example.invalid/resolved.mp4', flag: flag);
}

class _VideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<Duration> seeks = [];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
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
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add(position);
  }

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
}

Future<AppState> _app() async {
  final http = AppHttp();
  final source = _Source(http);
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
}

List<FollowCatalogRawLine> _lines(VodDetail detail) => [
  for (final flag in detail.flags)
    FollowCatalogRawLine(
      flag: flag,
      episodes: [
        for (final episode in detail.episodes[flag]!)
          FollowCatalogRawEpisode(episode.name),
      ],
    ),
];

Future<void> _settle(WidgetTester tester, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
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

  testWidgets('B 计划第17集 -> 播放器实际打开第17集并定位续播位置', (tester) async {
    final app = await _app();
    final catalog = buildFollowCatalogFromLines(
      workId: _workId,
      title: _detail.name,
      lines: _lines(_detail),
    );
    final work = buildFollowWorkFromCatalog(
      catalog: catalog,
      watchMarks: const <FollowWatchMark>[],
    );
    final plan = planFollowLaunch(
      scope: _scope,
      catalog: catalog,
      work: work,
      book: FollowBook.empty(),
      episodeToken: 'S-E17',
      requestedStartMs: 120000,
      now: DateTime(2026, 12, 18, 22, 30),
    );
    expect(plan.openable, isTrue, reason: plan.message);
    final verified = verifyFollowLaunchPlan(
      plan: plan,
      freshCatalog: catalog,
      activeScope: _scope,
    );
    expect(verified.openable, isTrue, reason: verified.message);
    expect(verified.episodeToken, 'S-E17');
    expect(verified.matchedFlag, 'L2');
    expect(verified.matchedIndex, 0);

    final flag = verified.matchedFlag!;
    final index = verified.matchedIndex!;
    final episodes = _detail.episodeList(flag);
    expect(episodes[index].name, '第17集');
    final session = PlayerSession(
      detail: _detail,
      site: _site,
      flag: flag,
      episodeIndex: index,
      episodes: episodes,
      initialPlay: PlayResult(url: episodes[index].url, flag: flag),
      startPositionMs: verified.startMs,
      versionId: verified.versionId,
    );

    final platform = _VideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: PlayerPage(session: session),
        ),
      ),
    );
    await _settle(tester);
    platform.initialized();
    await _settle(tester);
    expect(platform.openedUris.single, 'https://example.invalid/L2-17.mp4');
    expect(
      platform.seeks.any((d) => d.inMilliseconds == 120000),
      isTrue,
      reason: '应按所存位置 120000ms 定位，实际=${platform.seeks}',
    );
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('通知点击载荷进入追剧页后生成第17集精确会话', (tester) async {
    final app = await _app();
    app.debugSetConfig(const SiteConfig(sites: [_site]));
    app.favorites = [
      const FavoriteItem(
        key: 'site|show',
        name: '两线合成剧',
        createdAt: 1,
        updatedAt: 1,
        sourceKey: 'site',
        sourceName: '测试源',
        vodId: 'show',
      ),
    ];
    final reminderStore = FollowReminderStore(
      app.store,
      viewerId: app.activeViewerId,
    );
    final fakeBridge = FakeFollowNotificationBridge();
    final engine = FollowReminderEngine(
      state: reminderStore.load(),
      bridge: fakeBridge,
    );
    final now = DateTime(2026, 12, 18, 22, 30);
    engine.enableScope(app.followScope, book: FollowBook.empty(), now: now);
    engine.subscribe(
      app.followScope,
      _workId,
      title: '两线合成剧',
      episodeTokens: const {'S-E17'},
      now: now,
    );
    expect(await reminderStore.save(engine.state), isTrue);

    PlayerSession? launched;
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: FollowCenterPage(
            initialPayload: const FollowNotificationPayload(
              scope: _scope,
              workId: _workId,
              episodeToken: 'S-E17',
              reminderKey: 'reminder-key',
            ),
            notificationBridge: fakeBridge,
            catalogFetcher: (site, vodId, name) async => _detail,
            playerLauncher: (context, app, session) async {
              launched = session;
            },
          ),
        ),
      ),
    );
    await _settle(tester, 30);
    expect(launched, isNotNull, reason: '通知点击应进入同一打开路径');
    final session = launched!;
    expect(
      session.detail.episodeList(session.flag)[session.episodeIndex].name,
      '第17集',
    );
    expect(
      session.episodes[session.episodeIndex].url,
      'https://example.invalid/L2-17.mp4',
    );
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
    await tester.pump(const Duration(seconds: 3));
  });

  test('通知适配器把 B 的载荷 id/标题/正文与取消映射到系统通道', () async {
    const channel = MethodChannel('misatv/notifications');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'permission':
            case 'supportsBackground':
            case 'show':
              return true;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    const bridge = SystemFollowNotificationBridge();
    expect(await bridge.permission(), FollowNotificationPermission.granted);
    expect(await bridge.supportsBackground(), isTrue);
    final item = FollowReminderItem(
      key: 'reminder-key',
      scope: _scope,
      workId: _workId,
      workTitle: '两线合成剧',
      episodeToken: 'S-E17',
      episodeLabel: '第17集',
      schedule: FollowReminderSchedule(
        trust: FollowScheduleTrust.confirmed,
        detectedAt: DateTime(2026, 12, 18, 22, 30),
      ),
      title: '两线合成剧 更新了',
      body: '第17集 可播放',
      kidsMode: false,
    );
    final payload = FollowNotificationPayload(
      scope: _scope,
      workId: _workId,
      episodeToken: 'S-E17',
      reminderKey: 'reminder-key',
    );
    expect(await bridge.show(item, payload), isTrue);
    final showCall = calls.firstWhere((c) => c.method == 'show');
    final args = Map<String, dynamic>.from(showCall.arguments as Map);
    expect(args['title'], item.title);
    expect(args['body'], item.body);
    // MISA-05-02 A2：show 与 cancel 共用同一业务键，原生才能按 id 撤销。
    expect(args['id'], item.key);
    await bridge.cancel(const ['reminder-key']);
    expect(calls.any((c) => c.method == 'cancel'), isTrue);
  });
}
