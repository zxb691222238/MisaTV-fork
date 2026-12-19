// MISA-06-01 B：本机 HTTP 安全边界、静态资源白名单、限流、脱敏与独立性测试。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';

import 'test_support.dart';

void main() {
  group('静态资源与 HTTP 方法', () {
    test('白名单资源由注入回调提供，带安全头；路径穿越与未知资源拒绝', () async {
      final clock = FakeClock();
      const indexHtml =
          '<!doctype html><html lang="zh-CN"><body>phone-page</body></html>';
      const appJs = 'console.log("assist");';
      final service = await startAssist(
        clock: clock,
        assetReader: (name) => switch (name) {
          'index.html' => indexHtml,
          'app.js' => appJs,
          _ => '',
        },
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);

      final page = await client.send('GET', '/assist/');
      expect(page.status, 200);
      expect(page.headers['content-type'], contains('text/html'));
      expect(page.body, indexHtml);
      expect(
        page.headers['content-security-policy'],
        contains("default-src 'self'"),
      );
      expect(
        page.headers['content-security-policy'],
        contains("frame-ancestors 'none'"),
      );
      expect(page.headers['x-frame-options'], 'DENY');
      expect(page.headers['x-content-type-options'], 'nosniff');
      expect(page.headers['cache-control'], 'no-store');
      expect(page.headers['referrer-policy'], 'no-referrer');

      final indexAlias = await client.send('GET', '/assist/index.html');
      expect(indexAlias.status, 200);
      expect(indexAlias.body, indexHtml);

      final js = await client.send('GET', '/assist/assets/app.js');
      expect(js.status, 200);
      expect(js.headers['content-type'], contains('text/javascript'));
      expect(js.body, appJs);
      expect(js.headers['x-frame-options'], 'DENY');

      final unknownAsset = await client.send('GET', '/assist/assets/phone.js');
      expect(unknownAsset.status, 404);
      final arbitrary = await client.send('GET', '/assist/assets/secret.txt');
      expect(arbitrary.status, 404);
      final traversal = await client.send(
        'GET',
        '/assist/assets/..%2F..%2Fpubspec.yaml',
      );
      expect(traversal.status, 404);
      final nested = await client.send('GET', '/assist/assets/sub/index.html');
      expect(nested.status, 404);

      final redirect = await client.send(
        'GET',
        '/assist',
        followRedirects: false,
      );
      expect(redirect.status, 308);
      expect(redirect.headers['location'], '/assist/');

      final wrongMethod1 = await client.send('POST', '/assist/state');
      expect(wrongMethod1.status, 405);
      expect(wrongMethod1.headers['allow'], 'GET');
      final wrongMethod2 = await client.send('GET', '/assist/apply');
      expect(wrongMethod2.status, 405);
      expect(wrongMethod2.headers['allow'], 'POST');
      final wrongMethod3 = await client.send('GET', '/assist/action');
      expect(wrongMethod3.status, 405);
      expect(wrongMethod3.headers['allow'], 'POST');
      final wrongMethod4 = await client.send('POST', '/assist');
      expect(wrongMethod4.status, 405);
      expect(wrongMethod4.headers['allow'], 'GET');

      final missing = await client.send('GET', '/assist/nope');
      expect(missing.status, 404);
      expect(missing.body, 'notFound');
      final root = await client.send('GET', '/');
      expect(root.status, 404);
    });

    test('未注入资源时给出可构建降级提示；回调异常不泄露堆栈', () async {
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final page = await client.send('GET', '/assist/');
      expect(page.status, 503);
      expect(page.headers['content-type'], contains('text/html'));
      expect(page.body, contains('手机页面资源未注入'));
      expect(page.body, contains('遥控器'));
      final asset = await client.send('GET', '/assist/assets/app.js');
      expect(asset.status, 404);

      final throwing = await startAssist(
        clock: FakeClock(),
        assetReader: (name) => throw StateError('reader failed: secret-path'),
      );
      final client2 = PhoneClient(throwing.port);
      addServiceTearDown(throwing, [client2]);
      final fallback = await client2.send('GET', '/assist/');
      expect(fallback.status, 503);
      expect(fallback.body.contains('secret-path'), isFalse);
      expect(fallback.body.contains('reader failed'), isFalse);
      final asset2 = await client2.send('GET', '/assist/assets/app.js');
      expect(asset2.status, 404);
    });
  });

  group('来源、Host、请求体与限流', () {
    test('拒绝非白名单 Host 与跨源 Origin', () async {
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final port = service.port;
      final secret = service.pairing!.secret;

      final evilHost = await rawHttp(
        port,
        'GET /assist/state HTTP/1.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n',
      );
      expect(rawStatus(evilHost), 403);
      expect(rawBody(evilHost), 'forbiddenHost');

      final wrongPort = await rawHttp(
        port,
        'GET /assist/state HTTP/1.1\r\nHost: 127.0.0.1:1\r\nConnection: close\r\n\r\n',
      );
      expect(rawStatus(wrongPort), 403);
      expect(rawBody(wrongPort), 'forbiddenHost');

      final noHost = await rawHttp(port, 'GET /assist/state HTTP/1.0\r\n\r\n');
      expect(rawStatus(noHost), 403);
      expect(rawBody(noHost), 'forbiddenHost');

      final goodHost = await rawHttp(
        port,
        'GET /assist/state HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nConnection: close\r\n\r\n',
      );
      expect(rawStatus(goodHost), 200);
      expect(goodHost.contains('"ok":true'), isTrue);

      final applyBody = jsonEncode(<String, dynamic>{
        'protocolVersion': kTvAssistProtocolVersion,
        'requestId': 'origin-1',
        'secret': secret,
        'phoneLabel': '浏览器',
      });
      Future<ApiResult> postWithOrigin(String origin) => client.send(
        'POST',
        '/assist/apply',
        headers: <String, String>{'origin': origin},
        jsonBody: jsonDecode(applyBody),
      );

      final evilOrigin = await postWithOrigin('http://evil.example');
      expect(evilOrigin.status, 403);
      expect(evilOrigin.body, 'forbiddenOrigin');
      final wrongOriginPort = await postWithOrigin('http://127.0.0.1:1');
      expect(wrongOriginPort.status, 403);
      expect(wrongOriginPort.body, 'forbiddenOrigin');
      final httpsOrigin = await postWithOrigin('https://127.0.0.1:$port');
      expect(httpsOrigin.status, 403);
      expect(httpsOrigin.body, 'forbiddenOrigin');
      // 同源（含省略 Origin 的本机客户端）允许进入配对流程。
      final sameOrigin = await postWithOrigin('http://127.0.0.1:$port');
      expect(sameOrigin.status, 200);
      expect(sameOrigin.map['ok'], isTrue, reason: sameOrigin.body);
    });

    test('请求体大小、内容类型与 JSON 格式校验', () async {
      final service = await startAssist(
        clock: FakeClock(),
        limits: looseLimits(maxBodyBytes: 256),
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);

      final wrongType = await client.send(
        'POST',
        '/assist/apply',
        rawBody: '{}',
        contentType: 'text/plain',
      );
      expect(wrongType.status, 415);
      expect(wrongType.body, 'unsupportedMediaType');

      final noType = await client.send('POST', '/assist/apply', rawBody: '{}');
      expect(noType.status, 415);

      final empty = await client.send(
        'POST',
        '/assist/apply',
        rawBody: '',
        contentType: 'application/json',
      );
      expect(empty.status, 400);
      expect(empty.map['reason'], 'invalidParams');
      expect(empty.map['message'], '请求内容为空');

      final malformed = await client.send(
        'POST',
        '/assist/apply',
        rawBody: '{',
        contentType: 'application/json',
      );
      expect(malformed.status, 400);
      expect(malformed.map['message'], '请求格式无效');

      final arrayBody = await client.send(
        'POST',
        '/assist/apply',
        rawBody: '[]',
        contentType: 'application/json',
      );
      expect(arrayBody.status, 400);
      expect(arrayBody.map['message'], '请求格式无效');

      final tooBig = await client.send(
        'POST',
        '/assist/apply',
        jsonBody: <String, dynamic>{
          'protocolVersion': '1',
          'requestId': 'big-1',
          'secret': service.pairing!.secret,
          'phoneLabel': 'x' * 400,
        },
      );
      expect(tooBig.status, 413);
      expect(tooBig.map['ok'], isFalse);
      expect(tooBig.map['reason'], 'invalidParams');
      expect(tooBig.map['message'], '请求内容过大');
      expect(service.metrics.pairAccepted, 0);

      // 动作接口同样拒绝超大请求体。
      final actionBig = await client.send(
        'POST',
        '/assist/action',
        headers: <String, String>{'x-misa-session': 'any'},
        jsonBody: <String, dynamic>{
          'protocolVersion': '1',
          'requestId': 'big-2',
          'action': 'search',
          'params': <String, dynamic>{'query': 'q' * 400},
        },
      );
      expect(actionBig.status, 413);
      expect(actionBig.map['reason'], 'invalidParams');
    });

    test('IP 请求频率与配对失败频率限流', () async {
      final clock = FakeClock();
      final service = await startAssist(
        clock: clock,
        limits: looseLimits(ipRequestsPerTenSeconds: 3),
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      for (var i = 0; i < 3; i++) {
        final ok = await client.getState();
        expect(ok.status, 200);
      }
      final limited = await client.getState();
      expect(limited.status, 429);
      expect(limited.map['ok'], isFalse);
      expect(limited.map['reason'], 'busy');
      expect(limited.map['retryable'], isTrue);
      expect(limited.map['message'], '请求过于频繁，请稍后重试');
      expect(service.metrics.httpRejected, 1);
      clock.advance(const Duration(seconds: 11));
      final recovered = await client.getState();
      expect(recovered.status, 200);

      final pairService = await startAssist(
        clock: FakeClock(),
        limits: looseLimits(
          maxPairAttempts: 100,
          ipFailedPairAttempts: 2,
          ipRequestsPerTenSeconds: 1000,
        ),
      );
      final client2 = PhoneClient(pairService.port);
      addServiceTearDown(pairService, [client2]);
      for (var i = 0; i < 2; i++) {
        final wrong = await client2.apply(
          requestId: 'ip-fail-$i',
          secret: 'wrong',
        );
        expect(wrong.status, 200);
        expect(wrong.map['ok'], isFalse);
        expect(wrong.map['reason'], 'unauthorized');
      }
      final blocked = await client2.apply(
        requestId: 'ip-fail-2',
        secret: 'wrong',
      );
      expect(blocked.status, 200);
      expect(blocked.map['ok'], isFalse);
      expect(blocked.map['reason'], 'busy');
      expect(blocked.map['retryable'], isTrue);
      expect(blocked.map['message'], '尝试次数过多，请稍后再试');
      expect(pairService.metrics.pairRateLimited, 1);
    });
  });

  group('脱敏与独立性', () {
    test('状态响应只含有限字段；metrics/events 不含凭据、订阅地址与完整 IP', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      final invoked = <String>[];
      service.setActionHandler((command) async {
        invoked.add(command.action.wire);
        return TvAssistActionOutcome.done();
      });
      addServiceTearDown(service, [client]);
      final pairing = service.pairing!;
      final secret = pairing.secret;
      final shortCode = pairing.shortCode;

      // 未连接公共状态。
      final publicBefore = await client.getState();
      expect(publicBefore.text.contains(secret), isFalse);
      expect(publicBefore.text.contains(shortCode), isFalse);
      expect(publicBefore.text.contains(pairing.sessionId), isFalse);
      expect(publicBefore.text.contains('127.0.0.1'), isFalse);
      expect(publicBefore.text.contains('member-1'), isFalse);

      final applied = await client.apply(
        requestId: 'san-1',
        secret: secret,
        phoneLabel: 'Pixel 8',
      );
      final payload = Map<String, dynamic>.from(applied.map['payload'] as Map);
      final pendingToken = payload['pendingToken'] as String;
      final verifyCode = payload['verifyCode'] as String;
      expect(applied.text.contains(secret), isFalse);
      expect(applied.text.contains(shortCode), isFalse);
      expect(applied.text.contains('member-1'), isFalse);
      expect(applied.text.contains('pairingUrl'), isFalse);
      expect(payload.containsKey('sessionToken'), isFalse);

      // 待确认公共状态（无令牌）不泄露手机与申请信息。
      final publicWaiting = await client.getState();
      expect(publicWaiting.state['phase'], 'waitingConfirm');
      expect(publicWaiting.state['canControl'], isFalse);
      expect(publicWaiting.text.contains('Pixel 8'), isFalse);
      expect(publicWaiting.text.contains(pairing.sessionId), isFalse);

      final pending = await service.pendingRequests();
      final pendingTvJson = pending.first.toTvJson();
      expect(pendingTvJson.containsKey('secret'), isFalse);
      expect(pendingTvJson.containsKey('pendingToken'), isFalse);
      expect(pendingTvJson.containsKey('sessionToken'), isFalse);
      expect(pendingTvJson['addressHint'], '127.0.0.*');
      expect(jsonEncode(pendingTvJson).contains('127.0.0.1'), isFalse);

      final pendingPoll = await client.getState(pending: pendingToken);
      expect(pendingPoll.map.containsKey('sessionToken'), isFalse);
      expect(pendingPoll.text.contains(secret), isFalse);
      expect(pendingPoll.text.contains(shortCode), isFalse);

      await service.approve(pending.first.requestId);
      final exchange = await client.getState(pending: pendingToken);
      final token = exchange.map['sessionToken'] as String;
      expect(exchange.text.contains(secret), isFalse);
      expect(exchange.text.contains(shortCode), isFalse);
      expect(exchange.text.contains('member-1'), isFalse);
      expect(exchange.text.contains('pairingUrl'), isFalse);

      const importUrl = 'https://example.com/private-feed.m3u?x=1';
      const searchQuery = '秘密搜索词';
      final importRes = await client.action(
        token,
        actionBody(
          'san-import',
          'submitImport',
          params: {'url': importUrl, 'note': '备注'},
          sessionId: pairing.sessionId,
        ),
      );
      expect(importRes.map['ok'], isTrue, reason: importRes.body);
      final searchRes = await client.action(
        token,
        actionBody(
          'san-search',
          'search',
          params: {'query': searchQuery},
          sessionId: pairing.sessionId,
        ),
      );
      expect(searchRes.map['ok'], isTrue, reason: searchRes.body);
      for (final res in [importRes, searchRes]) {
        expect(res.text.contains(secret), isFalse);
        expect(res.text.contains(shortCode), isFalse);
        expect(res.text.contains('member-1'), isFalse);
        expect(res.text.contains('pairingUrl'), isFalse);
        expect(res.text.contains(importUrl), isFalse);
        expect(res.text.contains(searchQuery), isFalse);
      }
      final tokenState = await client.getState(token: token);
      expect(tokenState.text.contains(secret), isFalse);
      expect(tokenState.text.contains(shortCode), isFalse);
      expect(tokenState.text.contains('member-1'), isFalse);
      expect(tokenState.text.contains('pairingUrl'), isFalse);
      expect(tokenState.text.contains('127.0.0.1'), isFalse);

      final metricsJson = jsonEncode(service.metrics.toJson());
      for (final sensitive in <String>[
        secret,
        shortCode,
        pendingToken,
        token,
        verifyCode,
        importUrl,
        'private-feed',
        'example.com',
        searchQuery,
        '127.0.0.1',
        '备注',
      ]) {
        expect(
          metricsJson.contains(sensitive),
          isFalse,
          reason: 'metrics 不应包含敏感值：$sensitive',
        );
      }
      final forbiddenKeys = <String>{
        'secret',
        'shortCode',
        'sessionToken',
        'pendingToken',
        'verifyCode',
        'url',
        'query',
        'pairingUrl',
        'memberId',
        'password',
      };
      void checkKeys(Object? node) {
        if (node is Map) {
          for (final entry in node.entries) {
            expect(
              forbiddenKeys.contains(entry.key.toString()),
              isFalse,
              reason: 'metrics 出现敏感键：${entry.key}',
            );
            checkKeys(entry.value);
          }
        } else if (node is List) {
          for (final item in node) {
            checkKeys(item);
          }
        }
      }

      checkKeys(service.metrics.toJson());
      expect(service.metrics.events, isNotEmpty);
      expect(invoked, ['submitImport', 'search']);
    });

    test('手机协助独立于原有同步/流转监听；停止不影响其他服务', () async {
      // 用独立监听代表原有同步/流转/中继服务。
      final syncServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      syncServer.listen((request) async {
        request.response.statusCode = 200;
        request.response.write('sync-ok');
        await request.response.close();
      });
      addTearDown(() => syncServer.close(force: true));
      Future<String> probeSync() async {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          syncServer.port,
          timeout: const Duration(seconds: 3),
        );
        final chunks = <int>[];
        final done = Completer<void>();
        socket.listen(
          chunks.addAll,
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          onError: (_) {
            if (!done.isCompleted) done.complete();
          },
        );
        socket.write(
          'GET /sync HTTP/1.1\r\nHost: 127.0.0.1:${syncServer.port}\r\nConnection: close\r\n\r\n',
        );
        await socket.flush();
        await done.future.timeout(const Duration(seconds: 3));
        socket.destroy();
        return utf8.decode(chunks, allowMalformed: true);
      }

      expect(await probeSync(), contains('sync-ok'));
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      expect(await probeSync(), contains('sync-ok'));
      final assistPort = service.port;
      final a = await pairAndApprove(service, client);
      expect(a.token, isNotEmpty);
      await service.stop(reason: 'user');
      expect(await probeSync(), contains('sync-ok'));
      expect(service.running, isFalse);
      final probe = PhoneClient(assistPort);
      try {
        await expectLater(probe.getState(), throwsA(isA<SocketException>()));
      } finally {
        probe.close();
      }
    });

    test('重启/新实例不继承旧凭据；dispose 幂等；重复 start 先停旧服务', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      service.setActionHandler((_) async => TvAssistActionOutcome.done());
      addServiceTearDown(service, [client]);
      final oldPairing = service.pairing!;
      final a = await pairAndApprove(service, client);
      final port = service.port;

      // 重复 start：先停止旧服务并换新入口/新会话。
      final restarted = await service.start(
        memberId: 'member-2',
        tvName: '卧室电视',
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
        hostAddress: '127.0.0.1',
      );
      expect(restarted.phase, TvAssistPhase.waitingScan);
      expect(restarted.memberId, 'member-2');
      expect(restarted.tvName, '卧室电视');
      final newPairing = service.pairing!;
      expect(newPairing.secret, isNot(oldPairing.secret));
      expect(newPairing.sessionId, isNot(oldPairing.sessionId));
      final clientOld = PhoneClient(port);
      addTearDown(clientOld.close);
      final oldToken = await clientOld.action(
        a.token,
        actionBody('old-1', 'pause', sessionId: a.sessionId),
      );
      expect(oldToken.map['ok'], isFalse);
      expect(oldToken.map['reason'], 'unauthorized');

      // 停止后用全新实例绑定同端口：旧令牌与旧 secret 均不可用。
      await service.stop(reason: 'user');
      final fresh = await startAssist(clock: clock, port: port);
      final client2 = PhoneClient(port);
      addServiceTearDown(fresh, [client2]);
      final oldSecret = await client2.apply(
        requestId: 'old-secret',
        secret: oldPairing.secret,
      );
      expect(oldSecret.map['ok'], isFalse);
      expect(oldSecret.map['reason'], 'unauthorized');
      final oldTokenFresh = await client2.action(
        a.token,
        actionBody('old-2', 'pause', sessionId: a.sessionId),
      );
      expect(oldTokenFresh.map['ok'], isFalse);
      expect(oldTokenFresh.map['reason'], 'unauthorized');
      expect(fresh.pairing!.secret, isNot(oldPairing.secret));

      // dispose 幂等，之后不可再启动。
      await fresh.dispose();
      expect(fresh.running, isFalse);
      await fresh.dispose();
      await expectLater(
        fresh.start(
          memberId: 'member-1',
          tvName: '客厅电视',
          bindAddress: InternetAddress.loopbackIPv4,
          port: 0,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('状态流按阶段推送变化，供电视面板与手机页面订阅', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      service.setActionHandler((_) async => TvAssistActionOutcome.done());
      addServiceTearDown(service, [client]);
      final seen = <TvAssistPhase>[];
      final sub = service.states.listen((state) => seen.add(state.phase));
      addTearDown(sub.cancel);
      final pairing = service.pairing!;
      final applied = await client.apply(
        requestId: 'stream-1',
        secret: pairing.secret,
      );
      expect(applied.map['ok'], isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(seen, contains(TvAssistPhase.waitingConfirm));
      final pending = await service.pendingRequests();
      await service.approve(pending.first.requestId);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(seen, contains(TvAssistPhase.connected));
      await service.stop(reason: 'tvExit');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(seen.last, TvAssistPhase.ended);
    });
  });
}
