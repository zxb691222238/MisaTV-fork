import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/matching/source_ranking.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '快源', type: 1, api: '');
const _siteC = SourceBean(key: 'siteC', name: '慢源', type: 1, api: '');

const _sourceDetail = VodDetail(
  id: 'a1',
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第15集', url: 'A15')],
  },
);

VodDetail _candidateDetail(String site, String id) => VodDetail(
  id: id,
  name: '合成长剧',
  year: '2024',
  type: '电视剧',
  sourceKey: site,
  flags: const ['线路'],
  episodes: {
    '线路': [Episode(name: '第15集', url: '${site}_15')],
  },
);

VodItem _item(String site, String id) =>
    VodItem(id: id, name: '合成长剧', year: '2024', type: '电视剧', sourceKey: site);

class _StreamSource extends SourceService {
  _StreamSource(AppHttp http, this.onResolve)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final Future<PlayResult> Function(String rawUrl) onResolve;
  final List<String> events = [];
  final List<String> detailCalls = [];
  final List<String> resolveRequests = [];
  final Map<String, Future<List<VodItem>> Function()> searchHandlers = {};
  final Map<String, VodDetail> details = {};
  final Map<String, Future<PlayResult?> Function(String raw)> resolveHandlers =
      {};

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) {
    resolveRequests.add(rawUrl);
    events.add('resolve:$rawUrl');
    final h = resolveHandlers[rawUrl];
    if (h != null) {
      return h(
        rawUrl,
      ).then((v) => v ?? const PlayResult(url: '', flag: '', message: '没有地址'));
    }
    return onResolve(rawUrl);
  }

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) {
    events.add('search:${site.key}:start');
    final handler = searchHandlers[site.key];
    if (handler == null) return Future.value(const []);
    return handler().then((value) {
      events.add('search:${site.key}:return');
      return value;
    });
  }

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async {
    detailCalls.add('${site.key}|$id');
    events.add('detail:${site.key}|$id');
    return details['${site.key}|$id'];
  }

  @override
  void cancelSearchRound(int round) {
    events.add('cancel:$round');
    super.cancelSearchRound(round);
  }
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<({int id, Duration position})> seekCalls = [];
  final Map<int, Duration> positions = {};
  final Map<String, int> heights = {};
  final Map<String, Duration> durations = {};
  int defaultHeight = 1080;
  Duration defaultDuration = const Duration(minutes: 45);
  final List<String> events = [];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
    positions[id] = Duration.zero;
    events.add('init:${options.dataSource.uri}');
    return id;
  }

  void finishOpen(int id) {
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
    seekCalls.add((id: playerId, position: position));
    events.add('seek:${openedUris[playerId]}:${position.inMilliseconds}');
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

Future<AppState> _app(_StreamSource source, AppHttp http) async {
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
      for (final s in const [_siteA, _siteB, _siteC])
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
        'siteCount': 3,
        'liveCount': 0,
      },
    ],
    'activeProfileId': 'p1',
  });
  await app.setPlayerSettings(
    app.playerSettings.copyWith(immersiveMode: true, autoSwitchLine: true),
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
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-r3-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
  });
  tearDown(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  group('R3 真实 PlayerPage 流式提前验证与搜索轮次/缓存', () {
    testWidgets('快源 1s 返回时慢源仍挂起：详情/取链/初始化/实际 seek 已发生并记录顺序', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final previous = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final http = AppHttp();
      final slow = Completer<List<VodItem>>();
      final source = _StreamSource(
        http,
        (raw) async => PlayResult(url: 'https://example.invalid/$raw.mp4'),
      );
      source.details['siteB|b1'] = _candidateDetail('siteB', 'b1');
      source.details['siteC|c1'] = _candidateDetail('siteC', 'c1');
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async {
        await Future<void>.delayed(const Duration(seconds: 1));
        return [_item('siteB', 'b1')];
      };
      source.searchHandlers['siteC'] = () => slow.future;
      final app = await _app(source, http);
      final platform = _Platform();
      platform.heights['https://example.invalid/siteB_15.mp4'] = 1080;
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: _sourceDetail,
              site: _siteA,
              flag: 'A',
              episodeIndex: 0,
              episodes: _sourceDetail.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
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
      // 让播放器进入播放并轮询位置，把 600000ms 写入控制器值（错误事件携带真实位置）。
      platform.emitPlaying(0, true);
      await tester.pump(const Duration(milliseconds: 1200));
      platform.seekCalls.clear();
      platform.events.clear();
      source.events.clear();

      platform.emitError(0);
      // 旧控制器释放最多等待 5 秒（假时钟直接越过）；随后快源 1s 返回，
      // 慢源仍未完成。
      await tester.pump(const Duration(seconds: 6));
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (source.detailCalls.contains('siteB|b1') &&
            platform.openedUris.length > 1) {
          break;
        }
      }
      expect(slow.isCompleted, isFalse, reason: '慢源仍挂起时快源已验证');
      expect(source.detailCalls, contains('siteB|b1'));
      expect(platform.openedUris.last, contains('siteB_15'));
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 10);
      expect(
        platform.seekCalls.any(
          (e) =>
              e.id == platform.openedUris.length - 1 &&
              e.position.inMilliseconds == 600000,
        ),
        isTrue,
        reason: '目标初始化后执行真实 seek 600000',
      );

      final merged = [...source.events, ...platform.events];
      int idx(String prefix) => merged.indexWhere((e) => e.startsWith(prefix));
      final searchB = idx('search:siteB:return');
      final detailB = idx('detail:siteB|b1');
      final resolveB = idx('resolve:siteB_15');
      final initB = idx('init:https://example.invalid/siteB_15.mp4');
      final seekB = idx('seek:https://example.invalid/siteB_15.mp4:600000');
      expect(searchB, greaterThanOrEqualTo(0));
      expect(detailB, greaterThan(searchB));
      expect(resolveB, greaterThan(detailB));
      expect(initB, greaterThan(resolveB));
      expect(seekB, greaterThan(initB));
      expect(source.events.any((e) => e.startsWith('cancel:')), isTrue);
      expect(
        platform.openedUris.where((u) => u != null).length,
        2,
        reason: '只有一个播放控制器沿用，不并发多控制器',
      );

      slow.complete([_item('siteC', 'c1')]);
      await _pump(tester, 15);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('第一候选验证失败后继续等待慢源并自动播第二候选', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final previous = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final http = AppHttp();
      final slow = Completer<List<VodItem>>();
      final source = _StreamSource(
        http,
        (raw) async => PlayResult(url: 'https://example.invalid/$raw.mp4'),
      );
      // siteB 详情标题不匹配 -> 验证失败跳过；siteC 正确。
      source.details['siteB|b1'] = const VodDetail(
        id: 'b1',
        name: '完全不同的作品',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: ['线路'],
        episodes: {
          '线路': [Episode(name: '第15集', url: 'siteB_15')],
        },
      );
      source.details['siteC|c1'] = _candidateDetail('siteC', 'c1');
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return [_item('siteB', 'b1')];
      };
      source.searchHandlers['siteC'] = () => slow.future;
      final app = await _app(source, http);
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: _sourceDetail,
              site: _siteA,
              flag: 'A',
              episodeIndex: 0,
              episodes: _sourceDetail.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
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
      platform.emitError(0);
      await tester.pump(const Duration(seconds: 6));
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (source.detailCalls.contains('siteB|b1')) break;
      }
      expect(source.detailCalls, contains('siteB|b1'));
      expect(platform.openedUris.length, 1, reason: '第一候选被拒后不打开');
      // 释放慢源 -> 仍能收到并验证第二候选。
      slow.complete([_item('siteC', 'c1')]);
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (platform.openedUris.length > 1) break;
      }
      expect(source.detailCalls, contains('siteC|c1'));
      expect(platform.openedUris.last, contains('siteC_15'));
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 10);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('两个已到达无法区分的候选一起评估并提示，不自动切换', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final previous = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final http = AppHttp();
      final gate = Completer<void>();
      final source = _StreamSource(
        http,
        (raw) async => PlayResult(url: 'https://example.invalid/$raw.mp4'),
      );
      source.details['siteB|b1'] = _candidateDetail('siteB', 'b1');
      source.details['siteC|c1'] = _candidateDetail('siteC', 'c1');
      source.searchHandlers['siteA'] = () async => const [];
      source.searchHandlers['siteB'] = () async {
        await gate.future;
        return [_item('siteB', 'b1')];
      };
      source.searchHandlers['siteC'] = () async {
        await gate.future;
        return [_item('siteC', 'c1')];
      };
      final app = await _app(source, http);
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;

      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: _sourceDetail,
              site: _siteA,
              flag: 'A',
              episodeIndex: 0,
              episodes: _sourceDetail.episodeList('A'),
              initialPlay: const PlayResult(
                url: 'https://example.invalid/A15.mp4',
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
      platform.emitError(0);
      await tester.pump(const Duration(seconds: 6));
      gate.complete();
      await _pump(tester, 120);
      expect(source.detailCalls.toSet(), containsAll(['siteB|b1', 'siteC|c1']));
      expect(find.text('确认续播来源'), findsOneWidget);
      expect(platform.openedUris.length, 1, reason: '两个同时到达候选不得自动单选');
      await tester.tap(find.text('取消'));
      await _pump(tester, 10);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    test('SearchService 只能取消自己的轮次；缓存命中重算 autoFilter 排除项', () async {
      SharedPreferences.setMockInitialValues({});
      final http = AppHttp();
      final source = _StreamSource(
        http,
        (raw) async => PlayResult(url: 'https://example.invalid/$raw.mp4'),
      );
      var searchCalls = 0;
      final items = [
        VodItem(
          id: 'y24',
          name: '同名剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 'siteB',
        ),
        VodItem(
          id: 'y23',
          name: '同名剧',
          year: '2023',
          type: '电视剧',
          sourceKey: 'siteB',
        ),
      ];
      source.searchHandlers['siteB'] = () async {
        searchCalls++;
        return items;
      };
      final service = SearchService(source);
      Future<SearchProgress> lastOf(Stream<SearchProgress> stream) async {
        SearchProgress? last;
        await for (final p in stream) {
          last = p;
        }
        return last!;
      }

      // 1) 普通查询（写入关键词缓存，无排除项）。
      final normal1 = await lastOf(service.search('同名剧', const [_siteB]));
      expect(normal1.autoExclusions, isEmpty);
      expect(normal1.aggregatedItems, hasLength(2));

      // 2) 同名不同年份自动查询命中同一缓存：按本轮 autoFilter 重算排除项。
      final filter = AutoSwitchSearchFilter(
        titleKeyOf: (name) => name.trim().toLowerCase(),
        sourceTitleKey: '同名剧',
        sourceYear: '2024',
        sourceType: '电视剧',
      );
      final auto = await lastOf(
        service.search('同名剧', const [_siteB], autoFilter: filter),
      );
      expect(auto.autoExclusions.keys, contains('siteB|y23'));
      expect(auto.autoExclusions.containsKey('siteB|y24'), isFalse);

      // 3) 再次普通查询命中缓存：不得残留上一轮自动查询的排除项。
      final normal2 = await lastOf(service.search('同名剧', const [_siteB]));
      expect(normal2.autoExclusions, isEmpty);
      expect(searchCalls, 1, reason: '三次命中同一关键词缓存');

      // 4) 用户新开搜索轮次后，旧轮次取消请求不得误取消新轮次。
      final gate = Completer<void>();
      source.searchHandlers['siteC'] = () async {
        await gate.future;
        return [
          VodItem(
            id: 'c1',
            name: '新关键词',
            year: '2024',
            type: '电视剧',
            sourceKey: 'siteC',
          ),
        ];
      };
      final autoStream = service.search('旧自动轮', const [_siteC]);
      final autoSub = autoStream.listen((_) {});
      final userStream = service.search('用户新轮', const [_siteC]);
      final userFuture = lastOf(userStream);
      // 旧轮次代际号为 2，新用户轮为 3；取消旧轮次不应影响新轮次。
      service.cancelActiveRound(generation: 2);
      gate.complete();
      final userResult = await userFuture.timeout(const Duration(seconds: 3));
      expect(userResult.aggregatedItems.map((e) => e.id), contains('c1'));
      expect(userResult.timedOut, isFalse);
      await autoSub.cancel();
    });
  });
}
