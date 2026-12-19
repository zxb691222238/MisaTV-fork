import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/live.dart';
import 'package:kniephos/models/site_config.dart';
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
import 'package:kniephos/ui/pages/live_player_page.dart';
import 'package:kniephos/ui/widgets/play_diagnosis_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _bean = LiveBean(
  name: '测试直播',
  api: '',
  type: '0',
  url: 'https://example.invalid/live.txt',
);

const _ch1 = LiveChannel(
  name: '频道一',
  urls: [
    'https://example.invalid/ch1_line1.m3u8\$线路一',
    'https://example.invalid/ch1_line2.m3u8\$线路二',
  ],
);

const _ch2 = LiveChannel(
  name: '频道二',
  urls: ['https://example.invalid/ch2_line1.m3u8\$线路一'],
);

const _groups = [
  LiveGroup(group: '分组', channels: [_ch1, _ch2]),
];

class _LivePlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final Map<int, int> playCalls = {};

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
    return id;
  }

  void finishOpen(int id) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 10),
        size: const Size(1280, 720),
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

  void bufferingStart(int id) {
    _events[id].add(VideoEvent(eventType: VideoEventType.bufferingStart));
  }

  void bufferingEnd(int id) {
    _events[id].add(VideoEvent(eventType: VideoEventType.bufferingEnd));
  }

  void emitError(int id) {
    _events[id].addError(
      PlatformException(code: 'VideoError', message: '模拟直播内核错误'),
    );
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {
    if (!_events[playerId].isClosed) unawaited(_events[playerId].close());
  }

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
    playCalls[playerId] = (playCalls[playerId] ?? 0) + 1;
    emitPlaying(playerId, true);
  }

  @override
  Future<void> pause(int playerId) async => emitPlaying(playerId, false);

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(),
    PySpiderService(),
    JarSpiderService(http: http),
  );
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  await app.setPlayerSettings(app.playerSettings.copyWith(useFfmpeg: false));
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

