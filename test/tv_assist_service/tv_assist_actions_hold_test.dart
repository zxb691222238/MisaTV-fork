// MISA-06-01 B：动作参数、权限复核、处理器结果、长按上限与排队限流测试。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';

import 'test_support.dart';

void main() {
  group('动作参数校验与权限复核', () {
    test('未知动作、多余字段、参数不匹配与协议错误均不执行', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final invoked = <TvAssistActionCommand>[];
      service.setActionHandler((command) async {
        invoked.add(command);
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      final sid = a.sessionId;

      final unknown = await client.action(
        a.token,
        actionBody('u-1', 'selfDestruct', sessionId: sid),
      );
      expect(unknown.map['ok'], isFalse);
      expect(unknown.map['reason'], 'unknownAction');
      expect(unknown.map['message'], '未知动作，未执行');
      expect(service.metrics.actionsUnknown, 1);

      final extraField = await client.action(a.token, <String, dynamic>{
        ...actionBody('u-2', 'pause', sessionId: sid),
        'foo': 'bar',
      });
      expect(extraField.map['reason'], 'invalidParams');
      expect(extraField.map['message'], '请求包含未约定的字段');

      final noId = await client.action(
        a.token,
        actionBody('', 'pause', sessionId: sid),
      );
      expect(noId.map['reason'], 'invalidParams');
      expect(noId.map['message'], '缺少请求 ID 或长度超限');

      final longId = await client.action(
        a.token,
        actionBody('r' * 129, 'pause', sessionId: sid),
      );
      expect(longId.map['reason'], 'invalidParams');

      final badProto = await client.action(
        a.token,
        actionBody('u-3', 'pause', sessionId: sid, protocolVersion: '1'),
      );
      expect(badProto.map['reason'], 'unsupported');
      expect(badProto.map['message'], '协议版本不受支持');

      final badSession = await client.action(
        a.token,
        actionBody('u-4', 'pause', sessionId: 'sess-other'),
      );
      expect(badSession.map['reason'], 'unauthorized');
      expect(badSession.map['message'], '会话不匹配');

      final badParamsType = await client.send(
        'POST',
        '/assist/action',
        headers: <String, String>{'x-misa-session': a.token},
        jsonBody: <String, dynamic>{
          'protocolVersion': kTvAssistProtocolVersion,
          'requestId': 'u-5',
          'sessionId': sid,
          'action': 'pause',
          'params': <dynamic>[1, 2],
          'clientTimeMs': 0,
        },
      );
      expect(badParamsType.map['reason'], 'invalidParams');
      expect(badParamsType.map['message'], '参数格式无效');

      final noParamsAction = await client.action(
        a.token,
        actionBody('u-6', 'pause', params: {'x': 1}, sessionId: sid),
      );
      expect(noParamsAction.map['reason'], 'invalidParams');
      expect(noParamsAction.map['message'], '该动作不接受参数');

      // 搜索词边界。
      final emptyQuery = await client.action(
        a.token,
        actionBody('s-1', 'search', params: {'query': '   '}, sessionId: sid),
      );
      expect(emptyQuery.map['reason'], 'invalidParams');
      final longQuery = await client.action(
        a.token,
        actionBody(
          's-2',
          'search',
          params: {'query': '字' * 81},
          sessionId: sid,
        ),
      );
      expect(longQuery.map['reason'], 'invalidParams');
      final controlQuery = await client.action(
        a.token,
        actionBody(
          's-3',
          'search',
          params: {'query': 'abc\u0007def'},
          sessionId: sid,
        ),
      );
      expect(controlQuery.map['reason'], 'invalidParams');
      final extraQuery = await client.action(
        a.token,
        actionBody(
          's-4',
          'search',
          params: {'query': '三体', 'page': 1},
          sessionId: sid,
        ),
      );
      expect(extraQuery.map['reason'], 'invalidParams');
      expect(extraQuery.map['message'], '搜索动作包含未约定的参数');
      final nonStringQuery = await client.action(
        a.token,
        actionBody('s-5', 'search', params: {'query': 42}, sessionId: sid),
      );
      expect(nonStringQuery.map['reason'], 'invalidParams');

      // 导入候选：仅 http/https，拒绝账号/口令/令牌等敏感参数。
      final ftp = await client.action(
        a.token,
        actionBody(
          'i-1',
          'submitImport',
          params: {'url': 'ftp://example.com/list.m3u'},
          sessionId: sid,
        ),
      );
      expect(ftp.map['reason'], 'invalidParams');
      expect(ftp.map['message'], '仅支持 http/https 订阅地址');
      final userInfo = await client.action(
        a.token,
        actionBody(
          'i-2',
          'submitImport',
          params: {'url': 'https://user:pass@example.com/list.m3u'},
          sessionId: sid,
        ),
      );
      expect(userInfo.map['reason'], 'invalidParams');
      expect(userInfo.map['message'], contains('弱保护传输'));
      final tokenQuery = await client.action(
        a.token,
        actionBody(
          'i-3',
          'submitImport',
          params: {'url': 'https://example.com/list.m3u?token=abc'},
          sessionId: sid,
        ),
      );
      expect(tokenQuery.map['reason'], 'invalidParams');
      expect(tokenQuery.map['message'], contains('弱保护传输'));
      final apiKey = await client.action(
        a.token,
        actionBody(
          'i-4',
          'submitImport',
          params: {'url': 'https://example.com/list.m3u?API_KEY=abc'},
          sessionId: sid,
        ),
      );
      expect(apiKey.map['reason'], 'invalidParams');
      final fragmentToken = await client.action(
        a.token,
        actionBody(
          'i-5',
          'submitImport',
          params: {'url': 'https://example.com/list.m3u#access_token=abc'},
          sessionId: sid,
        ),
      );
      expect(fragmentToken.map['reason'], 'invalidParams');
      final longUrl = await client.action(
        a.token,
        actionBody(
          'i-6',
          'submitImport',
          params: {'url': 'https://example.com/${'a' * 2049}'},
          sessionId: sid,
        ),
      );
      expect(longUrl.map['reason'], 'invalidParams');
      final longNote = await client.action(
        a.token,
        actionBody(
          'i-7',
          'submitImport',
          params: {'url': 'https://example.com/list.m3u', 'note': 'n' * 201},
          sessionId: sid,
        ),
      );
      expect(longNote.map['reason'], 'invalidParams');
      final extraImport = await client.action(
        a.token,
        actionBody(
          'i-8',
          'submitImport',
          params: {'url': 'https://example.com/list.m3u', 'extra': true},
          sessionId: sid,
        ),
      );
      expect(extraImport.map['reason'], 'invalidParams');

      expect(invoked, isEmpty);
      expect(service.metrics.actionsExecuted, 0);
      expect(service.metrics.actionsAccepted, 0);
      expect(service.metrics.actionsUnknown, 1);
      expect(service.metrics.actionsInvalid, greaterThanOrEqualTo(10));

      // 合法搜索与合法导入候选。
      final search = await client.action(
        a.token,
        actionBody(
          's-ok',
          'search',
          params: {'query': '  三体  '},
          sessionId: sid,
        ),
      );
      expect(search.map['ok'], isTrue, reason: search.body);
      expect(search.map['result'], 'executed');
      expect(invoked, hasLength(1));
      expect(invoked.last.action, TvAssistAction.search);
      expect(invoked.last.query, '三体');
      expect(
        () => invoked.last.params['query'] = 'changed',
        throwsUnsupportedError,
      );

      final importOk = await client.action(
        a.token,
        actionBody(
          'i-ok',
          'submitImport',
          params: {'url': 'https://example.com/list.m3u', 'note': '候选'},
          sessionId: sid,
        ),
      );
      expect(importOk.map['ok'], isTrue, reason: importOk.body);
      expect(importOk.map['result'], 'accepted');
      expect(importOk.map['message'], '已交给电视预览');
      expect(invoked, hasLength(2));
      expect(invoked.last.action, TvAssistAction.submitImport);
      expect(service.metrics.actionsAccepted, 1);
      expect(service.metrics.actionsExecuted, 1);
    });

    test('本地确认不可穿透；档案权限与目标页面复核；处理器结果映射', () async {
      final clock = FakeClock();
      var localConfirm = false;
      final disallowed = <TvAssistAction>{};
      final unavailable = <TvAssistAction>{};
      final service = await startAssist(
        clock: clock,
        localConfirmRequiredProvider: () => localConfirm,
        allowsActionProvider: (action) => !disallowed.contains(action),
        targetAvailableProvider: (action) => !unavailable.contains(action),
      );
      final client = PhoneClient(service.port);
      final invoked = <TvAssistActionCommand>[];
      var mode = 'done';
      service.setActionHandler((command) async {
        invoked.add(command);
        switch (mode) {
          case 'busy':
            return TvAssistActionOutcome.reject(
              reason: TvAssistRejectReason.busy,
              message: '正在缓冲',
              retryable: true,
            );
          case 'noneReason':
            return TvAssistActionOutcome.reject(
              reason: TvAssistRejectReason.none,
              message: '电视未响应',
            );
          case 'throw':
            throw StateError('boom');
          default:
            return TvAssistActionOutcome.done(message: '完成');
        }
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      final sid = a.sessionId;

      // 电视出现需要本机确认的对话框时，手机 confirm 不能代按。
      localConfirm = true;
      final blocked = await client.action(
        a.token,
        actionBody('c-1', 'confirm', sessionId: sid),
      );
      expect(blocked.map['ok'], isFalse);
      expect(blocked.map['reason'], 'targetUnavailable');
      expect(blocked.map['message'], '该确认需在电视上操作，手机不能代为确认');
      expect(invoked, isEmpty);
      expect(service.metrics.actionsLocalConfirmBlocked, 1);

      // 普通返回键不受影响。
      final back = await client.action(
        a.token,
        actionBody('b-1', 'back', sessionId: sid),
      );
      expect(back.map['ok'], isTrue, reason: back.body);
      expect(back.map['result'], 'executed');
      expect(back.map['message'], '完成');
      expect(invoked.map((c) => c.action), [TvAssistAction.back]);

      localConfirm = false;
      final confirmed = await client.action(
        a.token,
        actionBody('c-2', 'confirm', sessionId: sid),
      );
      expect(confirmed.map['ok'], isTrue, reason: confirmed.body);
      expect(invoked.last.action, TvAssistAction.confirm);

      // 锁定/儿童档案等不允许的动作。
      disallowed.add(TvAssistAction.pause);
      final denied = await client.action(
        a.token,
        actionBody('p-1', 'pause', sessionId: sid),
      );
      expect(denied.map['ok'], isFalse);
      expect(denied.map['reason'], 'unauthorized');
      expect(denied.map['message'], '当前档案或页面不允许该操作');
      expect(invoked.where((c) => c.action == TvAssistAction.pause), isEmpty);

      // 目标页面不可用。
      unavailable.add(TvAssistAction.nextEpisode);
      final noTarget = await client.action(
        a.token,
        actionBody('n-1', 'nextEpisode', sessionId: sid),
      );
      expect(noTarget.map['ok'], isFalse);
      expect(noTarget.map['reason'], 'targetUnavailable');
      expect(noTarget.map['retryable'], isTrue);
      expect(noTarget.map['message'], '当前页面不可用，操作未执行');
      expect(service.metrics.actionsTargetUnavailable, 1);
      expect(
        invoked.where((c) => c.action == TvAssistAction.nextEpisode),
        isEmpty,
      );

      // 处理器返回拒绝/默认原因/异常。
      mode = 'busy';
      final busy = await client.action(
        a.token,
        actionBody('r-1', 'volumeUp', sessionId: sid),
      );
      expect(busy.map['ok'], isFalse);
      expect(busy.map['reason'], 'busy');
      expect(busy.map['retryable'], isTrue);
      expect(busy.map['message'], '正在缓冲');
      expect(service.metrics.actionsBusy, 1);

      mode = 'noneReason';
      final noneReason = await client.action(
        a.token,
        actionBody('r-2', 'volumeDown', sessionId: sid),
      );
      expect(noneReason.map['reason'], 'targetUnavailable');
      expect(noneReason.map['message'], '电视未响应');

      mode = 'throw';
      final thrown = await client.action(
        a.token,
        actionBody('r-3', 'previousEpisode', sessionId: sid),
      );
      expect(thrown.map['ok'], isFalse);
      expect(thrown.map['reason'], 'internal');
      expect(thrown.map['retryable'], isTrue);
      expect(thrown.map['message'], '电视处理失败');
    });

    test('处理器缺失与响应超时给出可重试拒绝', () async {
      final clock = FakeClock();
      final noHandler = await startAssist(clock: clock);
      final client = PhoneClient(noHandler.port);
      addServiceTearDown(noHandler, [client]);
      final a = await pairAndApprove(noHandler, client);
      final unsupported = await client.action(
        a.token,
        actionBody('nh-1', 'pause', sessionId: a.sessionId),
      );
      expect(unsupported.map['ok'], isFalse);
      expect(unsupported.map['reason'], 'unsupported');
      expect(unsupported.map['message'], '电视尚未接入操作处理');

      final timeoutService = await startAssist(
        clock: FakeClock(),
        limits: looseLimits(maxActionTimeout: const Duration(milliseconds: 80)),
      );
      final client2 = PhoneClient(timeoutService.port);
      final gate = Completer<void>();
      timeoutService.setActionHandler((command) async {
        await gate.future;
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(timeoutService, [client2]);
      final b = await pairAndApprove(timeoutService, client2);
      final timedOut = await client2.action(
        b.token,
        actionBody('to-1', 'pause', sessionId: b.sessionId),
      );
      expect(timedOut.map['ok'], isFalse);
      expect(timedOut.map['reason'], 'internal');
      expect(timedOut.map['retryable'], isTrue);
      expect(timedOut.map['message'], '电视响应超时，请重试');
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });

    test('进程内提交接口同样校验会话与协议', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final invoked = <String>[];
      service.setActionHandler((command) async {
        invoked.add(command.requestId);
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final before = await service.submitFromPhone(
        TvAssistRequest(
          requestId: 'p-0',
          sessionId: 'sess-x',
          action: TvAssistAction.pause,
        ),
      );
      expect(before.ok, isFalse);
      expect(before.reason, TvAssistRejectReason.unauthorized);

      final a = await pairAndApprove(service, client);
      final noSessionId = await service.submitFromPhone(
        TvAssistRequest(requestId: 'p-1', action: TvAssistAction.pause),
      );
      expect(noSessionId.reason, TvAssistRejectReason.unauthorized);
      final wrongSession = await service.submitFromPhone(
        TvAssistRequest(
          requestId: 'p-2',
          sessionId: 'sess-other',
          action: TvAssistAction.pause,
        ),
      );
      expect(wrongSession.reason, TvAssistRejectReason.unauthorized);
      final badProto = await service.submitFromPhone(
        TvAssistRequest(
          requestId: 'p-3',
          sessionId: a.sessionId,
          protocolVersion: '1',
          action: TvAssistAction.pause,
        ),
      );
      expect(badProto.reason, TvAssistRejectReason.unsupported);

      final ok = await service.submitFromPhone(
        TvAssistRequest(
          requestId: 'p-4',
          sessionId: a.sessionId,
          action: TvAssistAction.search,
          params: const {'query': '三体'},
        ),
      );
      expect(ok.ok, isTrue);
      expect(ok.result, 'executed');
      final dup = await service.submitFromPhone(
        TvAssistRequest(
          requestId: 'p-4',
          sessionId: a.sessionId,
          action: TvAssistAction.search,
          params: const {'query': '三体'},
        ),
      );
      expect(dup.ok, isTrue);
      expect(dup.payload['duplicate'], isTrue);
      expect(invoked, ['p-4']);
    });

    test('每秒动作频率限制与排队上限', () async {
      final clock = FakeClock();
      final service = await startAssist(
        clock: clock,
        limits: looseLimits(maxActionsPerSecond: 2),
      );
      final client = PhoneClient(service.port);
      var calls = 0;
      service.setActionHandler((_) async {
        calls++;
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      final r1 = await client.action(
        a.token,
        actionBody('rate-1', 'volumeUp', sessionId: a.sessionId),
      );
      final r2 = await client.action(
        a.token,
        actionBody('rate-2', 'volumeUp', sessionId: a.sessionId),
      );
      final r3 = await client.action(
        a.token,
        actionBody('rate-3', 'volumeUp', sessionId: a.sessionId),
      );
      expect(r1.map['ok'], isTrue);
      expect(r2.map['ok'], isTrue);
      expect(r3.map['ok'], isFalse);
      expect(r3.map['reason'], 'busy');
      expect(r3.map['retryable'], isTrue);
      expect(r3.map['message'], '操作过于频繁，请稍后重试');
      expect(calls, 2);
      expect(service.metrics.actionsBusy, 1);
      clock.advance(const Duration(milliseconds: 1100));
      final r4 = await client.action(
        a.token,
        actionBody('rate-4', 'volumeUp', sessionId: a.sessionId),
      );
      expect(r4.map['ok'], isTrue, reason: r4.body);
      expect(calls, 3);

      // 排队上限：处理中 1 条 + 排队 1 条后，再来请求返回可重试 busy。
      final queueService = await startAssist(
        clock: FakeClock(),
        limits: looseLimits(maxQueueDepth: 2),
      );
      final client2 = PhoneClient(queueService.port);
      final gate = Completer<void>();
      final invoked = <String>[];
      queueService.setActionHandler((command) async {
        invoked.add(command.requestId);
        if (command.requestId == 'q-slow') await gate.future;
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(queueService, [client2]);
      final b = await pairAndApprove(queueService, client2);
      final slow = client2.action(
        b.token,
        actionBody('q-slow', 'pause', sessionId: b.sessionId),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final second = client2.action(
        b.token,
        actionBody('q-2', 'back', sessionId: b.sessionId),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final third = await client2.action(
        b.token,
        actionBody('q-3', 'back', sessionId: b.sessionId),
      );
      expect(third.map['ok'], isFalse);
      expect(third.map['reason'], 'busy');
      expect(third.map['retryable'], isTrue);
      expect(third.map['message'], '操作排队已满，请稍后重试');
      gate.complete();
      final slowResult = await slow;
      final secondResult = await second;
      expect(slowResult.map['ok'], isTrue);
      expect(secondResult.map['ok'], isTrue);
      expect(invoked, ['q-slow', 'q-2']);
    });
  });

  group('长按方向', () {
    test('序列、间隔与次数上限；松开/过期/断开后停止', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final directions = <TvAssistActionCommand>[];
      service.setActionHandler((command) async {
        if (command.action == TvAssistAction.direction) {
          directions.add(command);
        }
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      final sid = a.sessionId;

      Future<ApiResult> press(
        String requestId, {
        required String direction,
        String? holdId,
        int? seq,
      }) => client.action(
        a.token,
        actionBody(
          requestId,
          'direction',
          params: <String, dynamic>{
            'direction': direction,
            'holdId': ?holdId,
            'seq': ?seq,
          },
          sessionId: sid,
        ),
      );

      final start = await press('d-0', direction: 'down', holdId: 'h1', seq: 0);
      expect(start.map['ok'], isTrue, reason: start.body);
      expect(directions, hasLength(1));

      // 间隔不足。
      final tooFast = await press(
        'd-fast',
        direction: 'down',
        holdId: 'h1',
        seq: 1,
      );
      expect(tooFast.map['ok'], isFalse);
      expect(tooFast.map['reason'], 'busy');
      expect(tooFast.map['retryable'], isTrue);
      expect(tooFast.map['message'], '操作过快，请稍后重试');
      expect(directions, hasLength(1));

      // 序号不连续。
      clock.advance(const Duration(milliseconds: 50));
      final gap = await press('d-gap', direction: 'down', holdId: 'h1', seq: 5);
      expect(gap.map['reason'], 'invalidParams');
      expect(gap.map['message'], '长按序列不连续');
      expect(directions, hasLength(1));

      // 方向改变/未开始的长按视为已松开。
      final wrongDirection = await press(
        'd-wrong',
        direction: 'up',
        holdId: 'h1',
        seq: 1,
      );
      expect(wrongDirection.map['reason'], 'busy');
      expect(wrongDirection.map['message'], '长按已结束，请松开后重试');
      final unknownHold = await press(
        'd-unknown',
        direction: 'down',
        holdId: 'h-unknown',
        seq: 1,
      );
      expect(unknownHold.map['reason'], 'busy');
      expect(unknownHold.map['message'], '长按已结束，请松开后重试');

      // 参数边界。
      final negSeq = await press(
        'd-neg',
        direction: 'down',
        holdId: 'h1',
        seq: -1,
      );
      expect(negSeq.map['reason'], 'invalidParams');
      expect(negSeq.map['message'], '长按序号无效');
      final overSeq = await press(
        'd-over',
        direction: 'down',
        holdId: 'h1',
        seq: 16,
      );
      expect(overSeq.map['reason'], 'invalidParams');
      final seqNoHold = await press('d-nohold', direction: 'down', seq: 2);
      expect(seqNoHold.map['reason'], 'invalidParams');
      expect(seqNoHold.map['message'], '长按序号缺少长按标识');
      final badHold = await press(
        'd-badhold',
        direction: 'down',
        holdId: 'bad hold!',
        seq: 0,
      );
      expect(badHold.map['reason'], 'invalidParams');
      expect(badHold.map['message'], '长按标识无效');
      final badDirection = await press('d-baddir', direction: 'diagonal');
      expect(badDirection.map['reason'], 'invalidParams');
      expect(badDirection.map['message'], '方向参数无效');

      // 正常长按到上限：seq 0..14 共 15 次执行，seq 15 被上限拒绝。
      clock.advance(const Duration(milliseconds: 50));
      final second = await press(
        'd-1',
        direction: 'down',
        holdId: 'h1',
        seq: 1,
      );
      expect(second.map['ok'], isTrue, reason: second.body);
      for (var seq = 2; seq <= 14; seq++) {
        clock.advance(const Duration(milliseconds: 50));
        final r = await press(
          'd-$seq',
          direction: 'down',
          holdId: 'h1',
          seq: seq,
        );
        expect(r.map['ok'], isTrue, reason: 'seq=$seq ${r.body}');
      }
      expect(directions, hasLength(15));
      clock.advance(const Duration(milliseconds: 50));
      final limited = await press(
        'd-15',
        direction: 'down',
        holdId: 'h1',
        seq: 15,
      );
      expect(limited.map['ok'], isFalse);
      expect(limited.map['reason'], 'busy');
      expect(limited.map['retryable'], isFalse);
      expect(limited.map['message'], '长按次数已达上限，请松开后重试');
      expect(directions, hasLength(15));
      expect(service.metrics.actionsRepeatLimited, 1);

      // 长按状态超时清理后，后续 seq 被视为已松开。
      final h2Start = await press(
        'h2-0',
        direction: 'right',
        holdId: 'h2',
        seq: 0,
      );
      expect(h2Start.map['ok'], isTrue);
      clock.advance(const Duration(seconds: 7));
      final h2After = await press(
        'h2-1',
        direction: 'right',
        holdId: 'h2',
        seq: 1,
      );
      expect(h2After.map['reason'], 'busy');
      expect(h2After.map['message'], '长按已结束，请松开后重试');

      // 无 holdId 的普通方向点击不受长按限制。
      for (var i = 0; i < 3; i++) {
        clock.advance(const Duration(milliseconds: 60));
        final tap = await press('tap-$i', direction: 'up');
        expect(tap.map['ok'], isTrue, reason: tap.body);
      }

      // 订阅变化清除长按状态但保留连接。
      final h3Start = await press(
        'h3-0',
        direction: 'left',
        holdId: 'h3',
        seq: 0,
      );
      expect(h3Start.map['ok'], isTrue);
      service.notifyContextChanged(subscriptionChanged: true);
      clock.advance(const Duration(milliseconds: 50));
      final beforeCount = directions.length;
      final h3After = await press(
        'h3-1',
        direction: 'left',
        holdId: 'h3',
        seq: 1,
      );
      expect(h3After.map['reason'], 'busy');
      expect(h3After.map['message'], '长按已结束，请松开后重试');
      expect(directions.length, beforeCount);

      // 断开/上下文结束时旧令牌失效，长按不会再续跑。
      final h4Start = await press(
        'h4-0',
        direction: 'up',
        holdId: 'h4',
        seq: 0,
      );
      expect(h4Start.map['ok'], isTrue);
      service.notifyContextChanged(reason: 'networkChanged');
      clock.advance(const Duration(milliseconds: 50));
      final countAfterEnd = directions.length;
      final h4After = await press(
        'h4-1',
        direction: 'up',
        holdId: 'h4',
        seq: 1,
      );
      expect(h4After.map['ok'], isFalse);
      expect(h4After.map['reason'], 'unauthorized');
      expect(directions.length, countAfterEnd);
    });
  });
}
