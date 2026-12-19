// MISA-06-01 B：短时配对服务核心流程测试（真实本机 HTTP + 隔离客户端 + 可控时钟）。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/tv_assist/tv_assist_service.dart';

import 'test_support.dart';

void main() {
  group('启动与配对入口', () {
    test('默认未启动；启动生成一次性入口；停止释放端口并可重绑', () async {
      final service = TvAssistService(limits: looseLimits());
      expect(service.running, isFalse);
      expect(service.port, 0);
      expect(service.state.phase, TvAssistPhase.off);
      expect(service.pairing, isNull);
      expect(service.qrEntryUrl, isNull);

      await expectLater(
        service.start(
          memberId: '   ',
          tvName: '客厅电视',
          bindAddress: InternetAddress.loopbackIPv4,
          port: 0,
        ),
        throwsA(isA<ArgumentError>()),
      );

      final clock = FakeClock();
      final real = await startAssist(clock: clock);
      addTearDown(real.dispose);
      expect(real.running, isTrue);
      final port = real.port;
      expect(port, greaterThan(0));
      final waiting = real.state;
      expect(waiting.phase, TvAssistPhase.waitingScan);
      expect(waiting.canControl, isFalse);
      expect(waiting.awaitingConfirm, isFalse);
      expect(waiting.memberId, 'member-1');
      expect(waiting.tvName, '客厅电视');
      expect(
        waiting.expiresAtMs,
        clock.now.add(kTvAssistScanTtl).millisecondsSinceEpoch,
      );
      final info = real.pairing!;
      expect(info.sessionId, startsWith('sess-'));
      expect(info.secret, isNotEmpty);
      expect(info.shortCode, matches(RegExp(r'^\d{6}$')));
      expect(info.pairingUrl, 'http://127.0.0.1:$port/assist/');
      expect(
        real.qrEntryUrl,
        'http://127.0.0.1:$port/assist/#session=${info.sessionId}&secret=${info.secret}',
      );
      expect(
        info.toQrPayload(),
        'misatv://assist?session=${info.sessionId}&secret=${info.secret}',
      );

      final client = PhoneClient(port);
      addServiceTearDown(real, [client]);
      final pub = await client.getState();
      expect(pub.status, 200);
      expect(pub.map['ok'], isTrue);
      expect(pub.state['phase'], 'waitingScan');
      expect(pub.state['canControl'], isFalse);
      expect(pub.state['sessionId'], '');
      expect(pub.state['phoneLabel'], '');
      expect(pub.state.containsKey('shortCode'), isFalse);
      expect(pub.state.containsKey('pairingUrl'), isFalse);
      expect(pub.state.containsKey('memberId'), isFalse);
      expect(pub.text.contains(info.secret), isFalse);
      expect(pub.text.contains(info.shortCode), isFalse);

      await real.stop();
      expect(real.running, isFalse);
      expect(real.port, 0);
      expect(real.state.phase, TvAssistPhase.ended);
      expect(real.state.message, '手机协助已结束');
      expect(real.pairing, isNull);
      await expectLater(
        PhoneClient(port).getState(),
        throwsA(isA<SocketException>()),
      );

      // 重新启动可绑定同一端口，且入口凭据全部换新。
      final restarted = await real.start(
        memberId: 'member-1',
        tvName: '客厅电视',
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        hostAddress: '127.0.0.1',
      );
      expect(restarted.phase, TvAssistPhase.waitingScan);
      expect(real.port, port);
      final fresh = real.pairing!;
      expect(fresh.secret, isNot(info.secret));
      expect(fresh.sessionId, isNot(info.sessionId));
    });

    test('端口被占用时回落到临时端口，且不影响已占用服务', () async {
      final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      blocker.listen((request) async {
        request.response.statusCode = 204;
        await request.response.close();
      });
      addTearDown(() => blocker.close(force: true));
      final service = await startAssist(port: blocker.port);
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      expect(service.running, isTrue);
      expect(service.port, isNot(blocker.port));
      expect(service.port, greaterThan(0));
      final state = await client.getState();
      expect(state.status, 200);
      expect(state.state['phase'], 'waitingScan');
      // 原占用端口仍归原服务使用。
      final raw = await rawHttp(
        blocker.port,
        'GET / HTTP/1.1\r\nHost: 127.0.0.1:${blocker.port}\r\nConnection: close\r\n\r\n',
      );
      expect(rawStatus(raw), 204);
    });

    test('refreshPairing 更换入口后旧码失效、新码可用', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final old = service.pairing!;
      final refreshed = await service.refreshPairing();
      expect(refreshed.phase, TvAssistPhase.waitingScan);
      final fresh = service.pairing!;
      expect(fresh.secret, isNot(old.secret));
      expect(fresh.shortCode, isNot(old.shortCode));
      expect(fresh.sessionId, old.sessionId);

      final oldTry = await client.apply(requestId: 'old-1', secret: old.secret);
      expect(oldTry.status, 200);
      expect(oldTry.map['ok'], isFalse);
      expect(oldTry.map['reason'], 'unauthorized');

      final freshTry = await client.apply(
        requestId: 'new-1',
        secret: fresh.secret,
      );
      expect(freshTry.map['ok'], isTrue, reason: freshTry.body);
      expect(freshTry.map['result'], 'accepted');
    });
  });

  group('一次确认与确认前无操作权', () {
    test('扫码申请：电视确认前手机无操作权，批准后换回令牌', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final handlerCalls = <TvAssistActionCommand>[];
      service.setActionHandler((command) async {
        handlerCalls.add(command);
        return TvAssistActionOutcome.done(message: '已执行');
      });
      addServiceTearDown(service, [client]);
      final pairing = service.pairing!;

      final applied = await client.apply(
        requestId: 'pair-1',
        secret: pairing.secret,
        phoneLabel: '  Pixel   8\n',
      );
      expect(applied.status, 200);
      expect(applied.map['ok'], isTrue);
      expect(applied.map['result'], 'accepted');
      final payload = Map<String, dynamic>.from(applied.map['payload'] as Map);
      final pendingToken = payload['pendingToken'] as String;
      expect(pendingToken, isNotEmpty);
      expect(payload['verifyCode'], matches(RegExp(r'^\d{6}$')));
      expect(payload['phoneLabel'], 'Pixel 8');
      expect(payload['addressHint'], '127.0.0.*');
      expect(payload['switchPhone'], isFalse);
      expect(payload.containsKey('sessionToken'), isFalse);
      expect(applied.state['phase'], 'waitingConfirm');
      expect(applied.state['canControl'], isFalse);
      expect(applied.state['awaitingConfirm'], isTrue);

      // 电视侧显示待确认申请，来源脱敏，不含凭据。
      final tvState = service.state;
      expect(tvState.phase, TvAssistPhase.waitingConfirm);
      expect(tvState.awaitingConfirm, isTrue);
      expect(tvState.canControl, isFalse);
      expect(tvState.phoneLabel, 'Pixel 8');
      final pending = await service.pendingRequests();
      expect(pending, hasLength(1));
      final req = pending.first;
      expect(req.phoneLabel, 'Pixel 8');
      expect(req.addressHint, '127.0.0.*');
      expect(req.sessionId, pairing.sessionId);
      expect(req.toTvJson().values.join(' ').contains(pairing.secret), isFalse);
      expect(service.isSwitchRequest(req.requestId), isFalse);

      // 手机轮询待确认状态：看不到令牌。
      final pendingPoll = await client.getState(pending: pendingToken);
      expect(pendingPoll.map['ok'], isTrue);
      expect(pendingPoll.state['phase'], 'waitingConfirm');
      expect(pendingPoll.state['canControl'], isFalse);
      expect(pendingPoll.map.containsKey('sessionToken'), isFalse);
      final pendingInfo = Map<String, dynamic>.from(
        pendingPoll.map['pending'] as Map,
      );
      expect(pendingInfo['verifyCode'], payload['verifyCode']);
      expect(pendingInfo['phoneLabel'], 'Pixel 8');
      expect(pendingInfo['addressHint'], '127.0.0.*');
      expect(pendingInfo['requestId'], req.requestId);

      // 确认前任何动作/令牌均无效，且不调用动作处理器。
      final early = await client.action(
        pendingToken,
        actionBody('early-1', 'nextEpisode', sessionId: pairing.sessionId),
      );
      expect(early.map['ok'], isFalse);
      expect(early.map['reason'], 'unauthorized');
      expect(early.state['canControl'], isFalse);
      final earlyBearer = await client.bearerAction(
        'forged-token',
        actionBody('early-2', 'pause', sessionId: pairing.sessionId),
      );
      expect(earlyBearer.map['reason'], 'unauthorized');
      final inProcess = await service.submitFromPhone(
        TvAssistRequest(
          requestId: 'early-3',
          sessionId: pairing.sessionId,
          action: TvAssistAction.nextEpisode,
        ),
      );
      expect(inProcess.ok, isFalse);
      expect(inProcess.reason, TvAssistRejectReason.unauthorized);
      expect(handlerCalls, isEmpty);
      expect(service.metrics.actionsExecuted, 0);
      expect(service.metrics.actionsUnauthorized, greaterThanOrEqualTo(3));

      // 电视批准：发放令牌，旧 pending 换取会话令牌。
      final approved = await service.approve(req.requestId);
      expect(approved.phase, TvAssistPhase.connected);
      expect(approved.canControl, isTrue);
      expect(approved.phoneLabel, 'Pixel 8');
      expect(approved.memberId, 'member-1');
      expect(service.metrics.approvals, 1);

      final exchange = await client.getState(pending: pendingToken);
      expect(exchange.map['ok'], isTrue, reason: exchange.body);
      final token = exchange.map['sessionToken'] as String;
      expect(token, isNotEmpty);
      expect(exchange.state['phase'], 'connected');
      expect(exchange.state['canControl'], isTrue);
      expect(exchange.text.contains(pairing.secret), isFalse);

      final ok = await client.action(
        token,
        actionBody('act-1', 'nextEpisode', sessionId: pairing.sessionId),
      );
      expect(ok.status, 200);
      expect(ok.map['ok'], isTrue, reason: ok.body);
      expect(ok.map['result'], 'executed');
      expect(ok.map['message'], '已执行');
      expect(ok.state['phase'], 'connected');
      expect(ok.state['canControl'], isTrue);
      expect(ok.state.containsKey('memberId'), isFalse);
      expect(ok.state.containsKey('shortCode'), isFalse);
      expect(ok.state.containsKey('pairingUrl'), isFalse);
      expect(handlerCalls, hasLength(1));
      expect(handlerCalls.first.action, TvAssistAction.nextEpisode);
      expect(handlerCalls.first.requestId, 'act-1');
      expect(service.metrics.actionsExecuted, 1);

      // 已执行的批准令牌不能再换令牌（pendingToken 一次性）。
      final afterUse = await client.getState(pending: pendingToken);
      expect(afterUse.map['ok'], isFalse);
      expect(afterUse.map.containsKey('sessionToken'), isFalse);
    });

    test('手输短码与扫码同等约束；电视拒绝后手机不获控制权', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final pairing = service.pairing!;

      final applied = await client.apply(
        requestId: 'code-1',
        shortCode: pairing.shortCode,
        phoneLabel: '手输手机',
      );
      expect(applied.map['ok'], isTrue, reason: applied.body);
      final pendingToken =
          (applied.map['payload'] as Map)['pendingToken'] as String;
      final pending = await service.pendingRequests();
      expect(pending, hasLength(1));
      expect(service.state.phase, TvAssistPhase.waitingConfirm);

      final rejected = await service.reject(pending.first.requestId);
      expect(rejected.phase, TvAssistPhase.ended);
      expect(rejected.message, '电视已拒绝连接申请，请在电视上刷新配对码');
      expect(service.metrics.rejections, 1);
      expect(service.pairing, isNull);

      final poll = await client.getState(pending: pendingToken);
      expect(poll.map['ok'], isFalse);
      expect(poll.map['reason'], 'unauthorized');
      expect(poll.map.containsKey('sessionToken'), isFalse);
      expect(poll.state['phase'], 'ended');
      expect(poll.state['canControl'], isFalse);
      final afterReject = await client.action(
        'any-token',
        actionBody('x-1', 'pause', sessionId: pairing.sessionId),
      );
      expect(afterReject.map['ok'], isFalse);
      expect(afterReject.map['reason'], 'unauthorized');
      expect(service.metrics.actionsExecuted, 0);

      // 电视刷新入口后旧短码/旧 secret 不能再次使用。
      await service.refreshPairing();
      final oldCode = await client.apply(
        requestId: 'code-2',
        shortCode: pairing.shortCode,
      );
      expect(oldCode.map['ok'], isFalse);
      expect(oldCode.map['reason'], 'unauthorized');
    });

    test('错误凭据计数达到上限后入口直接失效', () async {
      final clock = FakeClock();
      final service = await startAssist(
        clock: clock,
        limits: looseLimits(maxPairAttempts: 5, ipFailedPairAttempts: 100),
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final pairing = service.pairing!;
      for (var i = 0; i < 4; i++) {
        final wrong = await client.apply(
          requestId: 'wrong-$i',
          secret: 'not-the-secret',
        );
        expect(wrong.map['ok'], isFalse);
        expect(wrong.map['reason'], 'unauthorized');
        expect(wrong.map['message'], '配对码或短码不正确');
        expect(service.pairing, isNotNull);
      }
      expect(service.metrics.pairWrongCode, 4);
      final fifth = await client.apply(
        requestId: 'wrong-4',
        shortCode: '000000',
      );
      expect(fifth.map['ok'], isFalse);
      expect(fifth.map['reason'], 'unauthorized');
      expect(fifth.map['message'], '尝试次数过多，请在电视上刷新配对码');
      expect(service.state.phase, TvAssistPhase.expired);
      expect(service.pairing, isNull);
      final oldSecret = await client.apply(
        requestId: 'after-limit',
        secret: pairing.secret,
      );
      expect(oldSecret.map['ok'], isFalse);
      expect(oldSecret.map['reason'], 'expired');
      // 刷新后重新获得入口。
      final refreshed = await service.refreshPairing();
      expect(refreshed.phase, TvAssistPhase.waitingScan);
      expect(service.pairing, isNotNull);
    });

    test('电视拒绝换机时保留旧连接；批准换机先撤销旧连接再发新令牌', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final clientA = PhoneClient(service.port);
      final clientB = PhoneClient(service.port);
      final calls = <String>[];
      service.setActionHandler((command) async {
        calls.add(command.action.wire);
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [clientA, clientB]);
      final a = await pairAndApprove(
        service,
        clientA,
        phoneLabel: '手机A',
        requestId: 'pair-a',
      );

      // 旧入口已失效，第二部手机不能直接申请或抢走控制。
      final steal = await clientB.apply(
        requestId: 'steal-1',
        secret: service.pairing?.secret ?? 'expired-secret',
      );
      expect(steal.map['ok'], isFalse);
      expect(steal.map['reason'], 'unauthorized');
      expect(steal.map['message'], '当前已有手机连接，请在电视上结束连接后重新扫码');
      expect(service.state.phoneLabel, '手机A');

      // 电视生成换机入口：旧连接与旧令牌继续有效。
      final refreshed = await service.refreshPairing();
      expect(refreshed.phase, TvAssistPhase.connected);
      expect(refreshed.phoneLabel, '手机A');
      final switchPairing = service.pairing!;
      expect(switchPairing.secret, isNotEmpty);
      final stillOk = await clientA.action(
        a.token,
        actionBody('a-pause', 'pause', sessionId: a.sessionId),
      );
      expect(stillOk.map['ok'], isTrue, reason: stillOk.body);

      final bApply = await clientB.apply(
        requestId: 'pair-b1',
        secret: switchPairing.secret,
        phoneLabel: '手机B',
      );
      expect(bApply.map['ok'], isTrue, reason: bApply.body);
      final bPayload = Map<String, dynamic>.from(bApply.map['payload'] as Map);
      expect(bPayload['switchPhone'], isTrue);
      expect(bApply.state['phase'], 'waitingConfirm');
      expect(bApply.state['canControl'], isFalse);
      final bPendingToken = bPayload['pendingToken'] as String;
      expect(service.metrics.switchRequests, 1);

      // 换机申请待确认期间电视仍显示旧连接，旧手机仍可控。
      expect(service.state.phase, TvAssistPhase.connected);
      expect(service.state.phoneLabel, '手机A');
      final pending = await service.pendingRequests();
      expect(pending, hasLength(1));
      expect(service.isSwitchRequest(pending.first.requestId), isTrue);
      expect(pending.first.phoneLabel, '手机B');
      final bPoll = await clientB.getState(pending: bPendingToken);
      expect(bPoll.state['phase'], 'waitingConfirm');
      expect(bPoll.state['canControl'], isFalse);
      final bEarly = await clientB.action(
        bPendingToken,
        actionBody('b-early', 'back', sessionId: a.sessionId),
      );
      expect(bEarly.map['reason'], 'unauthorized');

      // 电视拒绝换机：旧连接不受影响，B 申请失效。
      final rejected = await service.reject(pending.first.requestId);
      expect(rejected.phase, TvAssistPhase.connected);
      expect(rejected.phoneLabel, '手机A');
      final aAfterReject = await clientA.action(
        a.token,
        actionBody('a-back', 'back', sessionId: a.sessionId),
      );
      expect(aAfterReject.map['ok'], isTrue, reason: aAfterReject.body);
      final bRejectedPoll = await clientB.getState(pending: bPendingToken);
      expect(bRejectedPoll.map['ok'], isFalse);
      expect(bRejectedPoll.map['reason'], 'unauthorized');
      expect(bRejectedPoll.map['message'], '配对申请已失效，请重新扫码');

      // 再次换机并由电视批准：先撤销旧连接，旧令牌立即失效。
      await service.refreshPairing();
      final switchAgain = service.pairing!;
      final bApply2 = await clientB.apply(
        requestId: 'pair-b2',
        secret: switchAgain.secret,
        phoneLabel: '手机B',
      );
      expect(bApply2.map['ok'], isTrue, reason: bApply2.body);
      final bPayload2 = Map<String, dynamic>.from(
        bApply2.map['payload'] as Map,
      );
      final bPending2 = bPayload2['pendingToken'] as String;
      final pending2 = await service.pendingRequests();
      final approvalsBefore = service.metrics.approvals;
      final revokedBefore = service.metrics.revokes;
      final approved = await service.approve(pending2.first.requestId);
      expect(approved.phase, TvAssistPhase.connected);
      expect(approved.phoneLabel, '手机B');
      expect(service.metrics.approvals, approvalsBefore + 1);
      expect(service.metrics.revokes, revokedBefore + 1);

      final oldState = await clientA.getState(token: a.token);
      expect(oldState.map['ok'], isFalse);
      expect(oldState.map['reason'], 'unauthorized');
      expect(oldState.state['phase'], 'ended');
      expect(oldState.state['canControl'], isFalse);
      final oldAction = await clientA.action(
        a.token,
        actionBody('a-late', 'pause', sessionId: a.sessionId),
      );
      expect(oldAction.map['ok'], isFalse);
      expect(oldAction.map['reason'], 'unauthorized');

      final bExchange = await clientB.getState(pending: bPending2);
      expect(bExchange.map['ok'], isTrue, reason: bExchange.body);
      final tokenB = bExchange.map['sessionToken'] as String;
      expect(tokenB, isNot(a.token));
      final bAction = await clientB.action(
        tokenB,
        actionBody('b-vol', 'volumeUp', sessionId: a.sessionId),
      );
      expect(bAction.map['ok'], isTrue, reason: bAction.body);
      expect(bAction.map['result'], 'executed');
      expect(calls, ['pause', 'back', 'volumeUp']);

      // 批准后超过 30 秒，待确认令牌不能再换取会话令牌。
      clock.advance(const Duration(seconds: 31));
      final late = await clientB.getState(pending: bPending2);
      expect(late.map['ok'], isFalse);
      expect(late.map.containsKey('sessionToken'), isFalse);
    });
  });

  group('过期与失效', () {
    test('配对入口与等待确认 2 分钟过期', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final pairing = service.pairing!;
      clock.advance(const Duration(minutes: 2));
      final expiredState = service.state;
      expect(expiredState.phase, TvAssistPhase.expired);
      expect(expiredState.message, '配对码已过期，请在电视上刷新');
      expect(service.pairing, isNull);
      final lateApply = await client.apply(
        requestId: 'late-1',
        secret: pairing.secret,
      );
      expect(lateApply.map['ok'], isFalse);
      expect(lateApply.map['reason'], 'expired');

      // 等待电视确认期间同样 2 分钟过期。
      final clock2 = FakeClock();
      final service2 = await startAssist(clock: clock2);
      final client2 = PhoneClient(service2.port);
      addServiceTearDown(service2, [client2]);
      final p2 = service2.pairing!;
      final applied = await client2.apply(
        requestId: 'wait-1',
        secret: p2.secret,
      );
      expect(applied.map['ok'], isTrue);
      final pendingToken =
          (applied.map['payload'] as Map)['pendingToken'] as String;
      clock2.advance(const Duration(minutes: 2));
      final state2 = service2.state;
      expect(state2.phase, TvAssistPhase.expired);
      expect(state2.message, '等待电视确认已超时，请刷新配对码');
      expect(await service2.pendingRequests(), isEmpty);
      final poll = await client2.getState(pending: pendingToken);
      expect(poll.map['ok'], isFalse);
      expect(poll.map['reason'], 'expired');
      expect(poll.state['canControl'], isFalse);
      // 过期后电视批准已无效。
      final approve = await service2.approve('req-any');
      expect(approve.phase, TvAssistPhase.expired);
    });

    test('已连接空闲 10 分钟失效；持续活动最长 30 分钟失效', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      service.setActionHandler((_) async => TvAssistActionOutcome.done());
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);

      clock.advance(const Duration(minutes: 10));
      final idle = service.state;
      expect(idle.phase, TvAssistPhase.expired);
      expect(idle.message, '连接已过期，请重新扫码');
      final stale = await client.action(
        a.token,
        actionBody('idle-1', 'pause', sessionId: a.sessionId),
      );
      expect(stale.map['ok'], isFalse);
      expect(stale.map['reason'], 'unauthorized');

      final clock2 = FakeClock();
      final service2 = await startAssist(clock: clock2);
      final client2 = PhoneClient(service2.port);
      service2.setActionHandler((_) async => TvAssistActionOutcome.done());
      addServiceTearDown(service2, [client2]);
      final b = await pairAndApprove(service2, client2, requestId: 'pair-2');
      // 每 9 分钟活跃一次，保持空闲未过期。
      for (var i = 0; i < 3; i++) {
        clock2.advance(const Duration(minutes: 9));
        final poll = await client2.getState(token: b.token);
        expect(poll.map['ok'], isTrue, reason: '第 ${i + 1} 次活跃应仍有效');
        expect(poll.state['phase'], 'connected');
      }
      // 已到 27 分钟；再推进 2 分钟（29 分钟）仍有效，且剩余时间不超过 30 分钟上限。
      clock2.advance(const Duration(minutes: 2));
      final nearEnd = await client2.getState(token: b.token);
      expect(nearEnd.map['ok'], isTrue);
      expect(nearEnd.state['remainingMs'], lessThanOrEqualTo(60000));
      // 到达 30 分钟上限后失效。
      clock2.advance(const Duration(minutes: 1));
      final ended = await client2.getState(token: b.token);
      expect(ended.map['ok'], isFalse);
      expect(ended.map['reason'], 'expired');
      expect(ended.state['phase'], 'expired');
      expect(ended.state['canControl'], isFalse);
      expect(service2.metrics.expiries, greaterThanOrEqualTo(1));
    });

    test('异步动作执行期间切档：结果返回前复核并拒绝', () async {
      final clock = FakeClock();
      var currentMember = 'member-1';
      final service = await startAssist(
        clock: clock,
        currentMemberIdProvider: () => currentMember,
      );
      final client = PhoneClient(service.port);
      final gate = Completer<void>();
      var handlerCalls = 0;
      service.setActionHandler((command) async {
        handlerCalls++;
        await gate.future;
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      final inFlight = client.action(
        a.token,
        actionBody('slow-1', 'nextEpisode', sessionId: a.sessionId),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(handlerCalls, 1);
      currentMember = 'member-2';
      gate.complete();
      final result = await inFlight;
      expect(result.status, 200);
      expect(result.map['ok'], isFalse);
      expect(result.map['reason'], 'unauthorized');
      expect(result.map['message'], '连接已结束，操作结果未生效');
      expect(result.state['phase'], 'ended');
      expect(result.state['canControl'], isFalse);
      expect(handlerCalls, 1);
      expect(service.metrics.actionsSessionLostAfterAwait, 1);
      expect(service.metrics.memberChanges, 1);
      // 处理器实际被调用过，但结果未生效，不计入“成功执行”计数。
      expect(service.metrics.actionsExecuted, 1);
    });

    test('异步动作执行期间停止服务：连接直接断开，不返回成功结果', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final gate = Completer<void>();
      var handlerCalls = 0;
      service.setActionHandler((command) async {
        handlerCalls++;
        await gate.future;
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      final inFlight = client.action(
        a.token,
        actionBody('slow-stop', 'nextEpisode', sessionId: a.sessionId),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(handlerCalls, 1);
      await service.stop(reason: 'user');
      await expectLater(inFlight, throwsA(isA<HttpException>()));
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(service.running, isFalse);
      expect(service.metrics.actionsSessionLostAfterAwait, 1);
      expect(service.metrics.actionsExecuted, 1);
    });
  });

  group('切档、撤权与上下文变化', () {
    test('切档后旧令牌与未执行请求失效', () async {
      final clock = FakeClock();
      var currentMember = 'member-1';
      final service = await startAssist(
        clock: clock,
        currentMemberIdProvider: () => currentMember,
      );
      final client = PhoneClient(service.port);
      service.setActionHandler((_) async => TvAssistActionOutcome.done());
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      currentMember = 'member-2';
      final poll = await client.getState(token: a.token);
      expect(poll.map['ok'], isFalse);
      expect(poll.map['reason'], 'memberChanged');
      expect(poll.state['phase'], 'ended');
      expect(poll.state['canControl'], isFalse);
      final act = await client.action(
        a.token,
        actionBody('switch-1', 'pause', sessionId: a.sessionId),
      );
      expect(act.map['ok'], isFalse);
      expect(act.map['reason'], 'unauthorized');
      expect(service.metrics.memberChanges, 1);
      expect(service.metrics.actionsExecuted, 0);

      // 待确认期间切档：电视批准也会拒绝申请。
      final service2 = await startAssist(
        clock: FakeClock(),
        currentMemberIdProvider: () => currentMember,
        memberId: 'member-2',
      );
      final client2 = PhoneClient(service2.port);
      addServiceTearDown(service2, [client2]);
      final applied = await client2.apply(
        requestId: 'sw-2',
        secret: service2.pairing!.secret,
      );
      expect(applied.map['ok'], isTrue);
      final pending = await service2.pendingRequests();
      currentMember = 'member-3';
      final approved = await service2.approve(pending.first.requestId);
      expect(approved.phase, TvAssistPhase.ended);
      expect(approved.message, '当前档案已切换，连接申请已失效');
      expect(service2.metrics.memberChanges, 1);
    });

    test('撤权、网络变化、电视退出与默认上下文变化都会结束连接', () async {
      final clock = FakeClock();
      var allowed = true;
      final service = await startAssist(
        clock: clock,
        memberAllowedProvider: () => allowed,
      );
      final client = PhoneClient(service.port);
      service.setActionHandler((_) async => TvAssistActionOutcome.done());
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);
      allowed = false;
      final poll = await client.getState(token: a.token);
      expect(poll.map['ok'], isFalse);
      expect(poll.map['reason'], 'permissionDenied');
      expect(poll.state['phase'], 'ended');
      expect(service.metrics.permissionRevokes, 1);
      final act = await client.action(
        a.token,
        actionBody('perm-1', 'pause', sessionId: a.sessionId),
      );
      expect(act.map['ok'], isFalse);
      expect(act.map['reason'], 'unauthorized');

      // 网络变化：直接结束并提示重新扫码。
      final service2 = await startAssist(clock: FakeClock());
      final client2 = PhoneClient(service2.port);
      addServiceTearDown(service2, [client2]);
      final b = await pairAndApprove(service2, client2, requestId: 'pair-n');
      service2.notifyContextChanged(reason: 'networkChanged');
      expect(service2.state.phase, TvAssistPhase.ended);
      expect(service2.state.message, '网络已变化，请在电视上刷新配对码后重新连接');
      final stale2 = await client2.action(
        b.token,
        actionBody('net-1', 'pause', sessionId: b.sessionId),
      );
      expect(stale2.map['ok'], isFalse);

      // 默认上下文变化：不确定则结束连接。
      final service3 = await startAssist(clock: FakeClock());
      final client3 = PhoneClient(service3.port);
      addServiceTearDown(service3, [client3]);
      final c = await pairAndApprove(service3, client3, requestId: 'pair-c');
      service3.notifyContextChanged();
      expect(service3.state.phase, TvAssistPhase.ended);
      expect(service3.state.message, '连接已结束，请重新扫码');
      final stale3 = await client3.getState(token: c.token);
      expect(stale3.map['ok'], isFalse);
      expect(stale3.state['phase'], 'ended');

      // 电视退出：结束并释放监听。
      final service4 = await startAssist(clock: FakeClock());
      final client4 = PhoneClient(service4.port);
      addServiceTearDown(service4, [client4]);
      final d = await pairAndApprove(service4, client4, requestId: 'pair-d');
      await service4.stop(reason: 'tvExit');
      expect(service4.state.phase, TvAssistPhase.ended);
      expect(service4.state.message, '手机协助已结束');
      expect(service4.running, isFalse);
      expect(d.token, isNotEmpty);
    });

    test('订阅变化保留当前连接与原请求结果，作废旧预览与排队请求', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final gate = Completer<void>();
      final invoked = <String>[];
      service.setActionHandler((command) async {
        invoked.add(command.requestId);
        if (command.requestId == 'slow-1') {
          await gate.future;
        }
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final a = await pairAndApprove(service, client);

      // 首次导入候选被接受并触发订阅变化。
      final import1 = await client.action(
        a.token,
        actionBody(
          'imp-1',
          'submitImport',
          params: <String, dynamic>{
            'url': 'https://example.com/sub/list.m3u',
            'note': '候选',
          },
          sessionId: a.sessionId,
        ),
      );
      expect(import1.map['ok'], isTrue, reason: import1.body);
      expect(import1.map['result'], 'accepted');
      expect(invoked, ['imp-1']);

      // 旧请求在途 + 一个排队请求；订阅变化发生在两者之间。
      final slowFuture = client.action(
        a.token,
        actionBody(
          'slow-1',
          'search',
          params: {'query': '旧预览'},
          sessionId: a.sessionId,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final queuedFuture = client.action(
        a.token,
        actionBody('queued-1', 'nextEpisode', sessionId: a.sessionId),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(invoked, ['imp-1', 'slow-1']);

      service.notifyContextChanged(subscriptionChanged: true);
      expect(service.metrics.contextInvalidations, 1);
      expect(service.state.phase, TvAssistPhase.connected);
      expect(service.state.canControl, isTrue);
      // 连接保留：原成员仍可执行允许的遥控动作。
      gate.complete();
      final slowResult = await slowFuture;
      expect(slowResult.map['ok'], isFalse);
      expect(slowResult.map['reason'], 'unauthorized');
      expect(slowResult.map['message'], '电视内容已更新，操作结果未生效');
      final queuedResult = await queuedFuture;
      expect(queuedResult.map['ok'], isFalse);
      expect(queuedResult.map['reason'], 'unauthorized');
      expect(queuedResult.map['message'], '电视内容已更新，旧操作未执行');
      expect(invoked, ['imp-1', 'slow-1']);

      // 重复同一导入请求 ID 仍返回原结果，不重复执行。
      final importAgain = await client.action(
        a.token,
        actionBody(
          'imp-1',
          'submitImport',
          params: <String, dynamic>{
            'url': 'https://example.com/sub/list.m3u',
            'note': '候选',
          },
          sessionId: a.sessionId,
        ),
      );
      expect(importAgain.map['ok'], isTrue, reason: importAgain.body);
      expect(importAgain.map['result'], 'accepted');
      expect((importAgain.map['payload'] as Map)['duplicate'], isTrue);
      expect(invoked, ['imp-1', 'slow-1']);

      // 新动作可继续执行。
      final next = await client.action(
        a.token,
        actionBody('after-1', 'nextEpisode', sessionId: a.sessionId),
      );
      expect(next.map['ok'], isTrue, reason: next.body);
      expect(invoked, ['imp-1', 'slow-1', 'after-1']);
    });
  });

  group('操作去重与并发', () {
    test('重复下一集只执行一次；相同 ID 不同内容拒绝；并发重复只执行一次', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final clientA = PhoneClient(service.port);
      final clientB = PhoneClient(service.port);
      final executed = <String>[];
      final gate = Completer<void>();
      service.setActionHandler((command) async {
        if (command.requestId == 'dup-concurrent') {
          await gate.future;
        }
        executed.add(command.requestId);
        return TvAssistActionOutcome.done(message: '下一集已切换');
      });
      addServiceTearDown(service, [clientA, clientB]);
      final a = await pairAndApprove(service, clientA);

      final first = await clientA.action(
        a.token,
        actionBody('dup-next', 'nextEpisode', sessionId: a.sessionId),
      );
      expect(first.map['ok'], isTrue, reason: first.body);
      expect(first.map['result'], 'executed');
      final second = await clientA.action(
        a.token,
        actionBody('dup-next', 'nextEpisode', sessionId: a.sessionId),
      );
      expect(second.map['ok'], isTrue, reason: second.body);
      expect(second.map['result'], 'executed');
      expect((second.map['payload'] as Map)['duplicate'], isTrue);
      expect(executed, ['dup-next']);
      expect(service.metrics.actionsExecuted, 1);
      expect(service.metrics.actionsDeduplicated, 1);

      final conflict = await clientA.action(
        a.token,
        actionBody('dup-next', 'previousEpisode', sessionId: a.sessionId),
      );
      expect(conflict.map['ok'], isFalse);
      expect(conflict.map['reason'], 'invalidParams');
      expect(conflict.map['message'], '请求 ID 与先前内容不一致，已拒绝');
      expect(executed, ['dup-next']);

      // 两个隔离客户端同时重发同一请求 ID：只执行一次，都拿到原结果。
      final f1 = clientA.action(
        a.token,
        actionBody('dup-concurrent', 'nextEpisode', sessionId: a.sessionId),
      );
      final f2 = clientB.action(
        a.token,
        actionBody('dup-concurrent', 'nextEpisode', sessionId: a.sessionId),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(results[0].map['ok'], isTrue);
      expect(results[1].map['ok'], isTrue);
      final duplicates = results
          .where((r) => (r.map['payload'] as Map?)?['duplicate'] == true)
          .length;
      expect(duplicates, 1);
      expect(executed.where((id) => id == 'dup-concurrent').length, 1);
      expect(service.metrics.actionsExecuted, 2);
    });
  });
}
