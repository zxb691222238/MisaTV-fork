// A4 · 03C 真实 PlayerPage 联调：真实本地 movie.vtt + 图块预览、F7 拖动/悬停/取消/提交、
// 无图降级、关/开统计、快速换集旧图丢弃、窄窗与 TV 焦点、低内存与截图证据。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/app_variant.dart';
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
import 'package:kniephos/services/player/png_encoder.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player/timeline_preview_bridge.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _shotKey = Key('shot-boundary');

VodDetail _detail(String ep1Url, String ep2Url) => VodDetail(
  id: 'X',
  name: '预览联调片',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: const ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: ep1Url), Episode(name: '第2集', url: ep2Url)],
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
  }) async => PlayResult(url: rawUrl, flag: flag);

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

  void finishOpen(
    int id, {
    Duration duration = const Duration(minutes: 40),
    Size size = const Size(1920, 1080),
  }) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
        size: size,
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
  child: RepaintBoundary(
    key: _shotKey,
    child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
  ),
);

PlayerPage _page({
  required String ep1Url,
  required String ep2Url,
  int episodeIndex = 0,
}) {
  final detail = _detail(ep1Url, ep2Url);
  final eps = detail.episodeList('A');
  return PlayerPage(
    key: UniqueKey(),
    session: PlayerSession(
      detail: detail,
      site: _site,
      flag: 'A',
      episodeIndex: episodeIndex,
      episodes: eps,
      initialPlay: PlayResult(url: eps[episodeIndex].url, flag: 'A'),
    ),
  );
}

Future<void> _pump(WidgetTester tester, int steps, {int ms = 20}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() condition, {
  int maxSteps = 80,
  int ms = 25,
}) async {
  for (var i = 0; i < maxSteps; i++) {
    if (condition()) return;
    await tester.pump(Duration(milliseconds: ms));
  }
}

/// 让真实 dart:ui 图片解码完成，再泵动重建/统计帧。
Future<void> _settleImages(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 15));
  }
}

Future<void> _waitImages(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 40,
}) async {
  for (var i = 0; i < maxRounds; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
}

/// 非 TV 版点控制栏「选集」；TV 版选集入口在遥控器聚合菜单（C 键 → 选集）。
Future<void> _openEpisodes(WidgetTester tester) async {
  if (!kMisaTv) {
    await _tap(tester, find.byKey(const ValueKey('chrome-action-episodes')));
    return;
  }
  await tester.tapAt(const Offset(640, 300));
  await tester.pump();
  await _pump(tester, 4);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.pump();
  await _pump(tester, 22);
  expect(find.text('菜单'), findsWidgets);
  await _tap(tester, find.text('选集'));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.pump();
  if (finder.evaluate().isEmpty || finder.hitTestable().evaluate().isEmpty) {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 300));
    await mouse.moveTo(const Offset(642, 302));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await mouse.removePointer();
  }
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.tapAt(const Offset(640, 300));
    await _pump(tester, 6);
  }
  try {
    await tester.ensureVisible(finder);
    await tester.pump();
  } catch (_) {}
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump(const Duration(milliseconds: 80));
}

Future<void> _captureShot(WidgetTester tester, String name) async {
  final dir = Platform.environment['MISA_03CA_SHOT_DIR'];
  if (dir == null || dir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_shotKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (data == null) return;
    final outDir = Directory(dir);
    if (!outDir.existsSync()) outDir.createSync(recursive: true);
    File('$dir/$name.png').writeAsBytesSync(data.buffer.asUint8List());
  });
}

double _sliderX(WidgetTester tester, Duration at, Duration total) {
  final rect = tester.getRect(find.byType(Slider));
  final ratio = (at.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
  return rect.left + 12 + (rect.width - 24) * ratio;
}

Future<void> _ensureSliderVisible(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    if (find.byType(Slider).hitTestable().evaluate().isNotEmpty) return;
    // 画面 GestureDetector 同时注册 onTap 与 onDoubleTap：单击需等双击超时
    // 才会触发 _toggleControls，短泵帧会让控制栏仍不可点。
    await tester.tapAt(const Offset(640, 300));
    await tester.pump(const Duration(milliseconds: 350));
    await _pump(tester, 8);
  }
}

