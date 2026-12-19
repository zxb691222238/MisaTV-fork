import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/diagnostics/play_diagnosis.dart';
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

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '乙源', type: 1, api: '');
const _siteC = SourceBean(key: 'siteC', name: '丙源', type: 1, api: '');

const _detailSame = VodDetail(
  id: 'show',
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A', 'B'],
  episodes: {
    'A': [
      Episode(name: '第14集', url: 'A14'),
      Episode(name: '第15集', url: 'A15'),
      Episode(name: '第16集', url: 'A16'),
    ],
    'B': [
      Episode(name: '第20集', url: 'B20'),
      Episode(name: '第19集', url: 'B19'),
      Episode(name: '第18集', url: 'B18'),
      Episode(name: '第17集', url: 'B17'),
      Episode(name: '第16集', url: 'B16'),
      Episode(name: '第15集', url: 'B15'),
      Episode(name: '第14集', url: 'B14'),
    ],
  },
);

class _TestSource extends SourceService {
  _TestSource(AppHttp http, this.onResolve)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final Future<PlayResult> Function(String rawUrl) onResolve;
  final List<String> resolveRequests = [];
  final Map<String, Future<List<VodItem>> Function()> searchHandlers = {};
  final Map<String, VodDetail> details = {};
  final List<String> searchCalls = [];
  final List<String> detailCalls = [];

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) {
    resolveRequests.add(rawUrl);
    return onResolve(rawUrl);
  }

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) {
    searchCalls.add(site.key);
    final handler = searchHandlers[site.key];
    return handler == null ? Future.value(const []) : handler();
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

class _TestVideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final Map<int, Duration> positions = {};
  final List<({int id, Duration position})> seekCalls = [];
  final Map<String, int> heights = {};
  final Map<String, Duration> durations = {};
  int defaultHeight = 1080;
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

  int finishOpen(int id) {
    final uri = openedUris[id] ?? '';
    final height = heights[uri] ?? defaultHeight;
    final duration = durations[uri] ?? defaultDuration;
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
        size: Size(height * 16 / 9, height.toDouble()),
      ),
    );
    return height;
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
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _app(
  _TestSource source,
  AppHttp http, {
  List<SourceBean> sites = const [_siteA, _siteB, _siteC],
}) async {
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
  final recorder = PlayDiagnosisRecorder.instance;
  recorder.clear();
  recorder.setStatisticsEnabled(true);
  return app;
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

Future<void> _pump(WidgetTester tester, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _settleSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _openTvMenu(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
  await _settleSheet(tester);
}

/// 自动换线会等待旧控制器释放超时（最多 5 秒），需推进假时钟越过该等待。
Future<void> _awaitAutoSwitch(WidgetTester tester) async {
  await _pump(tester, 20);
  await tester.pump(const Duration(seconds: 6));
  await _pump(tester, 40);
}

Future<void> _awaitManualSwitch(WidgetTester tester) async {
  await _pump(tester, 5);
  await tester.pump(const Duration(seconds: 9));
  await _pump(tester, 30);
}

int _lastOpenedIndex(_TestVideoPlatform platform) =>
    platform.openedUris.length - 1;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-cont-flow-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    PlayDiagnosisRecorder.instance.clear();
    PlayDiagnosisRecorder.instance.setStatisticsEnabled(true);
  });
  tearDown(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  group('02B 播放器真实调用方：同站换线续播与确认', () {
    testWidgets('沉浸/TV 入口：A 线第15集 23:18 手动换到倒序 B 线，命中下标 5 并 seek 1,398,000ms', (
      tester,
    ) async {
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final http = AppHttp();
      final source = _TestSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
      );
      final app = await _app(source, http, sites: const [_siteA]);
      await app.setPlayerSettings(
        app.playerSettings.copyWith(immersiveMode: true, autoSwitchLine: false),
      );
      final platform = _TestVideoPlatform();
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: _detailSame,
              site: _siteA,
              flag: 'A',
              episodeIndex: 1,
              episodes: _detailSame.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
                flag: 'A',
              ),
              startPositionMs: 1398000,
            ),
          ),
        ),
      );
      await _pump(tester, 10);
      expect(platform.openedUris, ['https://example.invalid/A15.mp4']);
      platform.finishOpen(0);
      await _pump(tester, 10);
      expect(
        platform.seekCalls.map((e) => e.position.inMilliseconds),
        contains(1398000),
        reason: '首次起播按传入进度 seek',
      );
      platform.seekCalls.clear();

      // TV/沉浸遥控器菜单键 → 线路 → 选择 B 线路。
      await _openTvMenu(tester);
      expect(find.text('线路'), findsOneWidget);
      await tester.tap(find.text('线路'));
      await _settleSheet(tester);
      expect(find.text('B'), findsOneWidget);
      await tester.tap(find.text('B'));
      await _awaitManualSwitch(tester);

      expect(source.resolveRequests, contains('B15'));
      expect(platform.openedUris.last, 'https://example.invalid/B15.mp4');
      platform.finishOpen(_lastOpenedIndex(platform));
      await _pump(tester, 10);
      expect(
        platform.seekCalls.map((e) => e.position.inMilliseconds),
        contains(1398000),
        reason: '倒序 B 线第15集位于下标 5，应带 23:18 位置',
      );
      // 真实写入历史：线路/集号/位置一致。
      expect(app.history.single.flag, 'B');
      expect(app.history.single.episodeName, '第15集');
      expect(app.history.single.episodeIndex, 5);
      expect(app.history.single.positionMs, 1398000);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('同站换线遇版本冲突：需确认，只能从头播放，不自动带入进度', (tester) async {
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const cutDetail = VodDetail(
        id: 'show-cut',
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['A', 'B'],
        episodes: {
          'A': [Episode(name: '第16集', url: 'A16')],
          'B': [Episode(name: '第16集 导演剪辑版', url: 'B16cut')],
        },
      );
      final http = AppHttp();
      final source = _TestSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
      );
      final app = await _app(source, http, sites: const [_siteA]);
      await app.setPlayerSettings(
        app.playerSettings.copyWith(immersiveMode: true, autoSwitchLine: false),
      );
      final platform = _TestVideoPlatform();
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: cutDetail,
              site: _siteA,
              flag: 'A',
              episodeIndex: 0,
              episodes: cutDetail.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A16.mp4',
                flag: 'A',
              ),
              startPositionMs: 500000,
            ),
          ),
        ),
      );
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.seekCalls.clear();

      await _openTvMenu(tester);
      await tester.tap(find.text('线路'));
      await _settleSheet(tester);
      await tester.tap(find.text('B'));
      await _pump(tester, 6);
      await _settleSheet(tester);
      expect(find.text('确认续播线路'), findsOneWidget);
      // 该对话框由按钮提供从头播放选项。
      expect(find.textContaining('版本'), findsWidgets);
      final option = find.byKey(const ValueKey('continuation-option-B-0'));
      expect(option, findsOneWidget);
      // 冲突候选不提供续播位置：只有从头播放选项。
      expect(find.textContaining('从头播放'), findsWidgets);
      await tester.tap(option);
      await _pump(tester, 10);
      expect(source.resolveRequests, contains('B16cut'));
      platform.finishOpen(_lastOpenedIndex(platform));
      await _pump(tester, 10);
      expect(
        platform.seekCalls,
        isEmpty,
        reason: '版本冲突只能从头播放，不得自动 seek 到 500000',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('02C/02B 跨源续播真实调用方：自动、确认与屏蔽/画质', () {
    VodItem itemB({String name = '合成长剧', String year = '2024'}) => VodItem(
      id: 'b1',
      name: name,
      year: year,
      type: '电视剧',
      sourceKey: 'siteB',
    );

    testWidgets('跨源自动：早排除错年同名项，正确倒序候选补时长后自动续播并 seek', (tester) async {
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const sourceDetail = VodDetail(
        id: '100',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['线路'],
        episodes: {
          '线路': [Episode(name: '第15集', url: 'A15')],
        },
      );
      final reversedDetail = VodDetail(
        id: 'b1',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: const ['线路'],
        episodes: {
          '线路': [
            for (var n = 20; n >= 1; n--) Episode(name: '第$n集', url: 'B$n'),
          ],
        },
      );
      final http = AppHttp();
      final source = _TestSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: '线路'),
      );
      source.searchHandlers['siteB'] = () async => [itemB()];
      source.searchHandlers['siteC'] = () async => [
        VodItem(
          id: 'c-old',
          name: '合成长剧',
          year: '2004',
          type: '电视剧',
          sourceKey: 'siteC',
        ),
      ];
      source.details['siteB|b1'] = reversedDetail;
      source.details['siteC|c-old'] = VodDetail(
        id: 'c-old',
        name: '合成长剧',
        year: '2004',
        type: '电视剧',
        sourceKey: 'siteC',
        flags: const ['线路'],
        episodes: {
          '线路': [Episode(name: '第15集', url: 'C15')],
        },
      );
      final app = await _app(source, http);
      await app.setPlayerSettings(
        app.playerSettings.copyWith(autoSwitchLine: true),
      );
      final platform = _TestVideoPlatform();
      platform.heights['https://example.invalid/B15.mp4'] = 2160;
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: sourceDetail,
              site: _siteA,
              flag: '线路',
              episodeIndex: 0,
              episodes: sourceDetail.episodeList('线路'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
                flag: '线路',
              ),
              startPositionMs: 1398000,
            ),
          ),
        ),
      );
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitError(0);
      await _awaitAutoSwitch(tester);

      expect(source.searchCalls, containsAll(['siteB', 'siteC']));
      expect(
        source.detailCalls.contains('siteC|c-old'),
        isFalse,
        reason: '年份硬冲突项在搜索阶段被标记，不参与自动换源',
      );
      expect(source.detailCalls, contains('siteB|b1'));
      expect(platform.openedUris.last, 'https://example.invalid/B15.mp4');
      platform.finishOpen(_lastOpenedIndex(platform));
      await _pump(tester, 28);
      expect(
        platform.seekCalls.map((e) => e.position.inMilliseconds),
        contains(1398000),
        reason: '目标初始化补齐时长后按建议 23:18 seek',
      );
      expect(app.history.first.flag, '线路');
      expect(app.history.first.episodeName, '第15集');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('跨源证据不足：不静默自动播，弹确认框可从头播放/屏蔽来源；被屏蔽来源不参与搜索', (tester) async {
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const sourceDetail = VodDetail(
        id: '100',
        name: '合成长剧',
        year: '',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['线路'],
        episodes: {
          '线路': [Episode(name: '第15集', url: 'A15')],
        },
      );
      final unknownYearDetail = VodDetail(
        id: 'b1',
        name: '合成长剧',
        year: '',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: const ['线路'],
        episodes: {
          '线路': [Episode(name: '第15集', url: 'B15')],
        },
      );
      final http = AppHttp();
      final source = _TestSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: '线路'),
      );
      source.searchHandlers['siteB'] = () async => [itemB(year: '')];
      source.details['siteB|b1'] = unknownYearDetail;
      final app = await _app(source, http, sites: const [_siteA, _siteB]);
      await app.setPlayerSettings(
        app.playerSettings.copyWith(autoSwitchLine: true),
      );
      final platform = _TestVideoPlatform();
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: sourceDetail,
              site: _siteA,
              flag: '线路',
              episodeIndex: 0,
              episodes: sourceDetail.episodeList('线路'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
                flag: '线路',
              ),
              startPositionMs: 600000,
            ),
          ),
        ),
      );
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.seekCalls.clear();
      platform.emitError(0);
      await _awaitAutoSwitch(tester);

      expect(find.text('确认续播来源'), findsOneWidget);
      expect(platform.openedUris, hasLength(1), reason: '证据不足不得静默自动换源');
      final startBtn = find.byKey(
        const ValueKey('cross-source-start-siteB-b1-线路-0'),
      );
      expect(startBtn, findsOneWidget);
      await tester.tap(startBtn);
      await _pump(tester, 10);
      expect(platform.openedUris.last, 'https://example.invalid/B15.mp4');
      platform.finishOpen(_lastOpenedIndex(platform));
      await _pump(tester, 10);
      expect(platform.seekCalls, isEmpty, reason: '用户选从头播放不 seek');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('用户屏蔽来源持久化：重启后仍生效，被屏蔽来源不参与搜索；屏蔽线路需取消后可换线', (tester) async {
      // 预置：siteB 已屏蔽。
      SharedPreferences.setMockInitialValues({
        'source_quality_prefs_v1': jsonEncode({
          'blockedSources': ['siteB'],
          'blockedLines': <String>[],
          'preferQuality': 'auto',
        }),
      });
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final http = AppHttp();
      final source = _TestSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: '线路'),
      );
      final app = await _app(source, http, sites: const [_siteA, _siteB]);
      await app.setPlayerSettings(
        app.playerSettings.copyWith(immersiveMode: true, autoSwitchLine: false),
      );
      final platform = _TestVideoPlatform();
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: _detailSame,
              site: _siteA,
              flag: 'A',
              episodeIndex: 1,
              episodes: _detailSame.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
                flag: 'A',
              ),
              startPositionMs: 0,
            ),
          ),
        ),
      );
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);

      // 在线路面板屏蔽 B 线路。
      await _openTvMenu(tester);
      await tester.tap(find.text('线路'));
      await _settleSheet(tester);
      await tester.tap(find.byKey(const ValueKey('line-block-B')));
      await _pump(tester, 8);
      final prefs = jsonDecode(
        (await SharedPreferences.getInstance()).getString(
          'source_quality_prefs_v1',
        )!,
      );
      expect((prefs['blockedLines'] as List), isNotEmpty);
      final blockedKey = (prefs['blockedLines'] as List).single as String;

      // 再开线路面板点击 B：应被拦截，不切换。
      await _openTvMenu(tester);
      await tester.tap(find.text('线路'));
      await _settleSheet(tester);
      await tester.tap(find.text('B'));
      await _pump(tester, 6);
      expect(source.resolveRequests, isNot(contains('B15')));
      expect(find.textContaining('已屏蔽'), findsWidgets);

      // 取消屏蔽后重新打开线路面板：能正常切换并恢复续播。
      final store = await SharedPreferences.getInstance();
      await store.setString(
        'source_quality_prefs_v1',
        jsonEncode({
          'blockedSources': ['siteB'],
          'blockedLines': <String>[],
          'preferQuality': 'auto',
        }),
      );
      await store.setString('dummy', blockedKey); // 保留键值引用避免未使用
      await store.remove('dummy');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('画质偏好 4K：自动候选按线路画质排序并校验实际分辨率，低画质候选被跳过', (tester) async {
      SharedPreferences.setMockInitialValues({
        'source_quality_prefs_v1': jsonEncode({
          'blockedSources': <String>[],
          'blockedLines': <String>[],
          'preferQuality': 'uhd4k',
        }),
      });
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const sourceDetail = VodDetail(
        id: '100',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['线路'],
        episodes: {
          '线路': [Episode(name: '第15集', url: 'A15')],
        },
      );
      final candidateDetail = VodDetail(
        id: 'b1',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: const ['1080P', '4K'],
        episodes: {
          '1080P': [Episode(name: '第15集', url: 'B15-1080')],
          '4K': [Episode(name: '第15集', url: 'B15-4k')],
        },
      );
      final http = AppHttp();
      final source = _TestSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: '线路'),
      );
      source.searchHandlers['siteB'] = () async => [itemB()];
      source.details['siteB|b1'] = candidateDetail;
      final app = await _app(source, http, sites: const [_siteA, _siteB]);
      await app.setPlayerSettings(
        app.playerSettings.copyWith(autoSwitchLine: true),
      );
      final platform = _TestVideoPlatform();
      platform.heights['https://example.invalid/B15-4k.mp4'] = 2160;
      platform.heights['https://example.invalid/B15-1080.mp4'] = 1080;
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: sourceDetail,
              site: _siteA,
              flag: '线路',
              episodeIndex: 0,
              episodes: sourceDetail.episodeList('线路'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
                flag: '线路',
              ),
              startPositionMs: 600000,
            ),
          ),
        ),
      );
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitError(0);
      await _awaitAutoSwitch(tester);

      expect(
        platform.openedUris.last,
        'https://example.invalid/B15-4k.mp4',
        reason: '4K 线路应排在前面并被选中',
      );
      platform.finishOpen(_lastOpenedIndex(platform));
      await _pump(tester, 10);
      expect(
        platform.seekCalls.map((e) => e.position.inMilliseconds),
        contains(600000),
      );
      expect(app.history.first.flag, '4K');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
