// R5 补测：搜索页真实点击清晰度筛选（未知/全部）与切成员隔离。
// U7 补测：暂停简介在小窗、独立窗口替代环境与无资料时的行为。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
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
import 'package:kniephos/ui/pages/search_page.dart';
import 'package:kniephos/ui/widgets/poster_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '乙源', type: 1, api: '');

VodItem _item(String site, String id, String name, String tag) => VodItem(
  id: id,
  name: name,
  year: '2024',
  type: '电视剧',
  sourceKey: site,
  tag: tag,
);

class _SearchSource extends SourceService {
  _SearchSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final Map<String, List<VodItem>> results = {};

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) async =>
      results[site.key] ?? const [];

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
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async => null;
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  int playCalls = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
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
  Future<void> play(int playerId) async {
    playCalls++;
    emitPlaying(playerId, true);
  }

  @override
  Future<void> pause(int playerId) async {
    emitPlaying(playerId, false);
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _makeApp(_SearchSource source, AppHttp http) async {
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

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  if (finder.evaluate().isEmpty || finder.hitTestable().evaluate().isEmpty) {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 300));
    await mouse.moveTo(const Offset(642, 302));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await mouse.removePointer();
  }
  try {
    await tester.ensureVisible(finder);
    await tester.pump();
  } catch (_) {}
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.tapAt(const Offset(640, 300));
    await tester.pump();
    await _pump(tester, 6);
  }
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump(const Duration(milliseconds: 80));
}

VodDetail _detail({bool withMeta = true}) => VodDetail(
  id: 'X',
  name: '简介测试片',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: const ['A'],
  des: withMeta ? '这是一段已有简介，不额外请求网络。' : '',
  actor: withMeta ? '演员甲' : '',
  director: withMeta ? '导演乙' : '',
  episodes: const {
    'A': [Episode(name: '第1集', url: 'A1')],
  },
);

