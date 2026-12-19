import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/viewer_identity.dart' show AssociationState;
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/matching/association_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '乙源', type: 1, api: '');

VodDetail _originDetail() => VodDetail(
  id: 'a1',
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: const ['A', 'B'],
  episodes: {
    'A': [for (var i = 1; i <= 15; i++) Episode(name: '第$i集', url: 'A$i')],
    // 同站备用线倒序排列：第15集在第 0 项。
    'B': [for (var i = 15; i >= 1; i--) Episode(name: '第$i集', url: 'B$i')],
  },
);

VodDetail _siteBDetail() => VodDetail(
  id: 'b15',
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteB',
  flags: const ['线路'],
  episodes: {
    '线路': [
      for (var i = 1; i <= 15; i++) Episode(name: '第$i集', url: 'SITE_B_$i'),
    ],
  },
);

VodItem _siteBItem() => const VodItem(
  id: 'b15',
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteB',
);

class _ChainSource extends SourceService {
  _ChainSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final List<String> resolveRequests = [];
  final List<String> detailCalls = [];
  final Map<String, Future<List<VodItem>> Function()> searchHandlers = {};
  final Map<String, VodDetail> details = {};

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async {
    resolveRequests.add('${site.key}|$rawUrl');
    // 同站倒序备用线 B 取链失败。
    if (rawUrl.startsWith('B')) {
      return const PlayResult(url: '', flag: '', message: '备用线取链失败');
    }
    return PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: flag);
  }

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) {
    final handler = searchHandlers[site.key];
    if (handler == null) return Future.value(const []);
    return handler();
  }

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async {
    detailCalls.add('${site.key}|$id');
    return details['${site.key}|$id'];
  }
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<({int id, Duration position})> seekCalls = [];
  final Map<int, Duration> positions = {};
  final Map<int, Duration> durations = {};
  Duration defaultDuration = const Duration(minutes: 45);

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
    positions[id] = Duration.zero;
    return id;
  }

  void finishOpen(int id, {Duration? duration}) {
    final d = duration ?? durations[id] ?? defaultDuration;
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: d,
        size: const Size(1920, 1080),
      ),
    );
  }

  void emitPlaying(int id, bool playing) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: playing,
      ),
    );
  }

  void emitError(int id) {
    _events[id].addError(
      PlatformException(code: 'VideoError', message: '模拟内核错误'),
    );
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions[playerId] = position;
    seekCalls.add((id: playerId, position: position));
  }

  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async => emitPlaying(playerId, true);

  @override
  Future<void> pause(int playerId) async => emitPlaying(playerId, false);

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _app(
  _ChainSource source,
  AppHttp http, {
  List<SourceBean> sites = const [_siteA, _siteB],
}) async {
  final app = AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final runtime = await ViewerMemberRuntime.bootstrap(app.store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  final raw = jsonEncode({
    'sites': [
      for (final s in sites)
        {
          'key': s.key,
          'name': s.name,
          'type': s.type,
          'api': 'https://example.invalid/${s.key}/api.php',
        },
    ],
  });
  await app.restoreBackupData({
    'profiles': [
      {
        'id': 'p1',
        'name': '测试订阅',
        'url': '',
        'rawJson': raw,
        'importedAt': DateTime(2026).toIso8601String(),
        'siteCount': sites.length,
        'liveCount': 0,
      },
    ],
    'activeProfileId': 'p1',
  });
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      autoSwitchLine: true,
      autoPlayNext: false,
      useFfmpeg: false,
      immersiveMode: false,
    ),
  );
  return app;
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

