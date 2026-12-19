import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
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
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'source', name: '测试源', type: 1, api: '');

const _detail = VodDetail(
  id: 'show',
  name: '测试剧',
  sourceKey: 'source',
  flags: ['A', 'B'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1'), Episode(name: '第2集', url: 'A2')],
    'B': [Episode(name: '第1集', url: 'B1'), Episode(name: '第2集', url: 'B2')],
  },
);

class _LifecycleSource extends SourceService {
  _LifecycleSource(AppHttp http, this.onResolve)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final Future<PlayResult> Function(String rawUrl) onResolve;
  final List<String> resolveRequests = [];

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
}

class _LifecycleVideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<String> callLog = [];

  /// 平台层收到事件订阅取消（video_player 的 dispose 会取消订阅）。
  final List<int> subscriptionCancels = [];

  /// 平台层收到 dispose 调用的记录，用以下断言「旧内核只释放一次」。
  final List<int> disposeCalls = [];
  final Map<int, Completer<void>> disposeGates = {};

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    // onCancel 必须立即完成：FakeAsync 下返回未完成 Future 会让 dispose 挂住。
    _events.add(
      StreamController<VideoEvent>(
        onCancel: () async {
          subscriptionCancels.add(id);
        },
      ),
    );
    openedUris.add(options.dataSource.uri);
    callLog.add('create:$id');
    return id;
  }

  bool hasListener(int id) => _events[id].hasListener;

  void finishOpen(int id) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 12),
        size: const Size(640, 360),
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
  Future<void> dispose(int playerId) async {
    callLog.add('dispose:$playerId');
    disposeCalls.add(playerId);
    final gate = disposeGates[playerId];
    if (gate != null) await gate.future;
    if (!_events[playerId].isClosed) unawaited(_events[playerId].close());
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {
    callLog.add('looping:$playerId');
  }

  @override
  Future<void> setVolume(int playerId, double volume) async {
    callLog.add('volume:$playerId');
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    callLog.add('speed:$playerId');
  }

  @override
  Future<void> play(int playerId) async {
    callLog.add('play:$playerId');
  }

  @override
  Future<void> pause(int playerId) async {
    callLog.add('pause:$playerId');
  }

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _app(_LifecycleSource source, AppHttp http) async => AppState(
  store: await LocalStore.create(),
  http: http,
  sourceService: source,
  searchService: SearchService(source),
  liveService: LiveService(http, source),
  driveTokens: <String, String>{},
);

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

PlayerPage _page({PlayResult? initialPlay, bool ephemeral = false}) =>
    PlayerPage(
      session: PlayerSession(
        detail: _detail,
        site: _site,
        flag: 'A',
        episodeIndex: 0,
        episodes: _detail.episodeList('A'),
        initialPlay: initialPlay,
        ephemeral: ephemeral,
      ),
    );

Future<void> _pump(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void _tapNext(WidgetTester tester) {
  final buttons = tester
      .widgetList<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == '下一集',
        ),
      )
      .toList();
  expect(buttons, isNotEmpty);
  final enabled = buttons.firstWhere((button) => button.onPressed != null);
  enabled.onPressed!();
}