PlayerPage _playerPage({
  bool withMeta = true,
  Future<void> Function()? onExit,
  Future<void> Function(String)? onSwitchSource,
  Future<void> Function(double, double)? onVideoAspect,
}) => PlayerPage(
  key: UniqueKey(),
  session: PlayerSession(
    detail: _detail(withMeta: withMeta),
    site: _siteA,
    flag: 'A',
    episodeIndex: 0,
    episodes: _detail(withMeta: withMeta).episodeList('A'),
    initialPlay: const PlayResult(
      url: 'https://example.invalid/A1.mp4',
      flag: 'A',
    ),
  ),
  onExit: onExit,
  onSwitchSource: onSwitchSource,
  onVideoAspect: onVideoAspect,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-03c-r5u7-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          switch (call.method) {
            case 'isMaximized':
            case 'isFullScreen':
            case 'isMinimized':
            case 'isPreventClose':
            case 'isSkipTaskbar':
              return false;
            case 'getBounds':
              return <String, dynamic>{
                'x': 0.0,
                'y': 0.0,
                'width': 1280.0,
                'height': 800.0,
              };
            default:
              return null;
          }
        });
    const screenChannel = MethodChannel(
      'dev.leanflutter.plugins/screen_retriever',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(screenChannel, (call) async {
          if (call.method == 'getPrimaryDisplay') {
            return <String, dynamic>{
              'id': 'test-display',
              'name': 'test',
              'size': {'width': 1920.0, 'height': 1080.0},
              'visiblePosition': {'dx': 0.0, 'dy': 0.0},
              'visibleSize': {'width': 1920.0, 'height': 1080.0},
              'scaleFactor': 1.0,
            };
          }
          return null;
        });
    previousPlatform = VideoPlayerPlatform.instance;
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
    const screenChannel = MethodChannel(
      'dev.leanflutter.plugins/screen_retriever',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(screenChannel, null);
    if (await supportDir.exists()) {
      try {
        await supportDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets('R5 搜索页真实点击未知/全部清晰度筛选、结果与排序一致、切成员无残留', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 1000);
    addTearDown(tester.view.reset);
    final http = AppHttp();
    final source = _SearchSource(http);
    source.results['siteA'] = [
      _item('siteA', 'a1', '测试四K', '4K'),
      _item('siteA', 'a2', '测试未知', ''),
    ];
    source.results['siteB'] = [
      _item('siteB', 'b1', '测试高清', '1080P'),
      _item('siteB', 'b2', '测试流畅', '流畅'),
    ];
    final app = await _makeApp(source, http);
    expect(
      await app.createViewerMember(id: 'viewer-b', displayName: '成员乙'),
      isNotNull,
    );
    await tester.pumpWidget(_wrap(app, const Scaffold(body: SearchPage())));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '测试');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(PosterCard).evaluate().length >= 4) break;
    }
    await _pump(tester, 10);
    List<String> names() => [
      for (final e in tester.widgetList<PosterCard>(find.byType(PosterCard)))
        e.item.name,
    ];
    expect(find.byType(PosterCard), findsNWidgets(4));
    final initialOrder = names();
    expect(initialOrder.toSet(), {'测试四K', '测试未知', '测试高清', '测试流畅'});
    // 计数：全部 4 / 4K 1 / 1080P 1 / 720P 0 / 流畅 1 / 未知 1。
    Finder chipText(String name, String label) => find.descendant(
      of: find.byKey(ValueKey('clarity-filter-$name')),
      matching: find.text(label),
    );
    expect(chipText('all', '全部 4'), findsOneWidget);
    expect(chipText('uhd4k', '4K 1'), findsOneWidget);
    expect(chipText('fhd1080', '1080P 1'), findsOneWidget);
    expect(chipText('hd720', '720P 0'), findsOneWidget);
    expect(chipText('smooth', '流畅 1'), findsOneWidget);
    expect(chipText('unknown', '未知 1'), findsOneWidget);

    // 真实点击“未知”筛选：只剩未知条目。
    await _tap(tester, find.byKey(const ValueKey('clarity-filter-unknown')));
    await _pump(tester, 4);
    expect(find.byType(PosterCard), findsOneWidget);
    expect(names(), ['测试未知']);

    // 再点击“全部”：恢复 4 条并保持原排序。
    await _tap(tester, find.byKey(const ValueKey('clarity-filter-all')));
    await _pump(tester, 4);
    expect(find.byType(PosterCard), findsNWidgets(4));
    expect(names(), initialOrder, reason: '切回全部后数量、结果与排序一致');

    // 切换成员：页面结果/计数/排序保持；成员私有搜索历史不串到乙。
    expect(app.searchHistory, contains('测试'));
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    await _pump(tester, 4);
    expect(app.searchHistory, isEmpty, reason: '乙不继承甲的搜索历史');
    expect(find.byType(PosterCard), findsNWidgets(4));
    expect(names(), initialOrder, reason: '切成员后当前结果排序无残留污染');
    expect(chipText('all', '全部 4'), findsOneWidget);
    expect(chipText('unknown', '未知 1'), findsOneWidget);
    // 乙发起新搜索只写入乙作用域，甲历史不受影响。
    await tester.enterText(find.byType(TextField), '乙的搜索');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _pump(tester, 30);
    final store = await LocalStore.create();
    final rawA = store.readScopedStringForViewer(
      LocalStore.kSearchHistory,
      ViewerId.defaultMember,
    );
    final rawB = store.readScopedStringForViewer(
      LocalStore.kSearchHistory,
      const ViewerId('viewer-b'),
    );
    expect(rawA, contains('测试'));
    expect(rawA, isNot(contains('乙的搜索')));
    expect(rawB, contains('乙的搜索'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('U7 暂停简介：普通/独立窗口替代环境显示并可关闭，小窗与无资料不显示', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final http = AppHttp();
    final source = _SearchSource(http);
    final app = await _makeApp(source, http);
    await PlaybackAssistantPrefs(pauseIntro: true).save(app.store);
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    await tester.pumpWidget(_wrap(app, _playerPage()));
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 10);
    platform.emitPlaying(0, true);
    await _pump(tester, 4);
    expect(find.byKey(const Key('pause-intro-panel')), findsNothing);
    // 暂停：显示简介面板。
    platform.emitPlaying(0, false);
    await _pump(tester, 6);
    expect(find.byKey(const Key('pause-intro-panel')), findsOneWidget);
    expect(find.textContaining('这是一段已有简介'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('pause-intro-continue')));
    await _pump(tester, 6);
    expect(find.byKey(const Key('pause-intro-panel')), findsNothing);
    expect(platform.playCalls, greaterThan(0));
    // 再次暂停后进入小窗：面板隐藏（小窗不覆盖播放画面）。
    platform.emitPlaying(0, false);
    await _pump(tester, 6);
    expect(find.byKey(const Key('pause-intro-panel')), findsOneWidget);
    await _tap(
      tester,
      find.widgetWithIcon(IconButton, Icons.picture_in_picture_alt_outlined),
    );
    expect(find.byIcon(Icons.open_in_full_rounded), findsOneWidget);
    await _pump(tester, 6);
    expect(
      find.byKey(const Key('pause-intro-panel')),
      findsNothing,
      reason: '小窗模式不显示暂停简介',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 独立窗口替代环境（传入独立窗口回调，桌面尺寸）：暂停简介正常显示。
    final p2 = _Platform();
    VideoPlayerPlatform.instance = p2;
    await tester.pumpWidget(
      _wrap(
        app,
        _playerPage(
          onExit: () async {},
          onSwitchSource: (_) async {},
          onVideoAspect: (_, _) async {},
        ),
      ),
    );
    await _pump(tester, 8);
    p2.finishOpen(0);
    await _pump(tester, 10);
    p2.emitPlaying(0, true);
    await _pump(tester, 4);
    p2.emitPlaying(0, false);
    await _pump(tester, 6);
    expect(
      find.byKey(const Key('pause-intro-panel')),
      findsOneWidget,
      reason: '独立窗口替代环境可显示暂停简介',
    );
    await _tap(tester, find.byKey(const Key('pause-intro-close')));
    await _pump(tester, 4);
    expect(find.byKey(const Key('pause-intro-panel')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 无资料（简介/演员/导演都为空）：不显示空白面板。
    final p3 = _Platform();
    VideoPlayerPlatform.instance = p3;
    await tester.pumpWidget(_wrap(app, _playerPage(withMeta: false)));
    await _pump(tester, 8);
    p3.finishOpen(0);
    await _pump(tester, 10);
    p3.emitPlaying(0, true);
    await _pump(tester, 4);
    p3.emitPlaying(0, false);
    await _pump(tester, 6);
    expect(
      find.byKey(const Key('pause-intro-panel')),
      findsNothing,
      reason: '无简介/演员/导演时不显示空白面板',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
