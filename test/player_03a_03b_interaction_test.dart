import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/app_variant.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart' show SiteConfig, SourceBean;
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/diagnostics/play_diagnosis.dart';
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
import 'package:kniephos/ui/pages/player/player_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');

const _richDetail = VodDetail(
  id: 'X',
  name: '简介测试剧',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  remarks: '正片',
  des: '这是一段已有简介，暂停时直接展示，不额外请求网络。',
  actor: '演员甲 / 演员乙',
  director: '导演丙',
  episodes: {
    'A': [
      Episode(name: '第1集', url: 'A1'),
      Episode(name: '第2集', url: 'A2'),
      Episode(name: '第3集', url: 'A3'),
    ],
  },
);

VideoEvent _initialized(Duration duration) => VideoEvent(
  eventType: VideoEventType.initialized,
  duration: duration,
  size: const Size(1920, 1080),
);

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final List<({int id, Duration position})> seekCalls = [];
  final List<double> speedCalls = [];
  final Map<int, Duration> positions = {};
  int playCalls = 0;
  int pauseCalls = 0;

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
    _events[id].add(_initialized(duration ?? const Duration(minutes: 45)));
  }

  void emitPlaying(int id, bool playing) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: playing,
      ),
    );
  }

  void emitCompleted(int id) {
    _events[id].add(VideoEvent(eventType: VideoEventType.completed));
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
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    speedCalls.add(speed);
  }

  @override
  Future<void> play(int playerId) async {
    playCalls++;
    emitPlaying(playerId, true);
  }

  @override
  Future<void> pause(int playerId) async {
    pauseCalls++;
    emitPlaying(playerId, false);
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

class _AutoResolveSource extends SourceService {
  _AutoResolveSource(AppHttp http)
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
}

Future<AppState> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _AutoResolveSource(http);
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
      autoPlayNext: true,
      immersiveMode: false,
      autoSwitchLine: true,
      useFfmpeg: false,
    ),
  );
  return app;
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

