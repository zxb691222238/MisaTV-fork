import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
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
import 'package:kniephos/ui/pages/history_page.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/models/viewer_identity.dart'
    show AssociationEvidence, AssociationState;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '乙源', type: 1, api: '');

class _HistorySource extends SourceService {
  _HistorySource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final Map<String, VodDetail> details = {};

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async => details['${site.key}|$id'];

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
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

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

HistoryItem _staleItem({
  String name = '合成长剧',
  String episodeName = 'S01E16',
  int episodeIndex = 15,
  String sourceKey = 'siteA',
  String sourceName = '甲源',
  String vodId = 'a1',
}) => HistoryItem(
  key: '$sourceKey|$vodId',
  name: name,
  updatedAt: 1000,
  sourceKey: sourceKey,
  sourceName: sourceName,
  vodId: vodId,
  flag: 'A',
  episodeName: episodeName,
  episodeIndex: episodeIndex,
  url: 'http://127.0.0.1:45678/play?token=stale',
  rawUrl: '',
  positionMs: 1398000,
  durationMs: 2700000,
);

Future<AppState> _makeApp(_HistorySource source, AppHttp http) async {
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
    app.playerSettings.copyWith(useFfmpeg: false, autoPlayNext: false),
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-r4-history-');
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

  group('R4 历史页点击与来源关联界面', () {
    testWidgets('点击失效且错季/缺集记录不自动开播并提示；唯一可信同集才进入播放器', (tester) async {
      final http = AppHttp();
      final source = _HistorySource(http);
      // 旧记录 S01E16，现详情只剩 S02E16 → 错季拒绝。
      source.details['siteA|a1'] = const VodDetail(
        id: 'a1',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['A'],
        episodes: {
          'A': [Episode(name: 'S02E16', url: 'A16')],
        },
      );
      final app = await _makeApp(source, http);
      app.history = [_staleItem()];
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_wrap(app, const Scaffold(body: HistoryPage())));
      await _pump(tester, 6);
      expect(find.text('合成长剧'), findsOneWidget);
      await tester.tap(find.text('合成长剧'));
      await _pump(tester, 30);
      // 第一条「正在重新获取」提示会占满 4 秒，第二条拒绝提示排在后面。
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(PlayerPage), findsNothing, reason: '错季不得自动开播');
      expect(find.textContaining('未自动续播'), findsWidgets, reason: '明确提示错季/缺集');

      // 旧线路下线但另一线路唯一同集 → 可续播。
      source.details['siteA|a1'] = const VodDetail(
        id: 'a1',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['B'],
        episodes: {
          'B': [
            Episode(name: 'S02E16', url: 'B16'),
            Episode(name: 'S02E17', url: 'B17'),
          ],
        },
      );
      app.history = [_staleItem(episodeName: 'S02E16', episodeIndex: 15)];
      await tester.pumpWidget(
        _wrap(
          app,
          const Scaffold(body: HistoryPage(key: ValueKey('history-2'))),
        ),
      );
      await _pump(tester, 6);
      await tester.tap(find.text('合成长剧'));
      await _pump(tester, 40);
      expect(find.byType(PlayerPage), findsOneWidget, reason: '唯一可信同集可续播');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
      await _pump(tester, 10);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('来源关联面板：跨源聚合、查看原始来源、拒绝/拆分/撤销接入界面', (tester) async {
      final http = AppHttp();
      final source = _HistorySource(http);
      final app = await _makeApp(source, http);
      app.history = [
        _staleItem(),
        _staleItem(sourceKey: 'siteB', sourceName: '乙源', vodId: 'b1'),
      ];
      final store = AssociationStore(app.store);
      await store.humanDecision(
        AssociationDecision(
          id: 'd-ui',
          memberKey: app.activeMemberKey,
          subscriptionKey: app.activeProfileId ?? '',
          canonicalKey: 'p1|合成长剧|2024|电视剧',
          pairKey: 'pair-ui',
          siteKey: 'siteB',
          flag: '线路',
          episodeName: 'S01E16',
          sourceTitle: '合成长剧',
          sourceSiteKey: 'siteA',
          sourceFlag: 'A',
          sourceEpisodeName: 'S01E16',
          state: AssociationState.candidate,
          decidedBy: AssociationEvidence.human,
          updatedAtMs: 100,
        ),
      );
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(app, const Scaffold(body: HistoryPage())));
      await _pump(tester, 6);

      await tester.tap(find.byKey(const Key('history-associations-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('来源关联与跨源历史'), findsOneWidget);
      expect(find.textContaining('合成长剧：2 条'), findsOneWidget, reason: '跨源历史聚合');
      expect(find.textContaining('甲源 / 乙源'), findsOneWidget);
      expect(find.textContaining('合成长剧 · siteB/线路'), findsOneWidget);

      // 查看原始来源。
      await tester.tap(find.byKey(const ValueKey('assoc-source-d-ui')));
      await tester.pump();
      expect(find.textContaining('原始来源：siteA · A · S01E16'), findsOneWidget);

      // 拒绝（人工决定）。
      await tester.tap(find.byKey(const ValueKey('assoc-reject-d-ui')));
      await _pump(tester, 4);
      expect(find.textContaining('已拒绝'), findsOneWidget);
      expect(
        AssociationStore(app.store).loadSync().decisions.single.state,
        AssociationState.rejected,
      );

      // 拆分并撤销回到上一步。
      await tester.tap(find.byKey(const ValueKey('assoc-split-d-ui')));
      await _pump(tester, 4);
      expect(find.textContaining('已拆分'), findsOneWidget);
      expect(
        AssociationStore(app.store).loadSync().decisions.single.state,
        AssociationState.split,
      );
      await tester.tap(find.byKey(const Key('assoc-undo')));
      await _pump(tester, 4);
      expect(
        AssociationStore(app.store).loadSync().decisions.single.state,
        AssociationState.rejected,
      );
      expect(find.textContaining('已拒绝'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
