// MISA-06-01 V1/V2/V3 截图证据（测试替身 + 合成片源）。
//
// 仅在设置 MISA_06_01_SHOT_DIR 时写 PNG：长按前、刚生效、按住 2 秒、松手，
// 以及宽/窄/电视尺寸控制栏和两处设置入口。截图不代表真实解码画面。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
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
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/immersive_settings_page.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/ui/pages/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 1, api: '');
const _font = 'MisaEvidenceCjk';
const _boundary = Key('misa-0601-shot-boundary');

class _Source extends SourceService {
  _Source(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<double> speeds = <double>[];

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
  Future<void> dispose(int playerId) async {
    if (!_events[playerId].isClosed) unawaited(_events[playerId].close());
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    speeds.add(speed);
  }

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async =>
      const Duration(seconds: 30);

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  void initialized() => _events.last.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 45),
      size: const Size(1920, 1080),
    ),
  );
}

Future<void> _loadFont(String family, List<String> paths) async {
  for (final path in paths) {
    final file = File(path);
    if (!await file.exists()) continue;
    try {
      final bytes = await file.readAsBytes();
      final loader = FontLoader(family)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      return;
    } catch (_) {}
  }
}

Future<void> _loadFonts() async {
  await _loadFont(_font, const [
    'C:/Windows/Fonts/simhei.ttf',
    'C:/Windows/Fonts/msyh.ttf',
  ]);
  await _loadFont('MaterialIcons', [
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
  ]);
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data?.buffer.asUint8List();
  });
  final dir = Platform.environment['MISA_06_01_SHOT_DIR'];
  if (dir == null || dir.isEmpty || bytes == null) return;
  await tester.runAsync(() async {
    final directory = Directory(dir);
    if (!directory.existsSync()) directory.createSync(recursive: true);
    final file = File('${directory.path}/$name.png');
    await file.writeAsBytes(bytes);
    // ignore: avoid_print
    print('shot: ${file.path}');
  });
}

Future<AppState> _app() async {
  final http = AppHttp();
  final source = _Source(http);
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
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return app;
}

Widget _wrap(AppState app, Widget home) => RepaintBoundary(
  key: _boundary,
  child: AppScope(
    state: app,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        fontFamily: _font,
      ),
      home: home,
    ),
  ),
);

/// 设置页需要 Material 祖先；截图边界放在 Scaffold 内部，Material 仍在最外层。
Widget _wrapPage(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    home: Scaffold(
      body: RepaintBoundary(key: _boundary, child: home),
    ),
  ),
);

Future<void> _openPlayer(
  WidgetTester tester,
  AppState app,
  String path,
  Size size,
) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  final episodes = [Episode(name: '第1集', url: path)];
  await tester.pumpWidget(
    _wrap(
      app,
      PlayerPage(
        session: PlayerSession(
          detail: VodDetail(
            id: 'show',
            name: '示例剧集',
            flags: ['线路'],
            episodes: {'线路': episodes},
            sourceKey: 'site',
          ),
          site: _site,
          flag: '线路',
          episodeIndex: 0,
          episodes: episodes,
          initialPlay: PlayResult(url: path),
        ),
      ),
    ),
  );
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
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

  testWidgets('V1 长按四个时刻：画面中央无横条，轻提示只在顶边', (tester) async {
    await tester.runAsync(_loadFonts);
    final dir = Directory.systemTemp.createTempSync('misa-0601-shot-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/v.mp4')..writeAsBytesSync([0, 1, 2]);
    final app = await _app();
    app.setPlayerSettings(app.playerSettings.copyWith(holdToSpeedRate: 2.0));
    final platform = _Platform();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    await _openPlayer(tester, app, file.path, const Size(1280, 587));
    platform.initialized();
    await tester.pump(const Duration(milliseconds: 300));
    // 等控制栏自动收起。
    await tester.pump(const Duration(seconds: 4));
    await _shot(tester, 'v1-1-before-hold');

    final center = tester.getCenter(find.byType(PlayerPage));
    final gesture = await tester.startGesture(center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 80));
    expect(platform.speeds, contains(2.0));
    final chip = find.byKey(const ValueKey('hold-rate-chip'));
    expect(chip, findsOneWidget);
    expect(tester.getRect(chip).center.dy, lessThan(120));
    await _shot(tester, 'v1-2-hold-start');

    // 按住 2 秒：轻提示已淡出，画面中央仍然没有横条。
    await tester.pump(const Duration(seconds: 2));
    expect(chip, findsNothing);
    expect(find.textContaining('长按'), findsNothing);
    await _shot(tester, 'v1-3-hold-2s');

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(platform.speeds.last, 1.0);
    await _shot(tester, 'v1-4-released');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final entry in const [
    ('v3-controls-360x800', Size(360, 800)),
    ('v3-controls-900x600', Size(900, 600)),
    ('v3-controls-1000x600', Size(1000, 600)),
    ('v3-controls-1280x587', Size(1280, 587)),
    ('v3-controls-1366x768', Size(1366, 768)),
    ('v3-controls-1920x1080', Size(1920, 1080)),
  ]) {
    testWidgets('V3 控制栏截图 ${entry.$1}', (tester) async {
      await tester.runAsync(_loadFonts);
      final dir = Directory.systemTemp.createTempSync('misa-0601-shotbar-');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final file = File('${dir.path}/v.mp4')..writeAsBytesSync([0, 1, 2]);
      final app = await _app();
      final platform = _Platform();
      final previous = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = platform;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      await _openPlayer(tester, app, file.path, entry.$2);
      platform.initialized();
      await tester.pump(const Duration(milliseconds: 300));
      if (find
          .byKey(const ValueKey('chrome-action-episodes'))
          .evaluate()
          .isEmpty) {
        await tester.tapAt(tester.getCenter(find.byType(PlayerPage)));
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(tester.takeException(), isNull);
      await _shot(tester, entry.$1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  testWidgets('V2 沉浸设置的长按倍率入口截图', (tester) async {
    await tester.runAsync(_loadFonts);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 1000);
    addTearDown(tester.view.reset);
    final app = await _app();
    await tester.pumpWidget(_wrapPage(app, const ImmersiveSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('播放行为'));
    await tester.pumpAndSettle();
    expect(find.text('长按快进倍率'), findsOneWidget);
    await _shot(tester, 'v2-immersive-playback');
  });

  testWidgets('V2 普通设置的长按倍率入口截图', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    // 设置页只需要基准 AppState；不带成员运行时，避免其它初始化干扰渲染。
    final http = AppHttp();
    final source = SourceService(
      CmsSource(http),
      JsSpiderService(),
      PySpiderService(),
      JarSpiderService(http: http),
    );
    final app = AppState(
      store: await LocalStore.create(),
      http: http,
      sourceService: source,
      searchService: SearchService(source),
      liveService: LiveService(http, source),
      driveTokens: <String, String>{},
    );
    await tester.pumpWidget(_wrapPage(app, const SettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('播放与外观'));
    await tester.pumpAndSettle();
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('播放行为'),
      320,
      scrollable: scrollable,
    );
    await tester.tap(find.text('播放行为'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('长按快进倍率'),
      320,
      scrollable: scrollable,
    );
    expect(find.text('长按快进倍率'), findsOneWidget);
    await _shot(tester, 'v2-normal-playback');
  });
}
