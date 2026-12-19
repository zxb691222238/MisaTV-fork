// F2 / F3 生产入口：真实 PlayerPage 自动换源与手选候选身份一致、自动/人工关联分离。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import 'package:kniephos/services/matching/association_store.dart';
import 'package:kniephos/services/matching/episode_continuation.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '乙源', type: 1, api: '');

VodDetail _source(String episodeName) => VodDetail(
  id: 'a1',
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: const ['A'],
  episodes: {
    'A': [Episode(name: episodeName, url: 'A16')],
  },
);

VodItem _item(String id) => VodItem(
  id: id,
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteB',
);

VodDetail _detail(String id, String episodeName) => VodDetail(
  id: id,
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteB',
  flags: const ['线路'],
  episodes: {
    '线路': [Episode(name: episodeName, url: 'siteB_${id}_16')],
  },
);

class _ResolveSource extends SourceService {
  _ResolveSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final Map<String, Future<List<VodItem>> Function()> searchHandlers = {};
  final Map<String, VodDetail> details = {};
  final List<String> detailCalls = [];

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

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async =>
      PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: flag);
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final Map<int, Duration> positions = {};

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

  void finishOpen(int id) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 45),
        size: const Size(1920, 1080),
      ),
    );
  }

  void emitError(int id) {
    _events[id].addError(
      PlatformException(code: 'VideoError', message: '模拟内核错误'),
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

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions[playerId] = position;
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
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _makeApp(_ResolveSource source, AppHttp http) async {
  final app = AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final raw = jsonEncode({
    'sites': [
      for (final s in const [_siteA, _siteB])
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
        'siteCount': 2,
        'liveCount': 0,
      },
    ],
    'activeProfileId': 'p1',
  });
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      autoSwitchLine: true,
      useFfmpeg: false,
      autoPlayNext: false,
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

Future<void> _startPlayback(
  WidgetTester tester,
  AppState app,
  _ResolveSource source,
  _Platform platform,
  String sourceEpisode,
) async {
  await tester.binding.setSurfaceSize(const Size(1280, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _wrap(
      app,
      PlayerPage(
        key: UniqueKey(),
        session: PlayerSession(
          detail: _source(sourceEpisode),
          site: _siteA,
          flag: 'A',
          episodeIndex: 0,
          episodes: _source(sourceEpisode).episodeList('A'),
          initialPlay: const PlayResult(
            url: 'https://example.invalid/A16.mp4',
            flag: 'A',
          ),
          startPositionMs: 600000,
        ),
      ),
    ),
  );
  await _pump(tester, 10);
  platform.finishOpen(0);
  await _pump(tester, 10);
  platform.emitPlaying(0, true);
  await tester.pump(const Duration(milliseconds: 1200));
}

Future<void> _waitAutoSearch(WidgetTester tester, _Platform platform) async {
  platform.emitError(0);
  await tester.pump(const Duration(seconds: 6));
  for (var i = 0; i < 150; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (platform.openedUris.length > 1) break;
    if (find.text('确认续播来源').evaluate().isNotEmpty) break;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VideoPlayerPlatform previousPlatform;
  late Directory supportDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-03c-f23-');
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

  testWidgets('F2 自动换源：同站同名同线路错季第一条、正确第二条 → 必须打开第二条并记录其关联', (tester) async {
    final http = AppHttp();
    final source = _ResolveSource(http);
    // 两个同名/同线路/同集号的条目，仅 b2 符合 S02E16。
    source.details['siteB|b1'] = _detail('b1', 'S01E16');
    source.details['siteB|b2'] = _detail('b2', 'S02E16');
    source.searchHandlers['siteA'] = () async => const [];
    source.searchHandlers['siteB'] = () async => [_item('b1'), _item('b2')];
    final app = await _makeApp(source, http);
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;

    await _startPlayback(tester, app, source, platform, 'S02E16');
    await _waitAutoSearch(tester, platform);

    expect(
      platform.openedUris.last,
      'https://example.invalid/siteB_b2_16.mp4',
      reason: '必须按 candidateIndex 使用第二条正确季条目，不得回落第一条',
    );
    platform.finishOpen(platform.openedUris.length - 1);
    await _pump(tester, 15);
    expect(platform.openedUris.length, 2, reason: '单控制器，失败后仅打开一次候选');

    final data = AssociationStore(app.store).loadSync();
    expect(data.decisions, hasLength(1));
    final d = data.decisions.single;
    expect(
      d.decidedBy.name,
      'trustedMetadata',
      reason: '自动成功只能记自动候选，不能写 human',
    );
    expect(d.state.name, 'candidate');
    expect(d.id, contains('b2'), reason: '决定 ID 含候选条目身份');
    expect(d.id, isNot(contains('|b1|')));
    final expectedPair = crossSourceAssociationPairKey(
      sourceDetail: _source('S02E16'),
      sourceSiteKey: 'siteA',
      sourceProfileId: 'p1',
      candidateDetail: _detail('b2', 'S02E16'),
      candidateSiteKey: 'siteB',
      candidateItem: _item('b2'),
    );
    expect(d.pairKey, expectedPair, reason: '关联对键对应实际打开的 b2 条目');
    expect(data.undoStack, isEmpty, reason: '自动结果不占人工撤销栈');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('F2/F3 手选第二条、调换返回顺序与人工拒绝：决定与打开条目一一对应', (tester) async {
    Future<_Platform> runScenario({
      required List<String> order,
      required String pickId,
      required bool reject,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final http = AppHttp();
      final source = _ResolveSource(http);
      for (final id in const ['b1', 'b2']) {
        source.details['siteB|$id'] = _detail(id, 'S02E16');
      }
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async => [
        for (final id in order) _item(id),
      ];
      final app = await _makeApp(source, http);
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      await _startPlayback(tester, app, source, platform, 'S02E16');
      await _waitAutoSearch(tester, platform);
      expect(find.text('确认续播来源'), findsOneWidget);
      expect(platform.openedUris, hasLength(1), reason: '歧义候选不自动换源');
      // 两个候选控件 key 必须包含各自条目 ID，互不冲突。
      expect(
        find.byKey(ValueKey('cross-source-start-siteB-${order[0]}-线路-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('cross-source-start-siteB-${order[1]}-线路-0')),
        findsOneWidget,
      );
      if (reject) {
        await tester.tap(
          find.byKey(ValueKey('cross-source-reject-siteB-$pickId-线路-0')),
        );
        await _pump(tester, 10);
        expect(platform.openedUris, hasLength(1));
        final data = AssociationStore(app.store).loadSync();
        expect(data.decisions, hasLength(1), reason: '拒绝只记录选中的条目');
        final d = data.decisions.single;
        expect(d.id, contains('|$pickId|'));
        expect(d.state.name, 'rejected');
        expect(d.decidedBy.name, 'human');
        expect(data.undoStack, hasLength(1), reason: '人工拒绝进入撤销栈');
        // 迟到的自动成功不得覆盖人工拒绝。
        final lateAuto = await AssociationStore(app.store)
            .applyAutomaticSuggestion(
              AssociationDecision(
                id: d.id,
                memberKey: d.memberKey,
                subscriptionKey: d.subscriptionKey,
                canonicalKey: d.canonicalKey,
                pairKey: d.pairKey,
                siteKey: d.siteKey,
                flag: d.flag,
                episodeName: d.episodeName,
                sourceTitle: d.sourceTitle,
                sourceSiteKey: d.sourceSiteKey,
                sourceFlag: d.sourceFlag,
                sourceEpisodeName: d.sourceEpisodeName,
                state: AssociationState.candidate,
                decidedBy: AssociationEvidence.trustedMetadata,
                updatedAtMs: d.updatedAtMs + 100,
              ),
            );
        expect(lateAuto.decisions.single.state, AssociationState.rejected);
        expect(lateAuto.decisions.single.decidedBy, AssociationEvidence.human);
        return platform;
      }
      await tester.tap(
        find.byKey(ValueKey('cross-source-start-siteB-$pickId-线路-0')),
      );
      await _pump(tester, 10);
      expect(platform.openedUris.last, contains('siteB_${pickId}_16'));
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 15);
      final data = AssociationStore(app.store).loadSync();
      expect(data.decisions, hasLength(1));
      final d = data.decisions.single;
      expect(d.id, contains('|$pickId|'));
      expect(d.state.name, 'confirmed');
      expect(d.decidedBy.name, 'human');
      expect(data.undoStack, hasLength(1), reason: '人工确认进入撤销栈');
      // 已确认后再次自动匹配不得降级为自动候选。
      final again = await AssociationStore(app.store).applyAutomaticSuggestion(
        AssociationDecision(
          id: d.id,
          memberKey: d.memberKey,
          subscriptionKey: d.subscriptionKey,
          canonicalKey: d.canonicalKey,
          pairKey: d.pairKey,
          siteKey: d.siteKey,
          flag: d.flag,
          episodeName: d.episodeName,
          sourceTitle: d.sourceTitle,
          sourceSiteKey: d.sourceSiteKey,
          sourceFlag: d.sourceFlag,
          sourceEpisodeName: d.sourceEpisodeName,
          state: AssociationState.candidate,
          decidedBy: AssociationEvidence.trustedMetadata,
          updatedAtMs: d.updatedAtMs + 100,
        ),
      );
      expect(again.decisions.single.state, AssociationState.confirmed);
      expect(again.decisions.single.decidedBy, AssociationEvidence.human);
      return platform;
    }

    // 原始顺序：人工点第二条（b2）。
    final p1 = await runScenario(
      order: const ['b1', 'b2'],
      pickId: 'b2',
      reject: false,
    );
    expect(p1.openedUris.last, contains('siteB_b2_16'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 调换返回顺序：仍能按条目身份点选原第二条（b1）。
    final p2 = await runScenario(
      order: const ['b2', 'b1'],
      pickId: 'b1',
      reject: false,
    );
    expect(p2.openedUris.last, contains('siteB_b1_16'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 拒绝第二条 b2：只影响 b2。
    await runScenario(order: const ['b1', 'b2'], pickId: 'b2', reject: true);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