PlayerPage _page({
  VodDetail detail = _richDetail,
  PlayResult? initialPlay,
  int startPositionMs = 0,
  bool ephemeral = false,
}) => PlayerPage(
  key: UniqueKey(),
  session: PlayerSession(
    detail: detail,
    site: _site,
    flag: 'A',
    episodeIndex: 0,
    episodes: detail.episodeList('A'),
    initialPlay:
        initialPlay ??
        const PlayResult(url: 'https://example.invalid/A1.mp4', flag: 'A'),
    startPositionMs: startPositionMs,
    ephemeral: ephemeral,
  ),
);

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  bool warnIfMissed = true,
}) async {
  // 先把上一轮路由/动画推进完。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  // 控制栏可能已自动收起：鼠标悬停唤出后再点。
  if (finder.evaluate().isNotEmpty && finder.hitTestable().evaluate().isEmpty) {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 300));
    await mouse.moveTo(const Offset(642, 302));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    await mouse.removePointer();
  }
  try {
    await tester.ensureVisible(finder);
    await tester.pump();
  } catch (_) {}
  await tester.tap(finder, warnIfMissed: warnIfMissed);
  // 首个 pump 建立动画 ticker 起点，随后推进 450ms 让弹层/对话框完全入场。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump(const Duration(milliseconds: 80));
}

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
    playerSheetDepth.value = 0;
    PlayDiagnosisRecorder.instance.clearRecent();
    supportDir = await Directory.systemTemp.createTemp('misatv-03-');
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

  group('03A 控制栏/窄窗/手机锁/快捷键（真实 PlayerPage）', () {
    testWidgets(
      'U1 桌面宽窗按钮齐全、可配置显隐与顺序；窄窗低频收进更多且返回/进度仍在',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final platform = _Platform();
        VideoPlayerPlatform.instance = platform;
        final app = await _makeApp();
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_wrap(app, _page()));
        await _pump(tester, 8);
        platform.finishOpen(0);
        await _pump(tester, 8);
        platform.emitPlaying(0, true);
        await _pump(tester, 4);

        for (final id in [
          'episodes',
          'lines',
          'danmaku',
          'subtitles',
          'details',
          'diagnosis',
          'speed',
          'settings',
        ]) {
          if (kMisaTv && (id == 'episodes' || id == 'lines')) continue;
          expect(
            find.byKey(ValueKey('chrome-action-$id')),
            findsOneWidget,
            reason: '桌面宽窗直接入口 $id',
          );
        }
        // 打开设置 → 界面与快捷键：隐藏弹幕按钮并持久化。
        await _tap(
          tester,
          find.byKey(const ValueKey('chrome-action-settings')),
        );
        await _tap(tester, find.text('界面与快捷键'));
        expect(find.text('界面与快捷键'), findsWidgets);
        expect(
          tester
              .widget<Switch>(
                find.byKey(const ValueKey('chrome-visible-settings')),
              )
              .onChanged,
          isNull,
          reason: '设置入口不可移除',
        );
        await _tap(
          tester,
          find.byKey(const ValueKey('chrome-visible-danmaku')),
        );
        await _tap(tester, find.byKey(const ValueKey('chrome-up-speed')));
        expect(
          PlayerChromePrefs.load(app.store).isVisible(ChromeActionId.danmaku),
          isFalse,
        );
        final savedOrder = PlayerChromePrefs.load(app.store).effectiveOrder;
        expect(
          savedOrder.indexOf(ChromeActionId.speed),
          lessThan(savedOrder.indexOf(ChromeActionId.settings)),
        );
        // 关闭底部弹层（点击遮罩或返回）。
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _pump(tester, 10);

        // 窄窗：优先保留选集/倍速/更多/全屏，线路等低频项收进更多。
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(700, 500);
        addTearDown(tester.view.reset);
        await _pump(tester, 10);
        expect(find.byKey(const Key('narrow-more-button')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chrome-action-episodes')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chrome-action-lines')), findsNothing);
        await _tap(tester, find.byKey(const Key('narrow-more-button')));
        expect(find.text('更多'), findsWidgets);
        expect(find.byKey(const ValueKey('more-action-speed')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      skip: kMisaTv,
    );

    testWidgets(
      'U3 手机竖屏/横屏：锁定后禁拖拽双击并保留解锁与退出；转屏解除；解锁恢复',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final platform = _Platform();
        VideoPlayerPlatform.instance = platform;
        final app = await _makeApp();
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_wrap(app, _page()));
        await _pump(tester, 8);
        platform.finishOpen(0);
        await _pump(tester, 8);
        platform.emitPlaying(0, true);
        await _pump(tester, 4);

        expect(find.byKey(const Key('player-lock-button')), findsOneWidget);
        await _tap(tester, find.byKey(const Key('player-lock-button')));
        expect(find.byKey(const Key('player-unlock-button')), findsOneWidget);
        expect(find.byKey(const Key('player-lock-exit')), findsOneWidget);
        final seeksBefore = platform.seekCalls.length;
        final pausesBefore = platform.pauseCalls;
        // 锁定后横向拖动与双击都不再触发 seek / 暂停（点左侧空白避免点到锁层按钮）。
        final drag = await tester.startGesture(const Offset(40, 300));
        await drag.moveBy(const Offset(-160, 0));
        await drag.up();
        await _pump(tester, 6);
        await tester.tapAt(const Offset(40, 120));
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(const Offset(40, 120));
        await _pump(tester, 6);
        expect(platform.seekCalls.length, seeksBefore);
        expect(platform.pauseCalls, pausesBefore);
        // 解锁恢复手势。
        await _tap(tester, find.byKey(const Key('player-unlock-button')));
        expect(find.byKey(const Key('player-unlock-button')), findsNothing);
        // 锁定后转屏：不把用户困在锁定状态。
        await _tap(tester, find.byKey(const Key('player-lock-button')));
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(844, 390);
        addTearDown(tester.view.reset);
        await _pump(tester, 8);
        expect(find.byKey(const Key('player-unlock-button')), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      skip: kMisaTv,
    );

    testWidgets('U4 快捷键冲突提示不保存；改键/恢复默认跨重启保留；输入框打字不控制播放', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final app = await _makeApp();
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);

      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));

      await _tap(tester, find.text('界面与快捷键'));
      // 改「播放/暂停」为 M（与静音冲突）→ 警告且不保存。
      await _tap(
        tester,
        find.byKey(const ValueKey('shortcut-edit-togglePlay')),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await _pump(tester, 4);
      await _tap(tester, find.byKey(const Key('shortcut-capture-confirm')));
      expect(
        find.byKey(const Key('shortcut-conflict-warning')),
        findsOneWidget,
      );
      await _tap(tester, find.byKey(const Key('shortcut-capture-cancel')));
      expect(
        PlayerShortcuts.load(app.store)
            .actionForKeyId(LogicalKeyboardKey.space.keyId),
        PlayerShortcutId.togglePlay,
      );
      // 改「静音切换」为 P → 保存并重启后仍生效。
      await _tap(
        tester,
        find.byKey(const ValueKey('shortcut-edit-toggleMute')),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await _pump(tester, 4);
      await _tap(tester, find.byKey(const Key('shortcut-capture-confirm')));
      expect(
        PlayerShortcuts.load(app.store)
            .actionForKeyId(LogicalKeyboardKey.keyP.keyId),
        PlayerShortcutId.toggleMute,
      );
      final reloaded = PlayerShortcuts.load(app.store);
      expect(
        reloaded.actionForKeyId(LogicalKeyboardKey.keyP.keyId),
        PlayerShortcutId.toggleMute,
      );
      // 恢复默认。
      await _tap(tester, find.byKey(const Key('shortcut-restore-defaults')));
      expect(
        PlayerShortcuts.load(app.store)
            .actionForKeyId(LogicalKeyboardKey.keyM.keyId),
        PlayerShortcutId.toggleMute,
      );
      expect(PlayerChromePrefs.load(app.store).hidden, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('03B 下一集倒计时/书签/按剧倍速/暂停简介（真实 PlayerPage）', () {
    testWidgets('U5 完成事件触发倒计时：取消不切集；立即播放只切一次', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final app = await _makeApp();
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);
      platform.positions[0] = const Duration(minutes: 44, seconds: 50);
      platform.emitCompleted(0);
      await _pump(tester, 6);
      expect(find.byKey(const Key('next-countdown-overlay')), findsOneWidget);
      expect(find.textContaining('下一集将在'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('next-countdown-cancel')));
      expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
      await tester.pump(const Duration(seconds: 7));
      expect(platform.openedUris.length, 1, reason: '取消后不切换');

      // 重建页面走「立即播放」。
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(1);
      await _pump(tester, 8);
      platform.emitPlaying(1, true);
      await _pump(tester, 4);
      platform.emitCompleted(1);
      await _pump(tester, 6);
      expect(find.byKey(const Key('next-countdown-overlay')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('next-countdown-play-now')));
      // 旧控制器释放有 5 秒兜底超时，虚拟推进后新一集才真正打开。
      await tester.pump(const Duration(seconds: 9));
      await _pump(tester, 15);
      expect(platform.openedUris.length, 3);
      expect(platform.openedUris.last, contains('A2'));
      platform.finishOpen(2);
      await _pump(tester, 10);
      platform.emitCompleted(2);
      await _pump(tester, 6);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('U6 书签添加/改名/跳转/删除与成员隔离；输入框打字不控制播放；按剧倍速记忆', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final app = await _makeApp();
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(app, _page(startPositionMs: 120000)));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);
      expect(
        platform.seekCalls.any((e) => e.position.inMilliseconds == 120000),
        isTrue,
      );

      // 打开书签面板（经播放设置入口）。
      await tester.ensureVisible(
        find.byKey(const ValueKey('chrome-action-settings')),
      );
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('视频书签'));
      await _tap(tester, find.byKey(const Key('bookmark-add-current')));
      await tester.enterText(
        find.byKey(const Key('bookmark-name-field')),
        '高能片段A',
      );
      // 在输入框里按空格不应触发播放器暂停/恢复。
      final pausesBefore = platform.pauseCalls;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _pump(tester, 4);
      expect(platform.pauseCalls, pausesBefore);
      await _tap(tester, find.byKey(const Key('bookmark-name-confirm')));
      expect(find.text('高能片段A'), findsWidgets);
      final store = VideoBookmarkStore(app.store);
      expect(store.loadAll().single.label, '高能片段A');
      expect(store.loadAll().single.positionMs, 120000);

      // 改名。
      final bmId = store.loadAll().single.id;
      await _tap(tester, find.byKey(ValueKey('bookmark-rename-$bmId')));
      await tester.enterText(
        find.byKey(const Key('bookmark-rename-field')),
        '改名后的书签',
      );
      await _tap(tester, find.byKey(const Key('bookmark-name-confirm')));
      expect(find.text('改名后的书签'), findsWidgets);
      expect(store.loadAll().single.label, '改名后的书签');

      // 跳转（同片长不弹不确定性确认）。
      await _tap(tester, find.byKey(ValueKey('bookmark-jump-$bmId')));
      expect(
        platform.seekCalls.any((e) => e.position.inMilliseconds == 120000),
        isTrue,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('chrome-action-settings')),
      );
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('视频书签'));
      await _tap(tester, find.byKey(ValueKey('bookmark-delete-$bmId')));
      expect(store.loadAll(), isEmpty);

      // 重新添加一条，再切到成员 B：B 看不到 A 的书签；切回 A 仍在。
      await _tap(tester, find.byKey(const Key('bookmark-add-current')));
      await tester.enterText(
        find.byKey(const Key('bookmark-name-field')),
        'A 的书签',
      );
      await _tap(tester, find.byKey(const Key('bookmark-name-confirm')));
      expect(store.loadAll().single.label, 'A 的书签');
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await _pump(tester, 6);

      expect(
        await app.createViewerMember(id: 'viewer-b', displayName: 'B'),
        isNotNull,
      );
      expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
      expect(VideoBookmarkStore(app.store).loadAll(), isEmpty);
      await tester.ensureVisible(
        find.byKey(const ValueKey('chrome-action-settings')),
      );
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('视频书签'));
      // 04 起播放器在打开时绑定成员：主窗切到 B 只改变新页面/新播放的归属，
      // 当前播放页仍属于 A，面板应继续显示 A 的书签；B 的作用域为空。
      expect(find.text('A 的书签'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await _pump(tester, 6);
      expect(await app.switchViewerMember(ViewerId.defaultMember), isTrue);
      expect(VideoBookmarkStore(app.store).loadAll().single.label, 'A 的书签');

      // 按剧倍速：记住 1.5x，换到别的剧不继承临时倍速，新开同剧恢复。
      await tester.ensureVisible(
        find.byKey(const ValueKey('chrome-action-speed')),
      );
      await _tap(tester, find.byKey(const ValueKey('chrome-action-speed')));
      await _tap(tester, find.byKey(const ValueKey('speed-1.5')));
      expect(platform.speedCalls, contains(1.5));
      await tester.ensureVisible(
        find.byKey(const ValueKey('chrome-action-speed')),
      );
      await _tap(tester, find.byKey(const ValueKey('chrome-action-speed')));
      await _tap(tester, find.byKey(const Key('speed-remember-series')));
      expect(
        PerSeriesSpeedStore(app.store).speedFor(
          playbackWorkKey(
            subscriptionKey: app.activeProfileId ?? '',
            sourceKey: 'siteA',
            vodId: 'X',
          ),
        ),
        1.5,
      );
      // 另一部未确认作品打开：不继承临时 1.5x，使用默认 1.0x。
      const other = VodDetail(
        id: 'OTHER',
        name: '另一部剧',
        year: '2025',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['A'],
        episodes: {
          'A': [Episode(name: '第1集', url: 'O1')],
        },
      );
      await tester.pumpWidget(
        _wrap(
          app,
          _page(
            detail: other,
            initialPlay: const PlayResult(
              url: 'https://example.invalid/O1.mp4',
              flag: 'A',
            ),
          ),
        ),
      );
      await _pump(tester, 8);
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 8);
      expect(platform.speedCalls.last, 1.0);
      // 回到本剧：自动恢复记住的 1.5x。
      final before = platform.speedCalls.length;
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 8);
      expect(platform.speedCalls.skip(before), contains(1.5));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('U7 暂停简介：开启显示已有简介/演员且可继续/关闭；关闭开关恢复原暂停；无资料自然收起', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final app = await _makeApp();
      await PlaybackAssistantPrefs(pauseIntro: true).save(app.store);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);
      expect(find.byKey(const Key('pause-intro-panel')), findsNothing);

      // 空格暂停 → 显示已有简介，不强制取链；点继续播放恢复。
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _pump(tester, 8);
      expect(platform.pauseCalls, greaterThan(0));
      expect(find.byKey(const Key('pause-intro-panel')), findsOneWidget);
      expect(find.textContaining('这是一段已有简介'), findsOneWidget);
      expect(find.textContaining('演员甲'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('pause-intro-continue')));
      expect(find.byKey(const Key('pause-intro-panel')), findsNothing);
      expect(platform.playCalls, greaterThan(0));

      // 关闭开关后暂停恢复原行为（不显示简介 panel）。
      await tester.ensureVisible(
        find.byKey(const ValueKey('chrome-action-settings')),
      );
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('暂停时显示简介'));
      expect(PlaybackAssistantPrefs.load(app.store).pauseIntro, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _pump(tester, 8);
      expect(find.byKey(const Key('pause-intro-panel')), findsNothing);

      // 无资料详情即使开启开关也自然收起。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      SharedPreferences.setMockInitialValues({});
      final app2 = await _makeApp();
      await PlaybackAssistantPrefs(pauseIntro: true).save(app2.store);
      const noMeta = VodDetail(
        id: 'N',
        name: '无简介电影',
        year: '2024',
        type: '电影',
        sourceKey: 'siteA',
        flags: ['A'],
        episodes: {
          'A': [Episode(name: '正片', url: 'N1')],
        },
      );
      await tester.pumpWidget(
        _wrap(
          app2,
          _page(
            detail: noMeta,
            initialPlay: const PlayResult(
              url: 'https://example.invalid/N1.mp4',
              flag: 'A',
            ),
          ),
        ),
      );
      await _pump(tester, 8);
      platform.finishOpen(platform.openedUris.length - 1);
      await _pump(tester, 8);
      platform.emitPlaying(platform.openedUris.length - 1, true);
      await _pump(tester, 4);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _pump(tester, 8);
      expect(find.byKey(const Key('pause-intro-panel')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('03B 状态/持久化边界（纯存储 + 成员作用域）', () {
    testWidgets('NextEpisodeCountdown 默认 5 秒、取消不触发、立即播放只触发一次', (tester) async {
      final countdown = NextEpisodeCountdown();
      var fired = 0;
      countdown.onElapsed = () => fired++;
      countdown.start();
      expect(countdown.active, isTrue);
      expect(countdown.totalSeconds, 5);
      await tester.pump(const Duration(seconds: 4));
      expect(fired, 0);
      await tester.pump(const Duration(seconds: 2));
      expect(fired, 1);
      expect(countdown.active, isFalse);
      countdown.playNow();
      expect(fired, 1, reason: '已触发后 playNow 不重复');
      countdown.start(seconds: 5);
      countdown.playNow();
      expect(fired, 2);
      countdown.start(seconds: 5);
      countdown.cancel();
      await tester.pump(const Duration(seconds: 7));
      expect(fired, 2, reason: '取消后旧计时器不得触发');
      countdown.dispose();
    });

    test('选集观看状态：显式季集/版本/成员键、可信完成证据、无痕不写、不依赖历史', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final s = EpisodeWatchStateStore(store);
      const work = 'p1|siteA|X';
      final k1 = episodeStateKeyFor(
        workKey: work,
        episodeName: 'S01E16',
        episodeIndex: 15,
      );
      final kOtherSeason = episodeStateKeyFor(
        workKey: work,
        episodeName: 'S02E16',
        episodeIndex: 15,
      );
      final kOtherVersion = episodeStateKeyFor(
        workKey: work,
        episodeName: 'S01E16',
        episodeIndex: 15,
        versionId: 'director',
      );
      expect({k1, kOtherSeason, kOtherVersion}.length, 3);
      // 无记录：可信身份显示未看；旧记录身份不明确保持未知。
      expect(
        s.statusOf(key: k1, trustedIdentity: true),
        EpisodeWatchStatus.unwatched,
      );
      expect(
        s.statusOf(key: k1, trustedIdentity: false),
        EpisodeWatchStatus.unknown,
      );
      expect(
        await s.recordProgress(
          key: k1,
          positionMs: 120000,
          durationMs: 2700000,
        ),
        isTrue,
      );
      expect(
        s.statusOf(key: k1, trustedIdentity: true),
        EpisodeWatchStatus.inProgress,
      );
      expect(
        s.statusOf(key: kOtherSeason, trustedIdentity: true),
        EpisodeWatchStatus.unwatched,
      );
      expect(await s.recordWatched(key: k1, durationMs: 2700000), isTrue);
      var rec = s.load()[k1]!;
      expect(rec.status, EpisodeWatchStatus.watched);
      expect(rec.evidence, 'completed');
      // 已看后进度写入不回退。
      await s.recordProgress(key: k1, positionMs: 5000, durationMs: 2700000);
      expect(
        s.statusOf(key: k1, trustedIdentity: true),
        EpisodeWatchStatus.watched,
      );
      // 无痕不写。
      expect(
        await s.recordWatched(
          key: kOtherVersion,
          durationMs: 2700000,
          incognito: true,
        ),
        isFalse,
      );
      expect(s.load().containsKey(kOtherVersion), isFalse);
      // 成员隔离。
      store.viewerScope = 'viewer-b';
      final sB = EpisodeWatchStateStore(store);
      expect(
        sB.statusOf(key: k1, trustedIdentity: true),
        EpisodeWatchStatus.unwatched,
      );
      await sB.recordProgress(key: k1, positionMs: 60000, durationMs: 2700000);
      expect(
        sB.statusOf(key: k1, trustedIdentity: true),
        EpisodeWatchStatus.inProgress,
      );
      store.viewerScope = null;
      expect(
        EpisodeWatchStateStore(store).statusOf(key: k1, trustedIdentity: true),
        EpisodeWatchStatus.watched,
      );
    });

    test('按剧倍速：仅同作品键恢复、不同作品不共用、重置、无痕不写、成员隔离', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final speed = PerSeriesSpeedStore(store);
      final x = playbackWorkKey(
        subscriptionKey: 'p1',
        sourceKey: 'siteA',
        vodId: 'X',
      );
      final y = playbackWorkKey(
        subscriptionKey: 'p1',
        sourceKey: 'siteA',
        vodId: 'Y',
      );
      expect(await speed.remember(x, 1.5), isTrue);
      expect(speed.speedFor(x), 1.5);
      expect(speed.speedFor(y), isNull);
      expect(await speed.remember(y, 2.0, incognito: true), isFalse);
      expect(speed.speedFor(y), isNull);
      store.viewerScope = 'viewer-b';
      expect(PerSeriesSpeedStore(store).speedFor(x), isNull);
      await PerSeriesSpeedStore(store).remember(x, 1.25);
      expect(PerSeriesSpeedStore(store).speedFor(x), 1.25);
      store.viewerScope = null;
      expect(PerSeriesSpeedStore(store).speedFor(x), 1.5);
      expect(await PerSeriesSpeedStore(store).reset(x), isTrue);
      expect(PerSeriesSpeedStore(store).speedFor(x), isNull);
    });

    test('视频书签：按成员/作品/集隔离、排序改名删除、无痕不写', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final bookmarks = VideoBookmarkStore(store);
      VideoBookmark bm(String id, String ep, int pos, String label) =>
          VideoBookmark(
            id: id,
            workKey: 'p1|siteA|X',
            episodeKey: ep,
            episodeName: ep,
            positionMs: pos,
            durationMs: 2700000,
            label: label,
            createdAtMs: pos,
          );
      expect(await bookmarks.add(bm('b2', 'S01E01', 120000, '后')), isTrue);
      expect(await bookmarks.add(bm('b1', 'S01E01', 30000, '前')), isTrue);
      expect(await bookmarks.add(bm('b3', 'S01E02', 45000, '另一集')), isTrue);
      expect(await bookmarks.add(bm('b1', 'S01E01', 1, '重复id')), isFalse);
      final ep1 = bookmarks.forEpisode('p1|siteA|X', 'S01E01');
      expect(ep1.map((e) => e.id), ['b1', 'b2']);
      expect(await bookmarks.rename('b1', '改名', incognito: true), isFalse);
      expect(await bookmarks.rename('b1', '改名'), isTrue);
      expect(bookmarks.forEpisode('p1|siteA|X', 'S01E01').first.label, '改名');
      expect(await bookmarks.remove('b2'), isTrue);
      expect(bookmarks.forEpisode('p1|siteA|X', 'S01E01').map((e) => e.id), [
        'b1',
      ]);
      // 成员隔离与无痕。
      store.viewerScope = 'viewer-b';
      expect(VideoBookmarkStore(store).loadAll(), isEmpty);
      expect(
        await VideoBookmarkStore(store)
            .add(bm('bb', 'S01E01', 1000, 'B'), incognito: true),
        isFalse,
      );
      store.viewerScope = null;
      expect(VideoBookmarkStore(store).loadAll().length, 2);
    });

    test('暂停简介默认关闭；控制栏/快捷键持久化与恢复默认、设置入口不可移除', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      expect(PlaybackAssistantPrefs.load(store).pauseIntro, isFalse);
      expect(PlaybackAssistantPrefs.load(store).countdownSeconds, 5);
      await const PlaybackAssistantPrefs(
        pauseIntro: true,
        countdownSeconds: 8,
      ).save(store);
      final prefs = PlaybackAssistantPrefs.load(store);
      expect(prefs.pauseIntro, isTrue);
      expect(prefs.countdownSeconds, 8);

      // 控制栏显隐/顺序。
      var chrome = const PlayerChromePrefs();
      expect(chrome.effectiveOrder, kDefaultChromeOrder);
      chrome = chrome.setVisible(ChromeActionId.settings, false);
      expect(chrome.isVisible(ChromeActionId.settings), isTrue);
      chrome = chrome
          .setVisible(ChromeActionId.danmaku, false)
          .move(ChromeActionId.speed, -1);
      expect(chrome.isVisible(ChromeActionId.danmaku), isFalse);
      expect(
        chrome.effectiveOrder.indexOf(ChromeActionId.speed),
        lessThan(chrome.effectiveOrder.indexOf(ChromeActionId.diagnosis)),
      );
      await chrome.save(store);
      final loadedChrome = PlayerChromePrefs.load(store);
      expect(loadedChrome.isVisible(ChromeActionId.danmaku), isFalse);
      expect(loadedChrome.effectiveOrder, chrome.effectiveOrder);
      expect(loadedChrome.effectiveOrder, containsAll(ChromeActionId.values));

      // 快捷键：默认同旧版，冲突检测，改键持久化，恢复默认。
      final shortcuts = PlayerShortcuts.defaults();
      expect(
        shortcuts.actionForKeyId(LogicalKeyboardKey.space.keyId),
        PlayerShortcutId.togglePlay,
      );
      expect(
        shortcuts.actionForKeyId(LogicalKeyboardKey.keyM.keyId),
        PlayerShortcutId.toggleMute,
      );
      expect(
        shortcuts.actionForKeyId(LogicalKeyboardKey.escape.keyId),
        PlayerShortcutId.back,
      );
      expect(shortcuts.bindings[PlayerShortcutId.nextEpisode], 0);
      expect(
        shortcuts.conflictOf(
          PlayerShortcutId.togglePlay,
          LogicalKeyboardKey.keyM.keyId,
        ),
        PlayerShortcutId.toggleMute,
      );
      expect(
        shortcuts.conflictOf(
          PlayerShortcutId.togglePlay,
          LogicalKeyboardKey.keyP.keyId,
        ),
        isNull,
      );
      final rebound = shortcuts.rebind(
        PlayerShortcutId.toggleMute,
        LogicalKeyboardKey.keyP.keyId,
      );
      await rebound.save(store);
      final reloaded = PlayerShortcuts.load(store);
      expect(
        reloaded.actionForKeyId(LogicalKeyboardKey.keyP.keyId),
        PlayerShortcutId.toggleMute,
      );
      expect(
        reloaded.actionForKeyId(LogicalKeyboardKey.space.keyId),
        PlayerShortcutId.togglePlay,
      );
      await PlayerShortcuts.restoreDefaults(store);
      expect(
        PlayerShortcuts.load(store)
            .actionForKeyId(LogicalKeyboardKey.keyM.keyId),
        PlayerShortcutId.toggleMute,
      );
    });
  });

  group('03A TV 遥控器与显隐、03B 书签边界（真实 PlayerPage）', () {
    testWidgets('U2 TV 方向键与确定完成选集/倍速，连续返回不误退出，控件隐藏后不拦截画面', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final app = await _makeApp();
      await app.setPlayerSettings(
        app.playerSettings.copyWith(immersiveMode: true),
      );
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);

      String? focusedSheetTitle() {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return null;
        final tile = ctx.findAncestorWidgetOfExactType<PlayerSheetTile>();
        if (tile != null) return tile.title;
        final chip = ctx.findAncestorWidgetOfExactType<ChoiceChip>();
        final label = chip?.label;
        return label is Text ? label.data : null;
      }

      bool focusedEpisodeTile(int index) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var hit = false;
        ctx.visitAncestorElements((e) {
          if (e.widget is InkWell) {
            var contains = false;
            void visit(Element c) {
              if (contains) return;
              final w = c.widget;
              if (w is Text && w.data == '第${index + 1}集') {
                contains = true;
                return;
              }
              c.visitChildren(visit);
            }

            e.visitChildren(visit);
            if (contains) hit = true;
            return false;
          }
          return true;
        });
        return hit;
      }

      Future<void> press(LogicalKeyboardKey key, {int steps = 2}) async {
        await tester.sendKeyEvent(key);
        for (var i = 0; i < steps; i++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
      }

      Future<void> settleSheet() async {
        await tester.pump();
        for (var i = 0; i < 24; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 40));
      }

      Future<bool> moveToTile(String title, {int max = 16}) async {
        for (var i = 0; i < max; i++) {
          if (focusedSheetTitle() == title) return true;
          await press(LogicalKeyboardKey.arrowDown, steps: 2);
        }
        return focusedSheetTitle() == title;
      }

      // 1) 遥控器菜单键 → 选集（首项获焦）→ 方向键定位第 2 集 → 确定切换。
      await press(LogicalKeyboardKey.keyC);
      await settleSheet();
      expect(find.text('菜单'), findsWidgets);
      expect(focusedSheetTitle(), '选集');
      await press(LogicalKeyboardKey.enter);
      await settleSheet();
      expect(find.textContaining('共 3 集'), findsOneWidget);
      // 首项聚焦在面板头部控件，方向键向下进入集数网格后向左/右定位第 2 集。
      await press(LogicalKeyboardKey.arrowDown, steps: 2);
      var focusedSecond = focusedEpisodeTile(1);
      for (var i = 0; i < 4 && !focusedSecond; i++) {
        await press(LogicalKeyboardKey.arrowLeft, steps: 2);
        focusedSecond = focusedEpisodeTile(1);
      }
      for (var i = 0; i < 4 && !focusedSecond; i++) {
        await press(LogicalKeyboardKey.arrowRight, steps: 2);
        focusedSecond = focusedEpisodeTile(1);
      }
      expect(focusedSecond, isTrue, reason: '方向键应能移动到第 2 集');
      await press(LogicalKeyboardKey.enter);
      await settleSheet();
      await tester.pump(const Duration(seconds: 9));
      await _pump(tester, 15);
      expect(platform.openedUris.length, 2);
      expect(platform.openedUris.last, contains('A2'));
      platform.finishOpen(1);
      await _pump(tester, 10);
      platform.emitPlaying(1, true);
      await _pump(tester, 4);

      // 2) 菜单 → 倍速 → 方向键选 1.5x → 确定生效。
      await press(LogicalKeyboardKey.keyC);
      await settleSheet();
      expect(await moveToTile('倍速'), isTrue);
      await press(LogicalKeyboardKey.enter);
      await settleSheet();
      expect(find.text('播放速度'), findsOneWidget);
      var focusedRate = false;
      for (var i = 0; i < 12; i++) {
        if (focusedSheetTitle() == '1.5x') {
          focusedRate = true;
          break;
        }
        await press(LogicalKeyboardKey.arrowRight, steps: 2);
      }
      expect(focusedRate, isTrue, reason: '方向键应能在倍速面板移动到 1.5x');
      await press(LogicalKeyboardKey.enter);
      await settleSheet();
      expect(platform.speedCalls, contains(1.5));
      expect(find.text('播放速度'), findsNothing);

      // 3) 连续打开/返回面板不误退出。
      await press(LogicalKeyboardKey.keyC);
      await settleSheet();
      expect(find.text('菜单'), findsWidgets);
      await press(LogicalKeyboardKey.escape);
      await settleSheet();
      await press(LogicalKeyboardKey.keyC);
      await settleSheet();
      expect(find.text('菜单'), findsWidgets);
      await press(LogicalKeyboardKey.escape);
      await settleSheet();
      expect(find.byType(PlayerPage), findsOneWidget);

      // 4) 重复全屏切换不崩溃、不退出页面。
      await press(LogicalKeyboardKey.keyF);
      await press(LogicalKeyboardKey.keyF);
      expect(find.byType(PlayerPage), findsOneWidget);

      // 5) 控制栏自动隐藏后不拦截画面点击；点击画面仅唤出控制栏，不误触按钮。
      platform.emitPlaying(platform.openedUris.length - 1, true);
      await _pump(tester, 4);
      // 鼠标移入控制栏区域唤出并刷新自动收起计时。
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 300));
      await mouse.moveTo(const Offset(642, 302));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await mouse.removePointer();
      final settingsBtn = find.byKey(const ValueKey('chrome-action-settings'));
      expect(settingsBtn, findsOneWidget);
      final settingsCenter = tester.getCenter(settingsBtn);
      await tester.pump(const Duration(seconds: 5));
      await _pump(tester, 6);
      expect(
        settingsBtn.hitTestable(),
        findsNothing,
        reason: '隐藏后控制栏 IgnorePointer，不接收点击',
      );
      await tester.tapAt(settingsCenter);
      await tester.pump();
      await _pump(tester, 6);
      expect(find.text('外部播放器'), findsNothing, reason: '隐藏后的点击不得触发原位置按钮');
      // 点击画面中央（真正的视频区域）才唤出控制栏。
      await tester.tapAt(const Offset(640, 300));
      await tester.pump();
      await _pump(tester, 6);
      expect(settingsBtn.hitTestable(), findsOneWidget, reason: '点击画面唤出控制栏');
      await _tap(tester, settingsBtn);
      expect(find.text('外部播放器'), findsWidgets);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('U6b 书签重启保留/切集隔离/跨版本时间轴确认/无痕不写', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final app = await _makeApp();
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      // 预先写入一条 45 分钟版本的「第1集」书签（模拟重启前/其他版本记录）。
      const workKey = '|siteA|X';
      final ep1Key = episodeWatchKeyFor(
        workKey: workKey,
        episode: const Episode(name: '第1集', url: 'A1'),
        index: 0,
      ).key;
      final store = VideoBookmarkStore(app.store);
      await store.add(
        VideoBookmark(
          id: 'bm-persist',
          workKey: workKey,
          episodeKey: ep1Key,
          episodeName: '第1集',
          positionMs: 900000,
          durationMs: 2700000,
          label: '旧版书签',
          createdAtMs: 1,
        ),
      );

      // 当前打开的是 30 分钟版本（与书签片长差异明显）→ 跳转前必须确认。
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0, duration: const Duration(minutes: 30));
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);

      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('视频书签'));
      expect(find.text('旧版书签'), findsWidgets, reason: '重启后书签仍按集定位');
      final beforeSeeks = platform.seekCalls.length;
      await _tap(
        tester,
        find.byKey(const ValueKey('bookmark-jump-bm-persist')),
      );
      expect(find.text('时间轴可能不同'), findsOneWidget);
      expect(platform.seekCalls.length, beforeSeeks, reason: '未确认前不跳转');
      await _tap(tester, find.byKey(const Key('bookmark-jump-confirm')));
      expect(
        platform.seekCalls.any((e) => e.position.inMilliseconds == 900000),
        isTrue,
      );
      await settleSheetAfterJump(tester);

      // 切到第 2 集：第 1 集书签不串集；切回第 1 集仍在。
      if (kMisaTv) {
        // TV 编译变体底栏不直接提供选集入口，经聚合菜单进入。
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.pump();
        await _pump(tester, 22);
        expect(find.text('菜单'), findsWidgets);
        await _tap(tester, find.text('选集'));
      } else {
        await _tap(
          tester,
          find.byKey(const ValueKey('chrome-action-episodes')),
        );
      }
      await _tap(tester, find.text('第2集'));
      await tester.pump(const Duration(seconds: 9));
      await _pump(tester, 15);
      final id2 = platform.openedUris.length - 1;
      platform.finishOpen(id2, duration: const Duration(minutes: 45));
      await _pump(tester, 10);
      platform.emitPlaying(id2, true);
      await _pump(tester, 4);
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('视频书签'));
      expect(find.text('旧版书签'), findsNothing);
      expect(find.text('当前集还没有书签。'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      // 无痕 / 临时会话：书签面板明示不保存，也不写入存储。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(_wrap(app, _page(ephemeral: true)));
      await _pump(tester, 8);
      final id3 = platform.openedUris.length - 1;
      platform.finishOpen(id3, duration: const Duration(minutes: 45));
      await _pump(tester, 8);
      platform.emitPlaying(id3, true);
      await _pump(tester, 4);
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('视频书签'));
      expect(find.textContaining('临时 / 无痕会话不保存视频书签'), findsOneWidget);
      expect(find.byKey(const Key('bookmark-add-current')), findsNothing);
      expect(VideoBookmarkStore(app.store).loadAll().length, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets(
      'U5b 睡眠定时优先于下一集倒计时；关闭连播/最后一集不触发',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final platform = _Platform();
        VideoPlayerPlatform.instance = platform;
        final app = await _makeApp();
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_wrap(app, _page()));
        await _pump(tester, 8);
        platform.finishOpen(0);
        await _pump(tester, 8);
        platform.emitPlaying(0, true);
        await _pump(tester, 4);

        // 通过睡眠定时按钮设为「本集播完」。
        await _tap(tester, find.byTooltip('睡眠定时'));
        await _tap(tester, find.text('播完当前视频后暂停（不连播）'));
        expect(platform.openedUris.length, 1);
        final pausesBefore = platform.pauseCalls;
        platform.emitCompleted(0);
        await _pump(tester, 10);
        expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
        expect(platform.openedUris.length, 1, reason: '睡眠定时到点不自动连播');
        expect(platform.pauseCalls, greaterThan(pausesBefore));
        expect(find.textContaining('睡眠定时器已暂停播放'), findsWidgets);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));

        // 关闭自动连播不触发倒计时。
        SharedPreferences.setMockInitialValues({});
        final platform2 = _Platform();
        VideoPlayerPlatform.instance = platform2;
        final app2 = await _makeApp();
        await app2.setPlayerSettings(
          app2.playerSettings.copyWith(autoPlayNext: false),
        );
        await tester.pumpWidget(_wrap(app2, _page()));
        await _pump(tester, 8);
        platform2.finishOpen(0);
        await _pump(tester, 8);
        platform2.emitPlaying(0, true);
        await _pump(tester, 4);
        platform2.emitCompleted(0);
        await _pump(tester, 10);
        expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
        expect(platform2.openedUris.length, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));

        // 最后一集（单集）不触发倒计时。
        SharedPreferences.setMockInitialValues({});
        final platform3 = _Platform();
        VideoPlayerPlatform.instance = platform3;
        final app3 = await _makeApp();
        const single = VodDetail(
          id: 'S',
          name: '单集片',
          year: '2024',
          type: '电影',
          sourceKey: 'siteA',
          flags: ['A'],
          episodes: {
            'A': [Episode(name: '正片', url: 'S1')],
          },
        );
        await tester.pumpWidget(
          _wrap(
            app3,
            _page(
              detail: single,
              initialPlay: const PlayResult(
                url: 'https://example.invalid/S1.mp4',
                flag: 'A',
              ),
            ),
          ),
        );
        await _pump(tester, 8);
        platform3.finishOpen(0);
        await _pump(tester, 8);
        platform3.emitPlaying(0, true);
        await _pump(tester, 4);
        platform3.emitCompleted(0);
        await _pump(tester, 10);
        expect(find.byKey(const Key('next-countdown-overlay')), findsNothing);
        expect(platform3.openedUris.length, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      skip: kMisaTv,
    );
  });
}

Future<void> settleSheetAfterJump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
}