Future<void> _pump(WidgetTester tester, int steps, {int ms = 20}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

PlayerPage _page({PlayResult? initialPlay, int startPositionMs = 1398000}) {
  final detail = _originDetail();
  return PlayerPage(
    key: UniqueKey(),
    session: PlayerSession(
      detail: detail,
      site: _siteA,
      flag: 'A',
      episodeIndex: 14,
      episodes: detail.episodeList('A'),
      initialPlay:
          initialPlay ??
          const PlayResult(url: 'https://example.invalid/A15.mp4', flag: 'A'),
      startPositionMs: startPositionMs,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-r4-chain-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    previousPlatform = VideoPlayerPlatform.instance;
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await supportDir.exists()) await supportDir.delete(recursive: true);
  });

  group('R4 PlayerPage 原始目标固定与跨源续播', () {
    testWidgets('同站倒序备用线取链失败后跨源：仍按最初第15集/23:18/原时长，成功后写正确历史并提示', (
      tester,
    ) async {
      final http = AppHttp();
      final source = _ChainSource(http);
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async => [_siteBItem()];
      source.details['siteB|b15'] = _siteBDetail();
      final app = await _app(source, http);
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      platform.positions[0] = const Duration(milliseconds: 1398000);
      // 让位置轮询把真实位置/时长写入播放器状态。
      await tester.pump(const Duration(milliseconds: 1200));
      await _pump(tester, 6);
      expect(platform.openedUris.length, 1);
      source.resolveRequests.clear();
      source.detailCalls.clear();
      platform.seekCalls.clear();

      // 播放内核报错（此时 value.position 会被内核清零，播放器必须用保存的最后有效位置）。
      platform.positions[0] = Duration.zero;
      platform.emitError(0);
      await tester.pump(const Duration(seconds: 6));
      for (var i = 0; i < 200; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (platform.openedUris.length > 1) break;
      }

      // 同站倒序备用线先被尝试且取链失败（证明走的是同站优先路径）。
      expect(
        source.resolveRequests,
        contains('siteA|B15'),
        reason: '倒序 B 线第15集（下标 0）先被尝试',
      );
      // 然后才跨源，且仍使用最初的第 15 集、原始位置与原时长做校验。
      expect(source.detailCalls, contains('siteB|b15'));
      expect(platform.openedUris.length, 2, reason: '同一时刻只保留一个控制器');
      expect(platform.openedUris.last, contains('SITE_B_15.mp4'));
      platform.finishOpen(1, duration: const Duration(minutes: 45));
      await _pump(tester, 20);
      expect(
        platform.seekCalls.any(
          (e) => e.id == 1 && e.position.inMilliseconds == 1398000,
        ),
        isTrue,
        reason: '跨源仍按最初 23:18 续播',
      );

      // 成功后写入正确历史条目并显示成功提示；再经一次定时保存补全片长。
      await _pump(tester, 10);
      expect(find.textContaining('已切换到其他源'), findsOneWidget);
      platform.positions[1] = const Duration(milliseconds: 1398000);
      await tester.pump(const Duration(milliseconds: 900));
      await _pump(tester, 6);
      await tester.pump(const Duration(seconds: 5));
      await _pump(tester, 30);
      final byKey = {for (final h in app.history) h.key: h};
      final cross = byKey['siteB|b15'];
      expect(cross, isNotNull, reason: '跨源成功后记录 siteB 历史');
      expect(cross!.episodeIndex, 14);
      expect(cross.episodeName, '第15集');
      expect(cross.positionMs, 1398000);
      expect(cross.durationMs, 2700000);
      final origin = byKey['siteA|a1'];
      expect(origin, isNotNull);
      expect(origin!.episodeIndex, 14);
      expect(origin.episodeName, '第15集');
      expect(
        app.history.where((h) => h.key == 'siteA|a1' && h.episodeIndex != 14),
        isEmpty,
        reason: '同站失败尝试不得留下错误历史',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('全失败时不留错误历史、不显示成功提示；人工拒绝写入关联并提示不再自动建议', (tester) async {
      final http = AppHttp();
      final source = _ChainSource(http);
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async => const [];
      final app = await _app(source, http);
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      platform.positions[0] = const Duration(milliseconds: 1398000);
      await tester.pump(const Duration(milliseconds: 1200));
      await _pump(tester, 6);
      platform.positions[0] = Duration.zero;
      platform.emitError(0);
      await tester.pump(const Duration(seconds: 6));
      for (var i = 0; i < 300; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (find.textContaining('没有找到其他源').evaluate().isNotEmpty) break;
      }
      expect(platform.openedUris.length, 1, reason: '全失败不得打开错误候选');
      expect(find.textContaining('已切换到其他源'), findsNothing);
      expect(find.textContaining('没有找到其他源'), findsWidgets);
      final byKey = {for (final h in app.history) h.key: h};
      expect(byKey.keys, ['siteA|a1']);
      expect(byKey['siteA|a1']!.episodeIndex, 14);
      expect(byKey['siteA|a1']!.episodeName, '第15集');
      expect(byKey['siteA|a1']!.positionMs, 1398000);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('两个无法区分候选弹确认框：点「拒绝此关联」写入人工拒绝决定且不自动切换', (tester) async {
      final http = AppHttp();
      final source = _ChainSource(http);
      final gate = Completer<void>();
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async {
        await gate.future;
        return [_siteBItem()];
      };
      source.details['siteB|b15'] = _siteBDetail();
      // 第二个候选：同标题不同源。
      const siteC = SourceBean(key: 'siteC', name: '丙源', type: 1, api: '');
      source.searchHandlers['siteC'] = () async {
        await gate.future;
        return const [
          VodItem(
            id: 'c15',
            name: '合成长剧',
            year: '2024',
            type: '电视剧',
            sourceKey: 'siteC',
          ),
        ];
      };
      source.details['siteC|c15'] = VodDetail(
        id: 'c15',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteC',
        flags: const ['线路'],
        episodes: {
          '线路': [
            for (var i = 1; i <= 15; i++)
              Episode(name: '第$i集', url: 'SITE_C_$i'),
          ],
        },
      );
      final app = await _app(
        source,
        http,
        sites: const [_siteA, _siteB, siteC],
      );
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      platform.positions[0] = const Duration(milliseconds: 1398000);
      await tester.pump(const Duration(milliseconds: 1200));
      await _pump(tester, 6);
      platform.emitError(0);
      await tester.pump(const Duration(seconds: 6));
      gate.complete();
      await _pump(tester, 200);

      expect(find.text('确认续播来源'), findsOneWidget);
      expect(platform.openedUris.length, 1, reason: '歧义候选不得自动单选');
      // 拒绝两个候选中的 siteB（确认框里所有拒绝按钮都映射到第一条记录的来源）。
      await tester.tap(find.text('拒绝此关联').first);
      await _pump(tester, 40);

      final decisions = AssociationStore(app.store).loadSync().decisions;
      expect(decisions, isNotEmpty);
      expect(
        decisions.any((d) => d.state == AssociationState.rejected),
        isTrue,
      );
      expect(decisions.first.memberKey, app.activeMemberKey);
      expect(decisions.first.subscriptionKey, 'p1');
      expect(find.textContaining('不再自动建议'), findsWidgets);
      expect(platform.openedUris.length, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