Future<void> _hover(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(640, 300));
  await mouse.moveTo(const Offset(642, 302));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 30));
  await mouse.removePointer();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late VideoPlayerPlatform previousPlatform;
  late PlayDiagnosisRecorder previousRecorder;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-r5-live-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    previousPlatform = VideoPlayerPlatform.instance;
    previousRecorder = PlayDiagnosisRecorder.instance;
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    PlayDiagnosisRecorder.instance = previousRecorder;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await supportDir.exists()) await supportDir.delete(recursive: true);
  });

  group('R5 真实 LivePlayerPage 组件路径（假后端）', () {
    testWidgets('起播/缓冲/换台/旧回调/退出：当前频道与已归档频道统计互不覆盖，界面与统计一致', (tester) async {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(clock: () => now);
      PlayDiagnosisRecorder.instance = recorder;
      final app = await _makeApp();
      final platform = _LivePlatform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      var exited = false;
      await tester.pumpWidget(
        _wrap(
          app,
          LivePlayerPage(
            bean: _bean,
            channel: _ch1,
            initialLine: channelLines(_ch1).first,
            groups: _groups,
            initialGroup: '分组',
            onExit: () async => exited = true,
          ),
        ),
      );
      await _pump(tester, 10);
      expect(platform.openedUris.single, contains('ch1_line1.m3u8'));
      now += 800 * 1000;
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      await _pump(tester, 6);

      var report = recorder.reportForMember('default')!;
      expect(report.kind, PlayKind.live);
      expect(report.outcome, RequestOutcome.success);
      expect(report.playing, isTrue);
      expect(recorder.recentStats().requestSampleCount, 0, reason: '仍在播未归档');

      // 频道一播放中缓冲 1 次 1.5 秒。
      now += 2000 * 1000;
      platform.bufferingStart(0);
      await _pump(tester, 4);
      now += 1500 * 1000;
      platform.bufferingEnd(0);
      await _pump(tester, 6);
      report = recorder.reportForMember('default')!;
      expect(report.bufferingCount, 1);
      expect(report.bufferingTotalMs, 1500);

      // 数字键 2 换到频道二。
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await _pump(tester, 4);
      await tester.pump(const Duration(milliseconds: 1300));
      await _pump(tester, 10);
      expect(platform.openedUris.length, 2);
      expect(platform.openedUris.last, contains('ch2_line1.m3u8'));

      final src1 = PlayDiagnosisRecorder.stableSourceKey('live|测试直播|频道一');
      final src2 = PlayDiagnosisRecorder.stableSourceKey('live|测试直播|频道二');
      var stats = recorder.recentStats();
      expect(stats.requestSampleCount, 1, reason: '换台归档频道一恰好一次');
      expect(stats.requestSuccessCount, 1);
      expect(stats.bySource[src1]?.success, 1);
      expect(stats.bySource[src2], isNull, reason: '当前频道尚未归档，不能混入');

      // 频道二起播成功。
      report = recorder.reportForMember('default')!;
      expect(report.kind, PlayKind.live);
      expect(report.outcome, RequestOutcome.inProgress);
      now += 500 * 1000;
      platform.finishOpen(1);
      await _pump(tester, 10);
      platform.emitPlaying(1, true);
      await _pump(tester, 6);
      report = recorder.reportForMember('default')!;
      expect(report.outcome, RequestOutcome.success);

      // 旧频道迟到回调（错误/缓冲）不得改写当前频道或触发误切线路。
      platform.emitError(0);
      platform.bufferingStart(0);
      await _pump(tester, 10);
      report = recorder.reportForMember('default')!;
      expect(report.outcome, RequestOutcome.success);
      expect(report.playbackInterruption, DiagnoseFailure.none);
      expect(platform.openedUris.length, 2);
      expect(find.textContaining('当前线路无法播放'), findsNothing);

      // 当前频道二缓冲 1 次 600ms：报告与界面一致。
      now += 1000 * 1000;
      platform.bufferingStart(1);
      await _pump(tester, 4);
      now += 600 * 1000;
      platform.bufferingEnd(1);
      await _pump(tester, 6);
      report = recorder.reportForMember('default')!;
      expect(report.bufferingCount, 1);
      expect(report.bufferingTotalMs, 600);
      expect(report.outcome, RequestOutcome.success);

      // 打开播放器内「诊断」面板：界面数值与统计一致。
      await _hover(tester);
      await tester.ensureVisible(find.text('诊断'));
      await tester.pump();
      await tester.tap(find.text('诊断'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(const Key('play-diagnosis-headline')), findsOneWidget);
      // 仍在播放时界面只显示观测中，不提前宣称最终缓冲统计。
      expect(
        tester
            .widget<Text>(find.byKey(const Key('play-diagnosis-buffering')))
            .data,
        '播放中缓冲：观测中（仍在播放，未能观测完整）',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      // 退出：当前频道二归档，与频道一各自保留成功样本。
      await _hover(tester);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(exited, isTrue);
      stats = recorder.recentStats();
      expect(stats.requestSampleCount, 2);
      expect(stats.requestSuccessCount, 2);
      expect(stats.bySource[src1]?.success, 1);
      expect(stats.bySource[src2]?.success, 1, reason: '当前频道归档后覆盖各自统计');
      expect(stats.bufferingEvents, 2);

      // 退出归档后再次查看诊断界面：缓冲与按来源统计与 recorder 一致。
      await tester.pumpWidget(
        _wrap(
          app,
          Scaffold(
            body: SingleChildScrollView(
              child: PlayDiagnosisBody(
                recorder: recorder,
                memberKey: 'default',
              ),
            ),
          ),
        ),
      );
      await _pump(tester, 6);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('play-diagnosis-buffering')))
            .data,
        '播放中缓冲：1 次，共 600 ms',
      );
      // 近期线路统计面板（设置/诊断入口共用组件）与 recorder 统计一致。
      await tester.pumpWidget(
        _wrap(
          app,
          Scaffold(
            body: SingleChildScrollView(
              child: RecentLineStatsBody(
                recorder: recorder,
                memberKey: 'default',
              ),
            ),
          ),
        ),
      );
      await _pump(tester, 6);
      expect(find.textContaining('请求样本：2（成功 2'), findsOneWidget);
      expect(find.textContaining('live 成功2/失败0/取消0'), findsOneWidget);
      expect(
        find.textContaining('$src1 成功1/失败0/取消0'),
        findsOneWidget,
        reason: '诊断面板按来源列出频道一归档样本',
      );
      expect(
        find.textContaining('$src2 成功1/失败0/取消0'),
        findsOneWidget,
        reason: '诊断面板按来源列出频道二归档样本，互不覆盖',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('无痕直播不归档统计也不生成可复制报告；界面给出无痕提示', (tester) async {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(clock: () => now);
      PlayDiagnosisRecorder.instance = recorder;
      final app = await _makeApp();
      final platform = _LivePlatform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrap(
          app,
          LivePlayerPage(
            bean: _bean,
            channel: _ch1,
            initialLine: channelLines(_ch1).first,
            ephemeral: true,
          ),
        ),
      );
      await _pump(tester, 10);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      await _pump(tester, 6);
      final report = recorder.reportForMember('default')!;
      expect(report.ephemeral, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pump(tester, 6);
      final stats = recorder.recentStats();
      expect(stats.requestSampleCount, 0, reason: '无痕不进入统计');
      expect(recorder.recentAttempts(), isEmpty);

      // 诊断面板同样提示无痕且不给可复制报告正文。
      await tester.pumpWidget(
        _wrap(
          app,
          Scaffold(
            body: SingleChildScrollView(
              child: PlayDiagnosisBody(
                recorder: recorder,
                memberKey: 'default',
              ),
            ),
          ),
        ),
      );
      await _pump(tester, 4);
      expect(find.textContaining('无痕 / 临时会话只提供即时提示'), findsOneWidget);
      await tester.tap(find.text('复制脱敏报告'));
      await _pump(tester, 4);
      expect(find.textContaining('无痕会话不生成可复制报告'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('直播播放中内核报错：显示错误与诊断入口，记录播放中断并归档一次', (tester) async {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(clock: () => now);
      PlayDiagnosisRecorder.instance = recorder;
      final app = await _makeApp();
      final platform = _LivePlatform();
      VideoPlayerPlatform.instance = platform;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrap(
          app,
          LivePlayerPage(
            bean: _bean,
            channel: _ch1,
            initialLine: channelLines(_ch1).first,
            groups: _groups,
            initialGroup: '分组',
          ),
        ),
      );
      await _pump(tester, 10);
      now += 500 * 1000;
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      await _pump(tester, 6);
      now += 2000 * 1000;
      platform.emitError(0);
      await _pump(tester, 12);

      expect(find.byKey(const Key('live-error-diagnosis')), findsOneWidget);
      expect(find.textContaining('模拟直播内核错误'), findsOneWidget);
      final report = recorder.reportForMember('default')!;
      expect(report.outcome, RequestOutcome.success, reason: '起播成功但播放中断');
      expect(report.playbackInterruption, isNot(DiagnoseFailure.none));
      final stats = recorder.recentStats();
      expect(stats.requestSampleCount, 1);
      expect(stats.playbackInterruptedCount, 1);
      expect(stats.requestFailureCount, 0);

      await tester.tap(find.byKey(const Key('live-error-diagnosis')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(const Key('play-diagnosis-headline')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
