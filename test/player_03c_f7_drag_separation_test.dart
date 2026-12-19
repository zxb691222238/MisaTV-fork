// F7 基础：进度条预览目标与已生效位置分离，拖动/反转/取消不 seek、不写进度；
// 控制器推送真实位置不把滑块拉回；仅松手提交一次定位。
import 'dart:async';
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
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _detail = VodDetail(
  id: 'X',
  name: '进度测试片',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1')],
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

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async =>
      PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: flag);

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) async =>
      const [];

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async => null;
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<({int id, Duration position})> seekCalls = [];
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

  void finishOpen(int id, {Duration duration = const Duration(minutes: 45)}) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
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

Future<AppState> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _ResolveSource(http);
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
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      autoPlayNext: false,
      autoSwitchLine: false,
      useFfmpeg: false,
      rememberProgress: true,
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

String _positionLabel(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('player-position-label')))
    .data!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-03c-f7-');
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
    if (await supportDir.exists()) {
      try {
        await supportDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets('F7 拖动预览与真实进度分离：跨 5 秒保存不写预览值，反转/取消不 seek，松手仅一次定位', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final app = await _makeApp();
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    await tester.pumpWidget(
      _wrap(
        app,
        PlayerPage(
          key: UniqueKey(),
          session: const PlayerSession(
            detail: _detail,
            site: _site,
            flag: 'A',
            episodeIndex: 0,
            episodes: [Episode(name: '第1集', url: 'A1')],
            initialPlay: PlayResult(
              url: 'https://example.invalid/A1.mp4',
              flag: 'A',
            ),
          ),
        ),
      ),
    );
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 10);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);
    expect(_positionLabel(tester), '10:00');
    expect(platform.seekCalls, isEmpty);

    Slider slider() => tester.widget<Slider>(find.byType(Slider));
    // 按住拖动到 20:00（跨过 5 秒定时保存节点）。
    slider().onChangeStart!(600000);
    slider().onChanged!(1200000);
    await _pump(tester, 4);
    expect(_positionLabel(tester), '20:00');
    expect(platform.seekCalls, isEmpty, reason: '拖动过程不向内核 seek');

    // 控制器推送真实位置 11:00：滑块预览不得被拉回。
    platform.positions[0] = const Duration(minutes: 11);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);
    expect(_positionLabel(tester), '20:00', reason: '控制器位置更新不抢回拖动预览');

    // 持续拖动期间到达 5 秒定时保存：只保存已生效进度 10:00/11:00，不保存预览 20:00。
    await tester.pump(const Duration(seconds: 5));
    await _pump(tester, 20);
    final store = await LocalStore.create();
    await store.reload();
    final history = store
        .loadHistoryForViewer(ViewerId.defaultMember)
        .where((h) => h.key == 'siteA|X')
        .toList();
    if (history.isNotEmpty) {
      expect(
        history.single.positionMs,
        isNot(1200000),
        reason: '定时保存不得写入尚未提交的拖动预览位置',
      );
    }
    final watchKey = episodeStateKeyFor(
      workKey: '|siteA|X',
      episodeName: '第1集',
      episodeIndex: 0,
      versionId: 'unknown',
    );
    final watch = EpisodeWatchStateStore(store).load()[watchKey];
    if (watch != null) {
      expect(watch.positionMs, isNot(1200000));
    }
    expect(platform.seekCalls, isEmpty, reason: '预览期间仍无 seek');

    // 反向拖动到 15:00，然后取消（指针取消）。
    slider().onChanged!(900000);
    await _pump(tester, 4);
    expect(_positionLabel(tester), '15:00');
    final cancelListener = tester.widget<Listener>(
      find
          .ancestor(of: find.byType(Slider), matching: find.byType(Listener))
          .first,
    );
    cancelListener.onPointerCancel?.call(const PointerCancelEvent());
    await _pump(tester, 4);
    expect(_positionLabel(tester), isNot('15:00'), reason: '取消后回到已生效位置');
    expect(platform.seekCalls, isEmpty, reason: '取消不提交 seek');

    // 再次拖动并松手：仅一次有效提交 seek 到 25:00。
    slider().onChangeStart!(660000);
    slider().onChanged!(1500000);
    await _pump(tester, 4);
    expect(platform.seekCalls, isEmpty);
    slider().onChangeEnd!(1500000);
    await _pump(tester, 6);
    expect(
      platform.seekCalls
          .where((e) => e.position.inMilliseconds == 1500000)
          .length,
      1,
      reason: '松手只提交一次定位',
    );
    expect(platform.seekCalls.length, 1);

    // 松手帧末提交前开始了新的拖动：旧定位必须作废。
    slider().onChangeStart!(600000);
    slider().onChanged!(1200000);
    slider().onChangeEnd!(1200000);
    slider().onChangeStart!(660000);
    await _pump(tester, 6);
    expect(
      platform.seekCalls.where((e) => e.position.inMilliseconds == 1200000),
      isEmpty,
      reason: '新拖动开始后，上一次松手的帧末提交不得落到当前媒体',
    );
    expect(platform.seekCalls.length, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