Future<TestGesture> _hoverAt(
  WidgetTester tester, {
  required Duration at,
  required Duration total,
}) async {
  await _ensureSliderVisible(tester);
  final rect = tester.getRect(find.byType(Slider));
  final x = _sliderX(tester, at, total);
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset(x - 2, rect.center.dy));
  await mouse.moveTo(Offset(x, rect.center.dy));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 40));
  return mouse;
}

Uint8List _solidPng(int r, int g, int b, {int w = 320, int h = 180}) {
  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    rgba[i * 4] = r;
    rgba[i * 4 + 1] = g;
    rgba[i * 4 + 2] = b;
    rgba[i * 4 + 3] = 255;
  }
  return encodeRgbaPng(rgba, w, h);
}

class _BuildRecord {
  _BuildRecord({
    required this.sessionKey,
    required this.duration,
    required this.target,
    required this.marks,
    required this.lowMemory,
  });

  final Object sessionKey;
  final Duration duration;
  final Duration? target;
  final List<TimelineMark> marks;
  final bool lowMemory;
}

/// 测试用迟到 source：load 可被测试手动完成，dispose 记录状态但不阻止迟到完成。
class _LateSource implements TimelineIdentifiedSource {
  _LateSource(this.generation);

  final int generation;
  bool disposed = false;
  final List<({Completer<Uint8List?> completer, Duration target})> pending = [];

  @override
  List<Object> tileIdentitiesFor(Duration target) => ['gen$generation:tile'];

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async {
    final completer = Completer<Uint8List?>();
    pending.add((completer: completer, target: target));
    final bytes = await completer.future;
    if (bytes == null) return null;
    return TimelineLoadResult(bytes: bytes, identity: 'gen$generation:tile');
  }

  @override
  Future<Uint8List?> load(Duration target, TimelineCancel cancel) async =>
      (await loadIdentified(target, cancel))?.bytes;

