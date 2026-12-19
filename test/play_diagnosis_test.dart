import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/diagnostics/play_diagnosis.dart';

void main() {
  late int nowUs;
  int clock() => nowUs;
  void advance(int ms) => nowUs += ms * 1000;

  setUp(() => nowUs = 1000000);

  int startRequest(
    PlayDiagnosisRecorder r, {
    PlayKind kind = PlayKind.vod,
    PlayPlatform platform = PlayPlatform.windows,
    PlayKernel kernel = PlayKernel.fvpLibmdk,
    PlayStartKind startKind = PlayStartKind.cold,
    bool ephemeral = false,
    String memberKey = 'default',
  }) => r.beginRequest(
    kind: kind,
    platform: platform,
    kernel: kernel,
    startKind: startKind,
    ephemeral: ephemeral,
    memberKey: memberKey,
  );

  test('成功路径：分段耗时、首帧无法测量、吞吐与码率分列、脱敏预览', () {
    final r = PlayDiagnosisRecorder(clock: clock);
    const secretMarker = 'SECRET_TOKEN_9f3a?url=http://evil.example/x';
    final req = startRequest(r);
    advance(120);
    final tok = r.beginAttempt(req, lineRef: secretMarker)!;
    // 取链 800ms
    r.markStageStart(req, tok, PlayStage.link);
    advance(800);
    r.markStageEnd(req, tok, PlayStage.link);
    r.markStageUnknown(req, tok, PlayStage.resolve);
    // 中继 150ms
    r.markStageStart(req, tok, PlayStage.relay);
    advance(150);
    r.markStageEnd(req, tok, PlayStage.relay);
    r.setRelayThroughput(
      req,
      tok,
      ThroughputAvailability.unattributedSharedCounter,
    );
    r.setMediaBitrate(req, 8000000);
    // 初始化 1200ms
    r.markStageStart(req, tok, PlayStage.init);
    advance(1200);
    r.markStageEnd(req, tok, PlayStage.init);
    r.markFirstFrameUnavailable(req, tok);
    // 起播成功：冻结起播耗时，之后继续观测播放中缓冲与退出。
    r.endAttempt(req, tok, AttemptOutcome.success);
    r.freezeStartup(req);
    // 播放中缓冲一次 500ms
    r.markBufferingStart(req);
    advance(500);
    r.markBufferingEnd(req);
    advance(300);
    r.closePlayback(req);

    final report = r.report(req)!;
    expect(report.outcome, RequestOutcome.success);
    expect(report.failure, DiagnoseFailure.none);
    expect(report.elapsedMs, 2270, reason: '起播耗时不因观看 800ms 延长');
    expect(report.startupElapsedMs, 2270);
    expect(report.startupFrozen, isTrue);
    expect(report.playbackObserved, isTrue);
    expect(report.stages['link']!.durationMs, 800);
    expect(report.stages['resolve']!.state, StepState.unknown);
    expect(report.stages['init']!.durationMs, 1200);
    expect(report.firstFrameAvailability, FirstFrameAvailability.noRealEvent);
    expect(report.bufferingCount, 1);
    expect(report.bufferingTotalMs, 500);
    expect(
      report.attempts.single.throughput,
      ThroughputAvailability.unattributedSharedCounter,
    );
    expect(report.attempts.single.throughputBytesPerSecond, isNull);
    expect(report.attempts.single.mediaBitrateBps, 8000000);
    expect(report.recorded, isTrue);
    expect(report.suggestions, [AdviceCode.nonActionable]);

    // 脱敏预览：只含固定字段；合成敏感标记不出现，线路只留哈希匿名引用。
    final preview = r.buildPreview(report);
    expect(preview.contains(secretMarker), isFalse);
    expect(preview.contains('SECRET_TOKEN'), isFalse);
    expect(preview.contains('evil.example'), isFalse);
    expect(preview.contains('line-'), isTrue);
    final decoded = jsonDecode(preview) as Map<String, dynamic>;
    expect(decoded['schema'], 'play-diagnosis/v1');
    expect(
      decoded.keys.toSet().difference({
        'schema',
        'requestId',
        'kind',
        'platform',
        'kernel',
        'startKind',
        'ephemeral',
        'recorded',
        'outcome',
        'failure',
        'elapsedMs',
        'startupFrozen',
        'startupElapsedMs',
        'playbackObserved',
        'playbackInterruption',
        'playing',
        'suggestions',
        'stages',
        'attempts',
        'firstFrame',
        'bufferingCount',
        'bufferingTotalMs',
      }),
      isEmpty,
    );
    // 文本文案：未发生缓冲与「仅初始化完成」分开表达。
    expect(
      PlayDiagnosisText.throughput(report.attempts.single),
      contains('无法归属'),
    );
    expect(
      PlayDiagnosisText.mediaBitrate(report.attempts.single),
      contains('8000'),
    );
  });

  test('失败分类：登录失效 / 取链超时 / 解析失败 / 中继失败 / 格式错误 各有固定建议', () {
    final cases =
        <({DiagnoseFailure failure, PlayStage stage, AdviceCode advice})>[
          (
            failure: DiagnoseFailure.authExpired,
            stage: PlayStage.link,
            advice: AdviceCode.reloginAccount,
          ),
          (
            failure: DiagnoseFailure.linkTimeout,
            stage: PlayStage.link,
            advice: AdviceCode.retry,
          ),
          (
            failure: DiagnoseFailure.parseFailed,
            stage: PlayStage.resolve,
            advice: AdviceCode.switchLine,
          ),
          (
            failure: DiagnoseFailure.relayFailed,
            stage: PlayStage.relay,
            advice: AdviceCode.bypassRelay,
          ),
          (
            failure: DiagnoseFailure.formatError,
            stage: PlayStage.init,
            advice: AdviceCode.checkFormatOrMpv,
          ),
        ];
    for (final item in cases) {
      final r = PlayDiagnosisRecorder(clock: clock);
      final req = startRequest(r);
      final tok = r.beginAttempt(req, lineRef: 'line-$req')!;
      r.markStageStart(req, tok, item.stage);
      advance(700);
      r.markStageEnd(req, tok, item.stage, failed: true);
      r.endAttempt(req, tok, AttemptOutcome.failed, failure: item.failure);
      r.endRequest(req, outcome: RequestOutcome.failed, failure: item.failure);
      final report = r.report(req)!;
      expect(report.outcome, RequestOutcome.failed, reason: item.failure.name);
      expect(report.failure, item.failure);
      expect(report.stuckStage, item.stage, reason: item.failure.name);
      expect(report.stuckElapsedMs, isNotNull);
      expect(report.suggestions, contains(item.advice));
      expect(
        report.suggestions.map(PlayDiagnosisText.advice).join('；'),
        isNotEmpty,
      );
    }
    expect(
      PlayDiagnosisRecorder.classifyFailure(
        kind: 'link',
        message: '未登录或 Cookie 失效',
      ),
      DiagnoseFailure.authExpired,
    );
    expect(
      PlayDiagnosisRecorder.classifyFailure(
        kind: 'link',
        message: 'timeout',
        timedOut: true,
      ),
      DiagnoseFailure.linkTimeout,
    );
    expect(
      PlayDiagnosisRecorder.classifyFailure(kind: 'parse', message: 'x'),
      DiagnoseFailure.parseFailed,
    );
    expect(
      PlayDiagnosisRecorder.classifyFailure(kind: 'relay', message: 'x'),
      DiagnoseFailure.relayFailed,
    );
    expect(
      PlayDiagnosisRecorder.classifyFailure(
        kind: 'init',
        message: 'invalid or unsupported media',
      ),
      DiagnoseFailure.formatError,
    );
  });

  test('先失败后换线成功：一次成功请求 + 两次线路尝试，统计准确', () {
    final r = PlayDiagnosisRecorder(clock: clock, maxRecentAttempts: 5);
    final req = startRequest(r);
    final a1 = r.beginAttempt(req, lineRef: 'site|line-a|0')!;
    r.markStageStart(req, a1, PlayStage.link);
    advance(500);
    r.markStageEnd(req, a1, PlayStage.link);
    r.markStageStart(req, a1, PlayStage.init);
    advance(1000);
    r.markStageEnd(req, a1, PlayStage.init, failed: true);
    r.endAttempt(
      req,
      a1,
      AttemptOutcome.failed,
      failure: DiagnoseFailure.initTimeout,
    );
    final a2 = r.beginAttempt(
      req,
      isRetry: true,
      isSwitched: true,
      lineRef: 'site|line-b|0',
    )!;
    advance(100);
    r.markStageStart(req, a2, PlayStage.link);
    advance(300);
    r.markStageEnd(req, a2, PlayStage.link);
    r.markStageStart(req, a2, PlayStage.init);
    advance(600);
    r.markStageEnd(req, a2, PlayStage.init);
    r.markFirstFrameUnavailable(req, a2);
    r.endAttempt(req, a2, AttemptOutcome.success);
    r.endRequest(req, outcome: RequestOutcome.success);

    final report = r.report(req)!;
    expect(report.outcome, RequestOutcome.success);
    expect(report.attempts.length, 2);
    expect(report.attempts[0].outcome, AttemptOutcome.failed);
    expect(report.attempts[0].failure, DiagnoseFailure.initTimeout);
    expect(report.attempts[0].isSwitched, isFalse);
    expect(report.attempts[1].outcome, AttemptOutcome.success);
    expect(report.attempts[1].isSwitched, isTrue);
    expect(report.attempts[1].isRetry, isTrue);
    expect(
      report.attempts[0].safeLineRef,
      isNot(report.attempts[1].safeLineRef),
    );
    final stats = r.recentStats();
    expect(stats.sampleCount, 2);
    expect(stats.successCount, 1);
    expect(stats.failureCount, 1);
    expect(stats.successRate, 0.5);
    expect(stats.scopeLabel, '当前窗口本次运行');
  });

  test('取消排除成功率分母；无样本无法测量', () {
    final r = PlayDiagnosisRecorder(clock: clock);
    final empty = r.recentStats();
    expect(empty.sampleCount, 0);
    expect(empty.successRate, isNull);
    final req = startRequest(r);
    final tok = r.beginAttempt(req, lineRef: 'line-x')!;
    r.markStageStart(req, tok, PlayStage.link);
    advance(200);
    r.endRequest(req, outcome: RequestOutcome.cancelled);
    final report = r.report(req)!;
    expect(report.outcome, RequestOutcome.cancelled);
    expect(report.failure, DiagnoseFailure.cancelled);
    expect(report.suggestions, [AdviceCode.nonActionable]);
    final stats = r.recentStats();
    expect(stats.sampleCount, 1);
    expect(stats.cancelledCount, 1);
    expect(stats.denominator, 0);
    expect(stats.successRate, isNull);
  });

  test('暂停 / 拖动 / 起播等待 / 退出不计播放中缓冲；重复回调只生效一次', () {
    final r = PlayDiagnosisRecorder(clock: clock);
    final req = startRequest(r);
    final tok = r.beginAttempt(req, lineRef: 'line-a')!;
    // 起播等待阶段（未初始化）：不计
    r.markBufferingStart(req);
    advance(100);
    r.markBufferingEnd(req);
    r.markStageStart(req, tok, PlayStage.init);
    advance(100);
    r.markStageEnd(req, tok, PlayStage.init);
    r.markFirstFrameUnavailable(req, tok);
    r.endAttempt(req, tok, AttemptOutcome.success);
    r.freezeStartup(req);
    // 暂停 / 拖动 / 退出：不计
    r.markBufferingStart(req, userPaused: true);
    r.markBufferingStart(req, seeking: true);
    r.markBufferingStart(req, exiting: true);
    r.markBufferingStart(req, started: false);
    advance(100);
    r.markBufferingEnd(req);
    var report = r.report(req)!;
    expect(report.bufferingCount, 0);
    expect(report.bufferingTotalMs, 0);
    // 真正播放中卡顿一次
    r.markBufferingStart(req);
    advance(400);
    r.markBufferingEnd(req);
    // 重复结束尝试 / 迟到回调不能改写结果
    r.endAttempt(
      req,
      tok,
      AttemptOutcome.failed,
      failure: DiagnoseFailure.initFailed,
    );
    r.markStageStart(req, tok, PlayStage.link);
    r.endRequest(req, outcome: RequestOutcome.success);
    r.endRequest(req, outcome: RequestOutcome.failed);
    report = r.report(req)!;
    expect(report.outcome, RequestOutcome.success);
    expect(report.bufferingCount, 1);
    expect(report.bufferingTotalMs, 400);
    expect(report.attempts.single.outcome, AttemptOutcome.success);
    expect(r.recentStats().sampleCount, 1);

    // 新请求开始后，旧请求句柄的迟到回调不能修改新结果。
    final req2 = startRequest(r, startKind: PlayStartKind.warm);
    final tok2 = r.beginAttempt(req2, lineRef: 'line-b')!;
    r.markAttemptOld(r, req, tok, req2, tok2);
    r.endAttempt(
      req,
      tok,
      AttemptOutcome.failed,
      failure: DiagnoseFailure.linkTimeout,
    );
    r.markBufferingStart(req);
    r.endRequest(req, outcome: RequestOutcome.success);
    final report2 = r.report(req2)!;
    expect(report2.outcome, RequestOutcome.inProgress);
    expect(report2.attempts.single.outcome, AttemptOutcome.inProgress);
    expect(report2.bufferingCount, 0);
    expect(r.report(req)!.outcome, RequestOutcome.success);
  });

  test('无痕 / 临时会话只即时提示：不进近期统计、不生成可复制报告', () {
    final r = PlayDiagnosisRecorder(clock: clock);
    final req = startRequest(r, ephemeral: true);
    final tok = r.beginAttempt(req, lineRef: 'secret-line')!;
    r.markStageStart(req, tok, PlayStage.link);
    advance(100);
    r.markStageEnd(req, tok, PlayStage.link);
    r.endAttempt(req, tok, AttemptOutcome.success);
    r.endRequest(req, outcome: RequestOutcome.success);
    expect(r.recentStats().sampleCount, 0);
    expect(r.recentAttempts(), isEmpty);
    final report = r.report(req)!;
    expect(report.ephemeral, isTrue);
    expect(report.recorded, isFalse);
    final preview = r.buildPreview(report);
    final decoded = jsonDecode(preview) as Map<String, dynamic>;
    expect(decoded['ephemeral'], isTrue);
    expect(decoded['recorded'], isFalse);
    expect(decoded.containsKey('attempts'), isFalse);
    expect(preview.contains('secret-line'), isFalse);
    expect(preview.contains('line-'), isFalse);
  });

  test('近期统计按成员隔离、容量有限、可清空、分组保留未知', () {
    final r = PlayDiagnosisRecorder(clock: clock, maxRecentAttempts: 3);
    void record(
      String member, {
      PlayKind kind = PlayKind.vod,
      PlayPlatform platform = PlayPlatform.windows,
      PlayKernel kernel = PlayKernel.fvpLibmdk,
      PlayStartKind startKind = PlayStartKind.cold,
      bool success = true,
    }) {
      final req = startRequest(
        r,
        kind: kind,
        platform: platform,
        kernel: kernel,
        startKind: startKind,
        memberKey: member,
      );
      final tok = r.beginAttempt(req, lineRef: 'x')!;
      advance(100);
      r.endAttempt(
        req,
        tok,
        success ? AttemptOutcome.success : AttemptOutcome.failed,
        failure: success ? DiagnoseFailure.none : DiagnoseFailure.linkFailed,
      );
      r.endRequest(
        req,
        outcome: success ? RequestOutcome.success : RequestOutcome.failed,
        failure: success ? DiagnoseFailure.none : DiagnoseFailure.linkFailed,
      );
    }

    record('a', success: true);
    record(
      'a',
      kind: PlayKind.live,
      platform: PlayPlatform.android,
      kernel: PlayKernel.unknown,
      startKind: PlayStartKind.unknown,
      success: false,
    );
    record('a', startKind: PlayStartKind.warm, success: true);
    record(
      'a',
      platform: PlayPlatform.unknown,
      kernel: PlayKernel.exoPlayer,
      success: true,
    );
    record('b', success: false);

    final a = r.recentStats(memberKey: 'a');
    expect(a.sampleCount, 3, reason: '容量上限 3 截断最旧');
    expect(a.capacity, 3);
    expect(a.successCount, 2);
    expect(a.failureCount, 1);
    expect(a.byKind['vod']!.samples, 2);
    expect(a.byKind['live']!.samples, 1);
    expect(a.byPlatform['android']!.failed, 1);
    expect(a.byPlatform['unknown']!.success, 1);
    expect(a.byKernel['unknown']!.samples, 1);
    expect(a.byStartKind['unknown']!.samples, 1);
    expect(a.byStartKind['warm']!.success, 1);
    final b = r.recentStats(memberKey: 'b');
    expect(b.sampleCount, 1);
    expect(b.failureCount, 1);

    r.clear(memberKey: 'a');
    expect(r.recentStats(memberKey: 'a').sampleCount, 0);
    expect(r.recentStats(memberKey: 'b').sampleCount, 1);
    r.clear();
    expect(r.recentStats(memberKey: 'b').sampleCount, 0);
  });
}

extension on PlayDiagnosisRecorder {
  void markAttemptOld(
    PlayDiagnosisRecorder r,
    int oldReq,
    PlayAttemptToken oldTok,
    int newReq,
    PlayAttemptToken newTok,
  ) {
    // 延迟回调只持有旧句柄，不应影响新请求。
    r.endRequest(oldReq, outcome: RequestOutcome.success);
  }
}