void _expectNoPageException(WidgetTester tester) {
  expect(tester.takeException(), isNull);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('切集先释放旧控制器再创建新控制器', (tester) async {
    final http = AppHttp();
    final source = _LifecycleSource(
      http,
      (raw) async =>
          PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
    );
    final app = await _app(source, http);
    final platform = _LifecycleVideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final disposeGate = platform.disposeGates[0] = Completer<void>();
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          initialPlay: const PlayResult(
            url: 'https://example.invalid/A1.mp4',
            flag: 'A',
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(platform.openedUris, hasLength(1));
    platform.finishOpen(0);
    await _pump(tester);
    expect(source.resolveRequests, isEmpty);

    _tapNext(tester);
    await _pump(tester);
    // 旧 controller 还没释放完，新 controller 不能创建。
    expect(platform.openedUris, hasLength(1));
    expect(source.resolveRequests, ['A2']);
    expect(platform.callLog, contains('dispose:0'));

    disposeGate.complete();
    await _pump(tester);
    expect(platform.openedUris, hasLength(2));
    expect(
      platform.callLog.indexOf('dispose:0'),
      lessThan(platform.callLog.indexOf('create:1')),
    );

    platform.finishOpen(1);
    await _pump(tester);
    _expectNoPageException(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('手动切集抢占等待释放的同站自动换线，旧流程不继续换线', (tester) async {
    final http = AppHttp();
    final source = _LifecycleSource(
      http,
      (raw) async =>
          PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
    );
    final app = await _app(source, http);
    await app.setPlayerSettings(
      app.playerSettings.copyWith(autoSwitchLine: true),
    );
    final platform = _LifecycleVideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final disposeGate = platform.disposeGates[0] = Completer<void>();
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          initialPlay: const PlayResult(
            url: 'https://example.invalid/A1.mp4',
            flag: 'A',
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(platform.openedUris, hasLength(1));
    platform.finishOpen(0);
    await _pump(tester);
    expect(source.resolveRequests, isEmpty);

    // 内核错误触发同站自动换线（A → B 线路，仍属同一站点）；
    // 此时旧控制器的释放被挂起，旧自动流程正在等它。
    platform.emitError(0);
    await _pump(tester);
    expect(platform.callLog, contains('dispose:0'));
    expect(source.resolveRequests, isEmpty);

    // 用户此时手动切到第 2 集：应抢占旧自动流程，且不能选到 B 线路。
    // 跨站换源（其他源候选迟到）不在本用例覆盖范围，列入 02C。
    _tapNext(tester);
    await _pump(tester);
    expect(source.resolveRequests, ['A2']);
    expect(platform.openedUris, hasLength(1));

    disposeGate.complete();
    await _pump(tester);
    expect(platform.openedUris, hasLength(2));
    expect(source.resolveRequests, ['A2'], reason: '旧自动流程不得继续解析 B 线路');
    platform.finishOpen(1);
    await _pump(tester);
    expect(source.resolveRequests, ['A2']);
    _expectNoPageException(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('退出页面后迟到的取链回调不创建控制器也不抛错', (tester) async {
    final http = AppHttp();
    final pending = Completer<PlayResult>();
    final source = _LifecycleSource(http, (_) => pending.future);
    final app = await _app(source, http);
    final platform = _LifecycleVideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap(app, _page()));
    await _pump(tester);
    expect(source.resolveRequests, ['A1']);
    expect(platform.openedUris, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester);
    pending.complete(
      const PlayResult(url: 'https://example.invalid/late.mp4', flag: 'A'),
    );
    await _pump(tester);
    expect(platform.openedUris, isEmpty);
    _expectNoPageException(tester);
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('同站自动换线的旧请求在退出后晚到时不创建控制器', (tester) async {
    final http = AppHttp();
    final autoResolve = Completer<PlayResult>();
    final source = _LifecycleSource(
      http,
      (raw) => raw == 'B1'
          ? autoResolve.future
          : Future.value(
              PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
            ),
    );
    final app = await _app(source, http);
    await app.setPlayerSettings(
      app.playerSettings.copyWith(autoSwitchLine: true),
    );
    final platform = _LifecycleVideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          initialPlay: const PlayResult(
            url: 'https://example.invalid/A1.mp4',
            flag: 'A',
          ),
        ),
      ),
    );
    await _pump(tester);
    platform.finishOpen(0);
    await _pump(tester);

    platform.emitError(0);
    await _pump(tester);
    expect(source.resolveRequests, ['B1']);
    expect(platform.openedUris, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester);
    autoResolve.complete(
      const PlayResult(url: 'https://example.invalid/B1.mp4', flag: 'B'),
    );
    await _pump(tester);
    expect(platform.openedUris, hasLength(1));
    _expectNoPageException(tester);
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('仍在初始化且未退出时，25 秒超时真正触发并显示加载超时提示', (tester) async {
    final http = AppHttp();
    final source = _LifecycleSource(
      http,
      (raw) async =>
          PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
    );
    final app = await _app(source, http);
    final platform = _LifecycleVideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          initialPlay: const PlayResult(
            url: 'https://example.invalid/A1.mp4',
            flag: 'A',
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(platform.openedUris, hasLength(1));
    expect(platform.hasListener(0), isTrue);

    // 24 秒时还没到 25 秒超时：仍在等待初始化，不显示超时提示。
    await tester.pump(const Duration(seconds: 24));
    expect(find.textContaining('播放器加载超时'), findsNothing);
    expect(platform.subscriptionCancels, isEmpty);

    // 继续推进越过 25 秒：Future.timeout 真正触发，旧控制器被释放并给出提示。
    await tester.pump(const Duration(seconds: 2));
    await _pump(tester);
    expect(find.textContaining('播放器加载超时'), findsOneWidget);
    expect(platform.openedUris, hasLength(1), reason: '不应自动创建第二个控制器');
    expect(platform.subscriptionCancels, [0], reason: '超时后应释放旧控制器订阅');
    expect(platform.disposeCalls, [0]);
    _expectNoPageException(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('初始化中退出会取消事件订阅，25 秒超时落空且不产生未处理异常', (tester) async {
    final http = AppHttp();
    final source = _LifecycleSource(
      http,
      (raw) async =>
          PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
    );
    final app = await _app(source, http);
    final platform = _LifecycleVideoPlatform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          initialPlay: const PlayResult(
            url: 'https://example.invalid/A1.mp4',
            flag: 'A',
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(platform.openedUris, hasLength(1));
    expect(platform.hasListener(0), isTrue);
    expect(platform.subscriptionCancels, isEmpty);

    // 页面退出：video_player 的 dispose 取消事件订阅并释放平台实例，
    // 因此初始化完成回调已不可能再送达；未完成的 initialize() 只能由超时收尾。
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester);
    expect(platform.callLog, contains('dispose:0'));
    expect(platform.hasListener(0), isFalse, reason: '退出后事件订阅应已取消');
    expect(platform.subscriptionCancels, [0]);
    expect(platform.disposeCalls, [0]);

    // 越过 25 秒：超时异常在 _openEpisode 内被捕获并按 !mounted 静默返回，
    // 不再 setState、不再创建控制器，也不会留下未处理异常。
    await tester.pump(const Duration(seconds: 30));
    await _pump(tester);
    expect(platform.openedUris, hasLength(1));
    expect(platform.disposeCalls, [0], reason: '旧控制器只释放一次');
    expect(platform.subscriptionCancels, [0]);
    _expectNoPageException(tester);
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
