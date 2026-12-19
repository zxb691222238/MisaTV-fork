import 'dart:async';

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

class _RuntimeSource extends SourceService {
  _RuntimeSource(AppHttp http, this.onResolve)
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

class _RuntimeVideoPlatform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];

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
        duration: const Duration(minutes: 12),
        size: const Size(640, 360),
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
      PlatformException(code: 'VideoError', message: '模拟内核错误'),
    );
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
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _app(_RuntimeSource source, AppHttp http) async => AppState(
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

Future<void> _pump(WidgetTester tester, [int frames = 10]) async {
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('02A A1/A2/A3 统计与生产调用方', () {
    test('A3 模型：默认时钟单调且非墙上时间；稳定线路按订阅/来源聚合；禁用/无痕/取消不污染；清空按成员', () async {
      // 默认时钟使用进程内 Stopwatch，不会因系统时间回拨出现负值/巨大值。
      final wallEpochUs = DateTime.now().microsecondsSinceEpoch;
      final defaultRecorder = PlayDiagnosisRecorder();
      final reqd = defaultRecorder.beginRequest(
        kind: PlayKind.vod,
        platform: PlayPlatform.windows,
        kernel: PlayKernel.fvpLibmdk,
        startKind: PlayStartKind.cold,
      );
      final tokd = defaultRecorder.beginAttempt(
        reqd,
        lineIdentity: 'line-default',
      )!;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      defaultRecorder.endAttempt(reqd, tokd, AttemptOutcome.success);
      defaultRecorder.freezeStartup(reqd);
      final reportD = defaultRecorder.report(reqd)!;
      expect(reportD.elapsedMs, lessThan(100000));
      expect(reportD.elapsedMs, greaterThanOrEqualTo(0));
      expect(reportD.elapsedMs, lessThan(wallEpochUs));
      defaultRecorder.closePlayback(reqd);

      var now = 0;
      final r = PlayDiagnosisRecorder(clock: () => now, maxRecentAttempts: 10);
      void advance(int ms) => now += ms * 1000;

      int startRequest(
        String member, {
        bool ephemeral = false,
        PlayKind? kind,
      }) {
        return r.beginRequest(
          kind: kind ?? PlayKind.vod,
          platform: PlayPlatform.windows,
          kernel: PlayKernel.fvpLibmdk,
          startKind: PlayStartKind.cold,
          ephemeral: ephemeral,
          memberKey: member,
        );
      }

      // 同线路换集/签名地址刷新（lineIdentity 相同）聚合到同一个稳定 key。
      for (final episodePos in [1, 2]) {
        final req = startRequest('a');
        final tok = r.beginAttempt(
          req,
          lineIdentity: 'vod|sub-main|site-a|线路A',
          sourceIdentity: 'sub-main|site-a',
        )!;
        advance(100);
        r.endAttempt(
          req,
          tok,
          episodePos == 1 ? AttemptOutcome.failed : AttemptOutcome.success,
          failure: episodePos == 1
              ? DiagnoseFailure.linkTimeout
              : DiagnoseFailure.none,
        );
        r.endRequest(
          req,
          outcome: episodePos == 1
              ? RequestOutcome.failed
              : RequestOutcome.success,
          failure: episodePos == 1
              ? DiagnoseFailure.linkTimeout
              : DiagnoseFailure.none,
        );
      }
      // 同名不同订阅 → 不同稳定 key。
      final reqOtherSub = startRequest('a');
      final tokOtherSub = r.beginAttempt(
        reqOtherSub,
        lineIdentity: 'vod|sub-backup|site-a|线路A',
        sourceIdentity: 'sub-backup|site-a',
      )!;
      advance(100);
      r.endAttempt(reqOtherSub, tokOtherSub, AttemptOutcome.success);
      r.endRequest(reqOtherSub, outcome: RequestOutcome.success);

      // 缺可靠标识 → 样本保留但不进 byLine。
      final reqUnknownLine = startRequest('a');
      final tokUnknown = r.beginAttempt(reqUnknownLine)!;
      advance(100);
      r.endAttempt(reqUnknownLine, tokUnknown, AttemptOutcome.success);
      r.endRequest(reqUnknownLine, outcome: RequestOutcome.success);

      // 取消不计入线路成功/失败样本。
      final reqCancel = startRequest('a');
      r.beginAttempt(
        reqCancel,
        lineIdentity: 'vod|sub-main|site-a|线路A',
        sourceIdentity: 'sub-main|site-a',
      )!;
      advance(50);
      r.endRequest(reqCancel, outcome: RequestOutcome.cancelled);

      // 禁用统计：后续请求不归档（不污染排序）。
      r.statisticsEnabled = false;
      final reqDisabled = startRequest('a');
      final tokDisabled = r.beginAttempt(
        reqDisabled,
        lineIdentity: 'vod|sub-main|site-a|线路A',
        sourceIdentity: 'sub-main|site-a',
      )!;
      advance(50);
      r.endAttempt(reqDisabled, tokDisabled, AttemptOutcome.success);
      r.endRequest(reqDisabled, outcome: RequestOutcome.success);
      r.statisticsEnabled = true;

      // 无痕（含直播形态）不归档、不进入可复制报告。
      final reqEph = startRequest('a', ephemeral: true, kind: PlayKind.live);
      final tokEph = r.beginAttempt(
        reqEph,
        lineIdentity: 'live|源|频道|线路',
        sourceIdentity: 'live|源|频道',
      )!;
      advance(50);
      r.endAttempt(reqEph, tokEph, AttemptOutcome.success);
      r.endRequest(reqEph, outcome: RequestOutcome.success);

      final stats = r.recentStats(memberKey: 'a');
      expect(stats.byLine.length, 2);
      final mainKey = stats.byLine.keys.firstWhere(
        (k) => stats.byLine[k]!.samples == 2,
      );
      final mainLine = stats.byLine[mainKey]!;
      expect(mainLine.success, 1);
      expect(mainLine.failed, 1);
      expect(mainLine.cancelled, 1);
      expect(mainLine.samples, 2, reason: '取消不计入 ranking 样本');
      expect(mainLine.successRate, 0.5);
      expect(mainLine.recentFailureCount, 1);
      expect(mainLine.lastFailure, DiagnoseFailure.linkTimeout);
      final otherSubKey = stats.byLine.keys.firstWhere((k) => k != mainKey);
      expect(stats.byLine[otherSubKey]!.samples, 1);
      expect(mainKey, isNot(otherSubKey));
      // 未知线路样本仍在总样本里（不因缺标识被丢弃或乱归类）。
      expect(stats.sampleCount, 5); // 2 + otherSub + unknown + cancel
      expect(stats.cancelledCount, 1);
      // 取消/无痕/禁用不进入请求成功分母污染。
      expect(stats.requestSuccessCount, 3); // 线路A成功 + 其他订阅 + 未知线路
      expect(stats.requestFailureCount, 1);
      expect(stats.requestCancelledCount, 1);
      expect(stats.playbackInterruptedCount, 0);

      // A/B 成员互不读、互不清：B 清空不影响 A 的活动请求，也不产生取消样本。
      final reqA = startRequest('a');
      final tokA = r.beginAttempt(
        reqA,
        lineIdentity: 'vod|sub-main|site-a|线路A',
      )!;
      final reqB = startRequest('b');
      final tokB = r.beginAttempt(reqB, lineIdentity: 'line-b')!;
      expect(
        r.reportForMember('a')!.requestId,
        isNot(r.reportForMember('b')!.requestId),
      );
      r.clear(memberKey: 'b');
      // B 被清空且未产生取消样本；A 仍在进行，不被取消。
      expect(r.reportForMember('b'), isNull);
      expect(r.recentStats(memberKey: 'b').sampleCount, 0);
      expect(r.recentStats(memberKey: 'b').requestSampleCount, 0);
      final reportA = r.reportForMember('a')!;
      expect(reportA.outcome, RequestOutcome.inProgress);
      expect(reportA.attempts.single.outcome, AttemptOutcome.inProgress);
      advance(100);
      r.endAttempt(reqA, tokA, AttemptOutcome.success);
      r.freezeStartup(reqA);
      r.closePlayback(reqA);
      final statsA = r.recentStats(memberKey: 'a');
      expect(statsA.requestSampleCount, 6);
      expect(statsA.requestSuccessCount, 4);
      expect(statsA.requestFailureCount, 1);
      expect(statsA.requestCancelledCount, 1);
      // 清空 A 丢弃当前报告且不立即出现取消样本。
      r.clear(memberKey: 'a');
      expect(r.reportForMember('a'), isNull);
      expect(r.recentStats(memberKey: 'a').sampleCount, 0);
      expect(r.recentStats(memberKey: 'a').requestSampleCount, 0);
      // B 的未完成请求不因 A 清空而被取消（结束无副作用）。
      r.endAttempt(reqB, tokB, AttemptOutcome.cancelled);
      r.endRequest(reqB, outcome: RequestOutcome.cancelled);
    });

    test('A1 模型：尝试1超时、尝试2成功、随后播放中断 → 起播成功+中断原因+各线路样本分开', () {
      var now = 0;
      final r = PlayDiagnosisRecorder(clock: () => now);
      final req = r.beginRequest(
        kind: PlayKind.vod,
        platform: PlayPlatform.windows,
        kernel: PlayKernel.fvpLibmdk,
        startKind: PlayStartKind.cold,
      );
      final t1 = r.beginAttempt(
        req,
        lineIdentity: 'vod|sub|site|line1',
        sourceIdentity: 'sub|site',
      )!;
      r.markStageStart(req, t1, PlayStage.link);
      now += 300 * 1000;
      r.markStageEnd(req, t1, PlayStage.link);
      r.markStageStart(req, t1, PlayStage.init);
      now += 1200 * 1000;
      r.markStageEnd(req, t1, PlayStage.init, failed: true);
      r.endAttempt(
        req,
        t1,
        AttemptOutcome.failed,
        failure: DiagnoseFailure.initTimeout,
      );
      final t2 = r.beginAttempt(
        req,
        isRetry: true,
        isSwitched: true,
        lineIdentity: 'vod|sub|site|line2',
        sourceIdentity: 'sub|site',
      )!;
      now += 100 * 1000;
      r.markStageStart(req, t2, PlayStage.link);
      now += 400 * 1000;
      r.markStageEnd(req, t2, PlayStage.link);
      r.markStageStart(req, t2, PlayStage.init);
      now += 800 * 1000;
      r.markStageEnd(req, t2, PlayStage.init);
      r.endAttempt(req, t2, AttemptOutcome.success);
      r.freezeStartup(req);
      final startupFrozenMs = r.report(req)!.elapsedMs!;
      expect(startupFrozenMs, 2800);
      // 播放 5 秒后卡顿 2 秒，再播放中断。
      now += 5000 * 1000;
      r.markBufferingStart(req);
      now += 2000 * 1000;
      r.markBufferingEnd(req);
      r.notePlaybackFailure(req);
      final report = r.report(req)!;
      expect(report.outcome, RequestOutcome.success, reason: '起播结果仍为成功');
      expect(report.playbackInterruption, DiagnoseFailure.playbackError);
      expect(report.playbackObserved, isTrue);
      expect(report.elapsedMs, 2800, reason: '起播耗时不因观看与卡顿延长');
      expect(report.bufferingCount, 1);
      expect(report.bufferingTotalMs, 2000);
      expect(report.attempts.length, 2);
      expect(report.attempts[0].outcome, AttemptOutcome.failed);
      expect(report.attempts[0].failure, DiagnoseFailure.initTimeout);
      expect(report.attempts[1].outcome, AttemptOutcome.success);
      expect(report.suggestions, contains(AdviceCode.switchLine));
      final stats = r.recentStats();
      expect(stats.sampleCount, 2);
      expect(stats.requestSampleCount, 1);
      expect(stats.requestSuccessCount, 1);
      expect(stats.playbackInterruptedCount, 1);
      expect(stats.observedPlaybackSamples, 1);
      expect(stats.bufferingEvents, 1);
      expect(stats.bufferingTotalMs, 2000);
      expect(stats.byLine.length, 2);
    });

    testWidgets('A1 点播真实调用方：初始化→起播冻结→播放 5s→卡顿 2s→暂停/拖动过滤→退出归档一次', (
      tester,
    ) async {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(clock: () => now);
      final previousRecorder = PlayDiagnosisRecorder.instance;
      PlayDiagnosisRecorder.instance = recorder;
      addTearDown(() => PlayDiagnosisRecorder.instance = previousRecorder);

      final http = AppHttp();
      final source = _RuntimeSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
      );
      final app = await _app(source, http);
      final platform = _RuntimeVideoPlatform();
      final previousPlatform = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = platform;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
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
        duration: const Duration(milliseconds: 20),
      );
      await _pump(tester, 4);
      expect(platform.openedUris, ['https://example.invalid/A1.mp4']);
      now += 1500 * 1000; // 初始化耗时 1.5s
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);

      var report = recorder.reportForMember('default')!;
      expect(report.outcome, RequestOutcome.success);
      expect(report.startupFrozen, isTrue);
      expect(report.playing, isTrue);
      expect(report.playbackObserved, isFalse, reason: '仍在播放，不能宣称未发生');
      expect(report.elapsedMs, 1500);

      // 正常播放 5 秒 → 卡顿 2 秒 → 恢复。
      now += 5000 * 1000;
      platform.bufferingStart(0);
      await _pump(tester, 4);
      now += 2000 * 1000;
      platform.bufferingEnd(0);
      await _pump(tester, 4);
      // 暂停期间即使缓冲状态也不计入。
      platform.emitPlaying(0, false);
      await _pump(tester, 3);
      platform.bufferingStart(0);
      await _pump(tester, 2);
      now += 700 * 1000;
      platform.bufferingEnd(0);
      platform.emitPlaying(0, true);
      await _pump(tester, 3);

      report = recorder.reportForMember('default')!;
      expect(report.bufferingCount, 1);
      expect(report.bufferingTotalMs, 2000);
      expect(report.elapsedMs, 1500, reason: '起播耗时不因观看/卡顿延长');

      // 退出页面（dispose 只结算一次），归档后完整观测到缓冲与起播结果。
      now += 1000 * 1000;
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await _pump(tester, 3);
      report = recorder.reportForMember('default')!;
      expect(report.playbackObserved, isTrue);
      expect(report.bufferingCount, 1);
      expect(report.bufferingTotalMs, 2000);
      expect(report.elapsedMs, 1500);
      final stats = recorder.recentStats();
      expect(stats.requestSampleCount, 1, reason: '重复退出不重复计数');
      expect(stats.requestSuccessCount, 1);
      expect(stats.requestFailureCount, 0);
      expect(stats.playbackInterruptedCount, 0);
      expect(stats.bufferingEvents, 1);
      expect(stats.bufferingTotalMs, 2000);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('A1 点播真实调用方：起播成功后内核报错 → 起播成功 + 播放中断单独结算', (tester) async {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(clock: () => now);
      final previousRecorder = PlayDiagnosisRecorder.instance;
      PlayDiagnosisRecorder.instance = recorder;
      addTearDown(() => PlayDiagnosisRecorder.instance = previousRecorder);
      final http = AppHttp();
      final source = _RuntimeSource(
        http,
        (raw) async =>
            PlayResult(url: 'https://example.invalid/$raw.mp4', flag: 'A'),
      );
      final app = await _app(source, http);
      final platform = _RuntimeVideoPlatform();
      final previousPlatform = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = platform;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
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
        duration: const Duration(milliseconds: 20),
      );
      await _pump(tester, 4);
      now += 900 * 1000;
      platform.finishOpen(0);
      await _pump(tester, 8);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);
      // 内核报错（模拟播放中失败）。
      platform.emitError(0);
      await _pump(tester, 8);
      final report = recorder.reportForMember('default')!;
      expect(report.outcome, RequestOutcome.success);
      expect(report.playbackInterruption, DiagnoseFailure.playbackError);
      expect(report.elapsedMs, 900);
      final stats = recorder.recentStats();
      expect(stats.requestSuccessCount, 1);
      expect(stats.playbackInterruptedCount, 1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('A2 旧回调：旧线路取链挂起时自动换线到新尝试，旧回调成功/失败/超时都不改写新尝试', (tester) async {
      final previousPlatform = VideoPlayerPlatform.instance;
      addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final mode in ['success', 'error', 'pending']) {
        var now = 0;
        final recorder = PlayDiagnosisRecorder(clock: () => now);
        final previousRecorder = PlayDiagnosisRecorder.instance;
        PlayDiagnosisRecorder.instance = recorder;
        final http = AppHttp();
        final gates = <String, Completer<PlayResult>>{};
        final source = _RuntimeSource(http, (raw) {
          return (gates[raw] = Completer<PlayResult>()).future;
        });
        final app = await _app(source, http);
        await app.setPlayerSettings(
          app.playerSettings.copyWith(autoSwitchLine: true),
        );
        final platform = _RuntimeVideoPlatform();
        VideoPlayerPlatform.instance = platform;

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
          duration: const Duration(milliseconds: 20),
        );
        await _pump(tester, 6);
        expect(platform.openedUris, ['https://example.invalid/A1.mp4']);
        platform.finishOpen(0);
        await _pump(tester, 6);
        platform.emitPlaying(0, true);
        await _pump(tester, 3);

        // 切到下一集：A 线路取链挂起（新请求 R 的尝试 1）。
        _tapNext(tester);
        await _pump(tester, 6);
        expect(source.resolveRequests, contains('A2'));
        final a2Gate = gates['A2']!;
        final pendingReport = recorder.reportForMember('default')!;
        expect(pendingReport.outcome, RequestOutcome.inProgress);
        expect(pendingReport.attempts.length, 1);

        // 旧控制器内核报错 → 自动换线到 B 线路（同请求新尝试，序号前进）。
        // 时间推进 1000ms：若旧 A 尝试耗时被错误沿用到 B，B 起播耗时会多 1000ms。
        now += 1000 * 1000;
        platform.emitError(0);
        await _pump(tester, 10);
        await tester.pump(const Duration(seconds: 6));
        await _pump(tester, 20);
        expect(source.resolveRequests, contains('B1'));
        final b1Gate = gates['B1']!;
        final afterSwitch = recorder.reportForMember('default')!;
        expect(afterSwitch.attempts.length, 2, reason: mode);
        expect(afterSwitch.outcome, RequestOutcome.inProgress);

        // 旧线路 A2 的异步取链现在返回（成功 / 失败 / 超时后迟到）。
        now += 300 * 1000;
        final beforeOldReturn = recorder.reportForMember('default')!;
        final bLineRef = beforeOldReturn.attempts.last.safeLineRef;
        if (mode == 'success') {
          a2Gate.complete(
            const PlayResult(url: 'https://example.invalid/A2.mp4', flag: 'A'),
          );
        } else if (mode == 'error') {
          a2Gate.completeError(TimeoutException('stale resolve timeout'));
        }
        await _pump(tester, 8);
        // 旧回调不能创建额外控制器，也不能改写 B 尝试/时长/线路/缓冲/码率。
        expect(platform.openedUris, hasLength(1), reason: mode);
        var current = recorder.reportForMember('default')!;
        expect(current.requestId, afterSwitch.requestId, reason: mode);
        expect(current.attempts.length, 2, reason: mode);
        expect(current.outcome, RequestOutcome.inProgress, reason: mode);
        expect(current.elapsedMs, beforeOldReturn.elapsedMs, reason: mode);
        expect(current.attempts.last.safeLineRef, bLineRef, reason: mode);
        expect(current.bufferingCount, 0, reason: mode);
        expect(current.attempts.last.mediaBitrateBps, isNull, reason: mode);

        // 新尝试 B1 正常取链并起播。
        b1Gate.complete(
          const PlayResult(url: 'https://example.invalid/B1.mp4', flag: 'B'),
        );
        await _pump(tester, 8);
        expect(
          platform.openedUris.last,
          'https://example.invalid/B1.mp4',
          reason: mode,
        );
        now += 700 * 1000;
        platform.finishOpen(1);
        await _pump(tester, 8);
        platform.emitPlaying(1, true);
        await _pump(tester, 4);
        current = recorder.reportForMember('default')!;
        expect(current.outcome, RequestOutcome.success, reason: mode);
        expect(current.attempts.length, 2, reason: mode);
        expect(
          current.attempts.last.outcome,
          AttemptOutcome.success,
          reason: mode,
        );
        // B 尝试自分支起点 1000ms 到 2000ms，用时 1000ms；旧 A 的回返等待不影响。
        expect(current.attempts.last.startupMs, 1000, reason: mode);
        expect(current.attempts.last.safeLineRef, bLineRef, reason: mode);
        expect(current.elapsedMs, 2000, reason: '$mode 请求总耗时 1000+300+700');
        expect(current.bufferingCount, 0, reason: mode);

        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        await tester.pump(const Duration(seconds: 3));
        PlayDiagnosisRecorder.instance = previousRecorder;
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