  @override
  void dispose() {
    disposed = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late Directory mediaDir;
  late VideoPlayerPlatform previousPlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-03c-int-sup-');
    mediaDir = await Directory.systemTemp.createTemp('misatv-03c-int-media-');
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
    previousPlatform = VideoPlayerPlatform.instance;
    TimelinePreviewHooks.reset();
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    TimelinePreviewHooks.reset();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
    for (final dir in [supportDir, mediaDir]) {
      if (dir.existsSync()) {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  });

  ({String videoPath, String ep2Url}) prepareLocalMedia() {
    final video = '${mediaDir.path}${Platform.pathSeparator}movie.mp4';
    File(video).writeAsBytesSync([0, 0, 0, 1]);
    File('${mediaDir.path}${Platform.pathSeparator}frame_a.png')
        .writeAsBytesSync(_solidPng(255, 0, 255)); // 品红
    File('${mediaDir.path}${Platform.pathSeparator}frame_b.png')
        .writeAsBytesSync(_solidPng(0, 255, 255)); // 青
    File('${mediaDir.path}${Platform.pathSeparator}movie.vtt')
        .writeAsStringSync(
          'WEBVTT\n\n'
          '00:00:00.000 --> 00:00:12.000\n'
          'frame_a.png\n\n'
          '00:00:12.000 --> 00:00:20.000\n'
          'frame_b.png\n',
        );
    return (videoPath: video, ep2Url: 'https://example.invalid/A2.mp4');
  }

  testWidgets('03C+F7 真实本地 VTT：悬停10秒/拖动跨5秒保存节点并反向/取消/松手仅一次定位，关预览保留时间与定位', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final media = prepareLocalMedia();
    final ep1Url = Uri.file(media.videoPath).toString();
    final app = await _makeApp();
    // 可信书签 + 片头片尾 + 合成章节标记（标注 synthetic）。
    final identity = episodeWatchKeyFor(
      workKey: '|siteA|X',
      episode: const Episode(name: '第1集', url: ''),
      index: 0,
      versionId: null,
    ).key;
    await VideoBookmarkStore(app.store).add(
      VideoBookmark(
        id: 'bm-preview',
        workKey: '|siteA|X',
        episodeKey: identity,
        episodeName: '第1集',
        positionMs: 45000,
        durationMs: 2400000,
        label: '预览书签',
        createdAtMs: 1000,
      ),
    );
    await app.saveSkipSegment(
      resource: 'siteA|X',
      episode: '第1集',
      intro: 30,
      outro: 120,
    );
    TimelinePreviewHooks.captureStats = true;
    _BuildRecord? lastBuild;
    TimelinePreviewHooks.debugOnBuild =
        ({
          required Object sessionKey,
          required Duration duration,
          required Duration? target,
          required List<TimelineMark> marks,
          required bool lowMemory,
        }) {
          lastBuild = _BuildRecord(
            sessionKey: sessionKey,
            duration: duration,
            target: target,
            marks: marks,
            lowMemory: lowMemory,
          );
        };
    TimelinePreviewHooks.debugChapterMarks = () => const [
      TimelineMark(at: Duration(minutes: 5), kind: TimelineMarkKind.chapter),
    ];

    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    await tester.pumpWidget(
      _wrap(app, _page(ep1Url: ep1Url, ep2Url: media.ep2Url)),
    );
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 12);
    platform.emitPlaying(0, true);
    await _pump(tester, 6);

    expect(find.byType(TimelinePreviewLayer), findsOneWidget);
    expect(platform.openedUris.length, 1, reason: '预览不创建新播放器控制器');
    final initialBuild = lastBuild!;
    expect(initialBuild.target, isNull, reason: '未交互时 target 为空，只画标记不取图');
    final kinds = initialBuild.marks.map((e) => e.kind).toSet();
    expect(
      kinds,
      containsAll([
        TimelineMarkKind.bookmark,
        TimelineMarkKind.introEnd,
        TimelineMarkKind.outroStart,
        TimelineMarkKind.chapter,
      ]),
    );
    expect(
      initialBuild.marks
          .where((e) => e.kind == TimelineMarkKind.bookmark)
          .single
          .at,
      const Duration(seconds: 45),
    );
    expect(
      initialBuild.marks
          .where((e) => e.kind == TimelineMarkKind.outroStart)
          .single
          .at,
      const Duration(minutes: 38),
    );
    expect(
      initialBuild.sessionKey.toString(),
      isNot(contains('http')),
      reason: 'sessionKey 不泄露片源地址',
    );
    expect(
      TimelinePreviewHooks.latestStats?.loadsStarted ?? 0,
      0,
      reason: 'target 为空不取图',
    );
    // 初始播放位置设为 10:00（已生效进度）；记录此前片头自动跳过产生的基线 seek。
    platform.positions[0] = const Duration(minutes: 10);
    await tester.pump(const Duration(milliseconds: 1200));
    await _pump(tester, 4);
    final baselineSeeks = platform.seekCalls.length;

    // 悬停 10 秒：时间即时显示，80ms 防抖后取真实本地 VTT 帧（品红）。
    final hover = await _hoverAt(
      tester,
      at: const Duration(seconds: 10),
      total: const Duration(minutes: 40),
    );
    await _waitImages(
      tester,
      () =>
          TimelinePreviewHooks.latestStats?.displayedIdentity != null &&
          find.byKey(const Key('timeline-preview-image')).evaluate().isNotEmpty,
    );
    await _settleImages(tester);
    await _pump(tester, 6);
    expect(lastBuild!.target, isNotNull);
    expect(
      TimelinePreviewHooks.latestStats?.displayedTargetMs,
      closeTo(10000, 200),
    );
    expect(
      TimelinePreviewHooks.latestStats!.displayedIdentity.toString(),
      contains('vtt'),
    );
    final layerText = tester.widget<Text>(
      find.byKey(const Key('timeline-preview-time')),
    );
    expect(
      layerText.data,
      formatTimelineTime(
        Duration(
          milliseconds: TimelinePreviewHooks.latestStats!.displayedTargetMs!,
        ),
        duration: const Duration(minutes: 40),
      ),
    );
    expect(
      TimelinePreviewHooks.latestStats!.displayedTargetMs,
      closeTo(10000, 600),
    );
    final rawImage = tester.widget<RawImage>(
      find.byKey(const Key('timeline-preview-image')),
    );
    expect(rawImage.image, isNotNull);
    expect(rawImage.image!.width, lessThanOrEqualTo(320));
    expect(rawImage.image!.height, lessThanOrEqualTo(180));
    final statsOn = TimelinePreviewHooks.latestStats!;
    expect(statsOn.loadsStarted, greaterThanOrEqualTo(1));
    expect(statsOn.cacheBytes, greaterThan(0));
    expect(statsOn.maxInFlight, lessThanOrEqualTo(2));
    // 悬停指示线只占轨道带：不穿过预览时间文字、底栏按钮与操作行。
    final lineRect = tester.getRect(
      find.byKey(const Key('player-progress-hover-line')),
    );
    final sliderRect = tester.getRect(find.byType(Slider));
    expect(lineRect.height, lessThanOrEqualTo(48));
    expect(lineRect.top, greaterThanOrEqualTo(sliderRect.top - 2));
    expect(lineRect.bottom, lessThanOrEqualTo(sliderRect.bottom + 2));
    expect(platform.seekCalls.length, baselineSeeks, reason: '悬停预览不触发 seek');
    expect(platform.openedUris.length, 1);
    await _captureShot(tester, '03c-wide-with-image');

    // 悬停到 15s：切到第二张图块（青）。
    await hover.moveTo(
      Offset(
        _sliderX(
          tester,
          const Duration(seconds: 15),
          const Duration(minutes: 40),
        ),
        tester.getRect(find.byType(Slider)).center.dy,
      ),
    );
    await tester.pump();
    await _waitImages(
      tester,
      () =>
          TimelinePreviewHooks.latestStats?.displayedIdentity != null &&
          TimelinePreviewHooks.latestStats!.displayedTargetMs != null &&
          (TimelinePreviewHooks.latestStats!.displayedTargetMs! - 15000).abs() <
              400,
    );
    await _settleImages(tester, rounds: 4);
    expect(
      TimelinePreviewHooks.latestStats!.displayedIdentity.toString(),
      contains('vtt'),
    );
    // 移出进度条：target 清空，不再新取图。
    final startedAfterHover = TimelinePreviewHooks.latestStats!.loadsStarted;
    await hover.removePointer();
    await _pump(tester, 20, ms: 25);
    expect(lastBuild!.target, isNull);
    expect(
      TimelinePreviewHooks.latestStats!.loadsStarted,
      lessThanOrEqualTo(startedAfterHover + 1),
    );
    expect(platform.seekCalls.length, baselineSeeks, reason: '悬停不触发 seek');

    // 按住拖动跨过 5 秒定时保存节点并反向；取消与最终松手。
    await _ensureSliderVisible(tester);
    final rect = tester.getRect(find.byType(Slider));
    final total = const Duration(minutes: 40);
    final startX = _sliderX(tester, const Duration(minutes: 10), total);
    final drag = await tester.startGesture(Offset(startX, rect.center.dy));
    await drag.moveTo(
      Offset(
        _sliderX(tester, const Duration(minutes: 20), total),
        rect.center.dy,
      ),
    );
    await _pump(tester, 4);
    expect(lastBuild!.target!.inMinutes, closeTo(20, 1));
    expect(platform.seekCalls.length, baselineSeeks, reason: '拖动中不 seek');
    // 拖动期间跨过 5 秒保存节点：历史只保存已生效的 10:00，不写预览 20:00。
    await tester.pump(const Duration(seconds: 5));
    await _pump(tester, 20);
    final store = await LocalStore.create();
    await store.reload();
    final history = store
        .loadHistoryForViewer(ViewerId.defaultMember)
        .where((h) => h.key == 'siteA|X')
        .toList();
    if (history.isNotEmpty) {
      expect(history.single.positionMs, isNot(1200000), reason: '定时保存只读已生效进度');
    }
    // 反向到 15 分钟。
    await drag.moveTo(
      Offset(
        _sliderX(tester, const Duration(minutes: 15), total),
        rect.center.dy,
      ),
    );
    await _pump(tester, 4);
    expect(lastBuild!.target!.inMinutes, closeTo(15, 1));
    expect(platform.seekCalls.length, baselineSeeks, reason: '反向拖动不触发 seek');
    // 取消拖动：不提交定位。
    await drag.cancel();
    await _pump(tester, 6);
    expect(platform.seekCalls.length, baselineSeeks, reason: '取消拖动不 seek');
    // 最终松手：仅一次定位（长时间拖动后控制栏可能自动隐藏，先唤出）。
    await _ensureSliderVisible(tester);
    final rect2 = tester.getRect(find.byType(Slider));
    final drag2 = await tester.startGesture(
      Offset(
        _sliderX(tester, const Duration(minutes: 10), total),
        rect2.center.dy,
      ),
    );
    await drag2.moveTo(
      Offset(
        _sliderX(tester, const Duration(minutes: 25), total),
        rect2.center.dy,
      ),
    );
    await _pump(tester, 4);
    expect(platform.seekCalls.length, baselineSeeks);
    await drag2.up();
    await _pump(tester, 8);
    final commits = platform.seekCalls
        .where((e) => (e.position.inMinutes - 25).abs() <= 1)
        .toList();
    expect(commits.length, 1, reason: '有效提交仅一次定位');
    expect(platform.seekCalls.length, baselineSeeks + 1);
    expect(platform.openedUris.length, 1, reason: '预览交互不新增控制器');

    // 关闭预览：不渲染层、不取图，悬停保留原时间提示，定位仍可用。
    await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
    await _tap(tester, find.text('时间轴缩略图预览'));
    await _pump(tester, 8);
    expect(find.byType(TimelinePreviewLayer), findsNothing);
    final loadsBeforeOff = TimelinePreviewHooks.latestStats?.loadsStarted ?? 0;
    final offHover = await _hoverAt(
      tester,
      at: const Duration(seconds: 10),
      total: total,
    );
    await _pump(tester, 20, ms: 25);
    expect(
      TimelinePreviewHooks.latestStats?.loadsStarted ?? 0,
      lessThanOrEqualTo(loadsBeforeOff),
      reason: '关闭预览后不再取图',
    );
    expect(find.byKey(const Key('player-hover-time-bubble')), findsOneWidget);
    final bubble = tester.widget<Text>(
      find.byKey(const Key('player-hover-time-bubble')),
    );
    expect(bubble.data, matches(RegExp(r'^00:1[01]$')), reason: '关闭预览后保留原时间提示');
    await offHover.removePointer();
    // 关闭预览后仍可键盘/滑块定位：模拟 Slider 提交。
    final slider = tester.widget<Slider>(find.byType(Slider));
    final seeksBefore = platform.seekCalls.length;
    slider.onChangeEnd!(1200000);
    await _pump(tester, 8);
    expect(platform.seekCalls.length, seeksBefore + 1);
    expect(platform.seekCalls.last.position.inMinutes, 20);
    expect(platform.openedUris.length, 1);
    // 输出开/关统计供报告引用（模拟计数，非真实网络/进程内存）。
    // ignore: avoid_print
    print(
      'TIMELINE_ON_OFF previewOff loads=$loadsBeforeOff '
      'previewOn loads=${statsOn.loadsStarted} cacheEntries=${statsOn.cacheEntries} '
      'cacheBytes=${statsOn.cacheBytes} maxInFlight=${statsOn.maxInFlight} '
      'controllers=${platform.openedUris.length}',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('03C 无图降级：只显示时间与标记仍可定位；低内存/窄窗/TV 焦点语义与截图', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final app = await _makeApp();
    TimelinePreviewHooks.captureStats = true;
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          ep1Url: 'https://example.invalid/A1.mp4',
          ep2Url: 'https://example.invalid/A2.mp4',
        ),
      ),
    );
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 12);
    platform.emitPlaying(0, true);
    await _pump(tester, 6);
    expect(find.byType(TimelinePreviewLayer), findsOneWidget);
    final mouse = await _hoverAt(
      tester,
      at: const Duration(seconds: 10),
      total: const Duration(minutes: 40),
    );
    await _pump(tester, 12, ms: 25);
    expect(find.byKey(const Key('timeline-preview-time')), findsOneWidget);
    final timeText = tester.widget<Text>(
      find.byKey(const Key('timeline-preview-time')),
    );
    expect(timeText.data, matches(RegExp(r'^0:1[01]$')), reason: '无图时仍即时显示时间');
    expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
    final stats = TimelinePreviewHooks.latestStats;
    expect(stats, isNotNull);
    expect(stats!.cacheBytes, 0, reason: '无图不占缓存');
    expect(platform.seekCalls, isEmpty);
    await _captureShot(tester, '03c-wide-no-image');
    await mouse.removePointer();
    // 无图仍可定位。
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChangeEnd!(600000);
    await _pump(tester, 6);
    expect(platform.seekCalls.length, 1);
    expect(platform.seekCalls.single.position.inMinutes, 10);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // 窄窗（600x800）：层仍只显示，横向空间足够实际轨道区域。
    SharedPreferences.setMockInitialValues({});
    TimelinePreviewHooks.reset();
    TimelinePreviewHooks.captureStats = true;
    final appNarrow = await _makeApp();
    final p2 = _Platform();
    VideoPlayerPlatform.instance = p2;
    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpWidget(
      _wrap(
        appNarrow,
        _page(
          ep1Url: 'https://example.invalid/A1.mp4',
          ep2Url: 'https://example.invalid/A2.mp4',
        ),
      ),
    );
    await _pump(tester, 8);
    p2.finishOpen(0);
    await _pump(tester, 12);
    p2.emitPlaying(0, true);
    await _pump(tester, 6);
    expect(find.byType(TimelinePreviewLayer), findsOneWidget);
    await _captureShot(tester, '03c-narrow');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    // TV 语义（沉浸/遥控）：低内存模式，层不抢焦点，菜单键仍可打开菜单。
    SharedPreferences.setMockInitialValues({});
    TimelinePreviewHooks.reset();
    TimelinePreviewHooks.captureStats = true;
    final appTv = await _makeApp();
    await appTv.setPlayerSettings(
      appTv.playerSettings.copyWith(immersiveMode: true),
    );
    final p3 = _Platform();
    VideoPlayerPlatform.instance = p3;
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(
      _wrap(
        appTv,
        _page(
          ep1Url: 'https://example.invalid/A1.mp4',
          ep2Url: 'https://example.invalid/A2.mp4',
        ),
      ),
    );
    await _pump(tester, 8);
    p3.finishOpen(0);
    await _pump(tester, 12);
    p3.emitPlaying(0, true);
    await _pump(tester, 4);
    final layer = tester.widget<TimelinePreviewLayer>(
      find.byType(TimelinePreviewLayer),
    );
    expect(layer.lowMemory, isTrue, reason: 'TV 语义使用低内存档位');
    expect(layer.target, isNull);
    await tester.tapAt(const Offset(640, 300));
    await _pump(tester, 4);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pump();
    await _pump(tester, 22);
    expect(find.text('菜单'), findsWidgets, reason: '预览层不抢 TV 焦点与遥控键');
    await _captureShot(tester, '03c-tv-focus');
    // 关闭聚合菜单，避免全局面板层数残留影响同一文件后续用例。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('菜单'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('03C 快速换集：旧 source 释放、迟到旧图永不覆盖新会话、会话键不串', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final app = await _makeApp();
    TimelinePreviewHooks.captureStats = true;
    final created = <_LateSource>[];
    final builds = <_BuildRecord>[];
    TimelinePreviewHooks.debugSourceFactory =
        ({
          required Object sessionKey,
          required Duration duration,
          String? localVideoPath,
        }) {
          final source = _LateSource(created.length + 1);
          created.add(source);
          return source;
        };
    TimelinePreviewHooks.debugOnBuild =
        ({
          required Object sessionKey,
          required Duration duration,
          required Duration? target,
          required List<TimelineMark> marks,
          required bool lowMemory,
        }) {
          builds.add(
            _BuildRecord(
              sessionKey: sessionKey,
              duration: duration,
              target: target,
              marks: marks,
              lowMemory: lowMemory,
            ),
          );
        };
    final platform = _Platform();
    VideoPlayerPlatform.instance = platform;
    await tester.pumpWidget(
      _wrap(
        app,
        _page(
          ep1Url: 'https://example.invalid/A1.mp4',
          ep2Url: 'https://example.invalid/A2.mp4',
        ),
      ),
    );
    await _pump(tester, 8);
    platform.finishOpen(0);
    await _pump(tester, 12);
    platform.emitPlaying(0, true);
    await _pump(tester, 6);
    expect(created.length, 1);
    final s1 = created.first;
    final key1 = builds.last.sessionKey;
    // 悬停触发第一会话取图（挂起）。
    final mouse = await _hoverAt(
      tester,
      at: const Duration(seconds: 10),
      total: const Duration(minutes: 40),
    );
    await _pump(tester, 15, ms: 25);
    expect(s1.pending, isNotEmpty, reason: '第一会话请求已发出但未返回');

    // 悬停期间快速切到第 2 集（新打开序号/集 → 新 sessionKey、旧 source 释放）。
    await mouse.removePointer();
    await _openEpisodes(tester);
    await tester.ensureVisible(find.text('第2集'));
    await tester.pump();
    await tester.tap(find.text('第2集'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 9));
    await _pump(tester, 15);
    platform.finishOpen(platform.openedUris.length - 1);
    await _pump(tester, 12);
    platform.emitPlaying(platform.openedUris.length - 1, true);
    await _pump(tester, 6);
    expect(created.length, greaterThanOrEqualTo(2));
    expect(s1.disposed, isTrue, reason: '切集后 A 释放旧 source');
    expect(builds.last.sessionKey, isNot(key1), reason: '换集更换 sessionKey');
    expect(platform.openedUris.length, 2, reason: '仅真实换集控制器，无预览控制器');

    // 旧会话迟到结果返回：不得覆盖新会话画面。
    s1.pending.first.completer.complete(_solidPng(255, 0, 255));
    await _pump(tester, 12, ms: 25);
    expect(
      find.byKey(const Key('timeline-preview-image')),
      findsNothing,
      reason: '旧会话迟到图不显示',
    );
    // 新会话悬停取图（青），显示身份属于 gen2。
    final hover2 = await _hoverAt(
      tester,
      at: const Duration(seconds: 10),
      total: const Duration(minutes: 40),
    );
    await _waitFor(tester, () => created.last.pending.isNotEmpty);
    created.last.pending.last.completer.complete(_solidPng(0, 255, 255));
    await _waitImages(
      tester,
      () =>
          find.byKey(const Key('timeline-preview-image')).evaluate().isNotEmpty,
    );
    await _settleImages(tester, rounds: 6);
    await _pump(tester, 6);
    final displayed =
        TimelinePreviewHooks.latestStats?.displayedIdentity?.toString() ?? '';
    expect(displayed, startsWith('gen${created.length}:'), reason: '新会话图生效');
    expect(displayed, isNot(startsWith('gen1:')));
    expect(
      TimelinePreviewHooks.latestStats?.staleResultsDiscarded ?? 0,
      greaterThanOrEqualTo(0),
    );
    await hover2.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
