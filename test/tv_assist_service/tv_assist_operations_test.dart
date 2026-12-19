// MISA-06-02 B：核对码、订阅状态与四类受限操作（直播/EPG/字幕/播放推送）。
//
// 覆盖：服务端校验、pending 待确认、电视本机批准/拒绝、过期/失效、同一请求
// 编号只执行一次、重复回执、旧手机/失效页面/网络变化/切档/撤权复核，以及
// 字幕临时内容在拒绝/超时/切集（上下文变化）/断开后的回收。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/tv_assist/tv_assist_service.dart';
import 'package:kniephos/services/tv_assist/tv_assist_types.dart';

import 'test_support.dart';

const String _srt =
    '1\n'
    '00:00:01,000 --> 00:00:03,000\n'
    '第一句字幕\n'
    '\n'
    '2\n'
    '00:00:04,000 --> 00:00:06,000\n'
    '第二句字幕\n';

const String _vtt =
    'WEBVTT\n'
    '\n'
    '00:00:01.000 --> 00:00:03.000\n'
    'Hello subtitle\n';

const String _ass =
    '[Script Info]\n'
    'Title: demo\n'
    '\n'
    '[Events]\n'
    'Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,你好\n';

Map<String, dynamic> _liveParams({
  String url = 'https://live.example.com/list.m3u8?from=phone',
}) => <String, dynamic>{'url': url, 'name': '测试直播源'};

Map<String, dynamic> _epgParams({
  String url = 'https://epg.example.com/xmltv.xml',
}) => <String, dynamic>{'url': url, 'name': '测试节目单'};

Map<String, dynamic> _subtitleParams({
  String name = 'episode.srt',
  String content = _srt,
  String? language = 'zh',
}) => <String, dynamic>{
  'name': name,
  'content': content,
  'language': ?language,
};

Map<String, dynamic> _pushParams({
  String url = 'https://media.example.com/ep01.mp4',
  String title = '第 1 集',
  String episodeName = '第1集',
  int positionMs = 12000,
}) => <String, dynamic>{
  'url': url,
  'title': title,
  'episodeName': episodeName,
  'positionMs': positionMs,
};

void main() {
  group('核对码与订阅状态', () {
    test('核对码在申请/状态/批准后一致，与短码和令牌分开；订阅状态实时刷新', () async {
      final clock = FakeClock();
      var hasSub = false;
      final service = await startAssist(
        clock: clock,
        hasSubscriptionProvider: () => hasSub,
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);

      expect(service.state.hasSubscription, isFalse);
      final pairing = service.pairing!;
      final applied = await client.apply(
        requestId: 'op-pair-1',
        secret: pairing.secret,
      );
      expect(applied.status, 200);
      final payload = Map<String, dynamic>.from(applied.map['payload'] as Map);
      final verifyCode = payload['verifyCode'] as String;
      expect(verifyCode, matches(RegExp(r'^\d{6}$')));
      expect(verifyCode, isNot(pairing.shortCode));
      expect(applied.state['verifyCode'], verifyCode);
      expect(applied.state['hasSubscription'], isFalse);
      final pendingToken = payload['pendingToken'] as String;

      final pending = await service.pendingRequests();
      expect(pending.single.verifyCode, verifyCode);
      final pollPending = await client.getState(pending: pendingToken);
      expect(pollPending.map['pending']['verifyCode'], verifyCode);
      expect(pollPending.state['verifyCode'], verifyCode);
      // 手机只拿到有限状态：不回显配对 secret 或 pendingToken。
      expect(pollPending.text.contains(pairing.secret), isFalse);
      expect(pollPending.text.contains(pendingToken), isFalse);

      await service.approve(pending.single.requestId);
      final exchange = await client.getState(pending: pendingToken);
      final token = exchange.map['sessionToken'] as String;
      expect(exchange.state['verifyCode'], verifyCode);
      expect(exchange.state['hasSubscription'], isFalse);
      expect(service.state.verifyCode, verifyCode);
      expect(service.state.shortCode, isEmpty);

      // 宿主完成订阅导入后刷新：已连接状态即时反映，连接保留。
      hasSub = true;
      service.notifyContextChanged(subscriptionChanged: true);
      final phoneState = await client.getState(token: token);
      expect(phoneState.map['ok'], isTrue);
      expect(phoneState.state['hasSubscription'], isTrue);
      expect(phoneState.state['verifyCode'], verifyCode);
      expect(service.state.hasSubscription, isTrue);
      expect(service.state.phase, TvAssistPhase.connected);
      final pub = await client.getState();
      expect(pub.state['hasSubscription'], isTrue);
      expect(pub.text.contains(verifyCode), isFalse);

      // 脱敏：统计/审计事件不含 secret、短码、核对码、令牌。
      final metricsJson = jsonEncode(service.metrics.toJson());
      for (final value in <String>[
        verifyCode,
        pairing.secret,
        pairing.shortCode,
        pendingToken,
        token,
      ]) {
        expect(metricsJson.contains(value), isFalse);
      }
    });

    test('未注入订阅回调时默认无订阅', () async {
      final service = await startAssist(clock: FakeClock());
      addServiceTearDown(service, const <PhoneClient>[]);
      expect(service.state.hasSubscription, isFalse);
      expect(service.state.toPhoneJson()['hasSubscription'], isFalse);
    });
  });

  group('四类受限操作：pending → 本机批准 → applied', () {
    test('直播/EPG/字幕/播放推送都先回 pending，电视批准后才执行一次', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      final calls = <TvAssistActionCommand>[];
      service.setActionHandler((command) async {
        calls.add(command);
        return TvAssistOperationResult.applied(
          message: '电视已应用 ${command.action.wire}',
          payload: <String, dynamic>{
            'applied': true,
            'changed': 1,
            'removed': 0,
            // 处理器即使误传地址/正文，也不得进入回执。
            'url': 'https://leak.example.com/a.m3u8?secret=1',
            'content': _srt,
          },
        );
      });
      final connected = await pairAndApprove(service, client);

      // 1) 直播源
      final liveBody = actionBody(
        'op-live-1',
        'submitLive',
        params: _liveParams(),
        sessionId: connected.sessionId,
      );
      final live = await client.action(connected.token, liveBody);
      expect(live.status, 200);
      expect(live.map['ok'], isTrue);
      expect(live.map['result'], TvAssistResult.pending);
      expect(live.state['pendingAction'], 'submitLive');
      expect(live.state['pendingRequestId'], 'op-live-1');
      expect(service.state.pendingSinceMs, clock.now.millisecondsSinceEpoch);
      expect(calls, isEmpty);
      final liveSnap = service.pendingOperation!;
      expect(liveSnap.action, TvAssistAction.submitLive);
      expect(liveSnap.live!.url, _liveParams()['url']);
      expect(liveSnap.contentHeld, isFalse);
      final liveTvJson = liveSnap.toTvJson();
      expect(liveTvJson['source'], 'live.example.com');
      expect(liveTvJson['name'], '测试直播源');
      final liveTvText = jsonEncode(liveTvJson);
      expect(liveTvText.contains('from=phone'), isFalse);
      expect(liveTvText.contains('list.m3u8'), isFalse);

      // 待确认期间再提交另一条受限操作 → busy，不覆盖原待确认项。
      final busy = await client.action(
        connected.token,
        actionBody(
          'op-epg-busy',
          'submitEpg',
          params: _epgParams(),
          sessionId: connected.sessionId,
        ),
      );
      expect(busy.map['ok'], isFalse);
      expect(busy.map['reason'], 'busy');
      expect(busy.map['retryable'], isTrue);
      expect(service.metrics.operationPendingBusy, 1);
      expect(service.pendingOperation!.requestId, 'op-live-1');

      // pending 阶段重复同一请求编号：不重复登记，返回原 pending 结果。
      final dupPending = await client.action(connected.token, liveBody);
      expect(dupPending.map['result'], TvAssistResult.pending);
      expect(dupPending.map['payload']['duplicate'], isTrue);
      expect(service.metrics.operationPendingCreated, 1);

      // 电视本机批准 → 处理器只调用一次 → applied 回执。
      final liveReceipt = await service.approveOperation('op-live-1');
      expect(liveReceipt, isNotNull);
      expect(liveReceipt!.ok, isTrue);
      expect(liveReceipt.result, TvAssistResult.applied);
      expect(liveReceipt.message, '电视已应用 submitLive');
      expect(liveReceipt.payload['applied'], isTrue);
      expect(liveReceipt.payload['changed'], 1);
      expect(liveReceipt.payload.containsKey('url'), isFalse);
      expect(liveReceipt.payload.containsKey('content'), isFalse);
      expect(calls, hasLength(1));
      expect(calls.single.action, TvAssistAction.submitLive);
      expect(calls.single.params['url'], _liveParams()['url']);
      expect(calls.single.params['name'], '测试直播源');
      expect(service.pendingOperation, isNull);
      expect(service.state.pendingAction, isEmpty);
      expect(service.state.pendingRequestId, isEmpty);

      // 重复批准不执行第二次。
      expect(await service.approveOperation('op-live-1'), isNull);
      expect(calls, hasLength(1));

      // 手机重复提交同一 requestId → 直接返回最终回执，不再执行。
      final dupApplied = await client.action(connected.token, liveBody);
      expect(dupApplied.map['ok'], isTrue);
      expect(dupApplied.map['result'], TvAssistResult.applied);
      expect(dupApplied.map['payload']['duplicate'], isTrue);
      expect(dupApplied.map['payload']['changed'], 1);
      expect(calls, hasLength(1));
      expect(service.metrics.operationDeduplicated, 1);
      final afterState = await client.getState(token: connected.token);
      expect(afterState.state.containsKey('pendingAction'), isFalse);
      expect(
        service.operationReceipt('op-live-1')!.result,
        TvAssistResult.applied,
      );

      // 2) EPG 地址
      final epg = await client.action(
        connected.token,
        actionBody(
          'op-epg-1',
          'submitEpg',
          params: _epgParams(),
          sessionId: connected.sessionId,
        ),
      );
      expect(epg.map['result'], TvAssistResult.pending);
      final epgSnap = service.pendingOperation!;
      expect(epgSnap.action, TvAssistAction.submitEpg);
      expect(epgSnap.toTvJson()['source'], 'epg.example.com');
      final epgReceipt = await service.approveOperation('op-epg-1');
      expect(epgReceipt!.result, TvAssistResult.applied);
      expect(calls, hasLength(2));
      expect(calls.last.action, TvAssistAction.submitEpg);
      expect(calls.last.params['url'], _epgParams()['url']);

      // 3) 字幕：正文只暂存内存，快照/回执/统计不含正文。
      final subBytes = utf8.encode(_srt).length;
      final sub = await client.action(
        connected.token,
        actionBody(
          'op-sub-1',
          'submitSubtitle',
          params: _subtitleParams(),
          sessionId: connected.sessionId,
        ),
      );
      expect(sub.map['result'], TvAssistResult.pending);
      expect(sub.state['pendingAction'], 'submitSubtitle');
      expect(service.metrics.operationSubtitleTempHeldBytes, subBytes);
      expect(service.metrics.operationSubtitleBytesPeak, subBytes);
      final subSnap = service.pendingOperation!;
      expect(subSnap.isSubtitle, isTrue);
      expect(subSnap.contentHeld, isTrue);
      expect(subSnap.subtitleName, 'episode.srt');
      expect(subSnap.subtitleLanguage, 'zh');
      expect(subSnap.subtitleBytes, subBytes);
      expect(subSnap.subtitlePreview, contains('00:00:01,000'));
      expect(subSnap.params.containsKey('content'), isFalse);
      final subTvText = jsonEncode(subSnap.toTvJson());
      // 电视快照只带前 60 字预览，不含完整正文或正文参数。
      expect(subTvText.contains('subtitlePreview'), isTrue);
      expect(subTvText.contains('第二句字幕'), isFalse);
      expect(subTvText.contains(_srt), isFalse);
      expect(subTvText.contains('"content"'), isFalse);
      expect(calls, hasLength(2));

      final subReceipt = await service.approveOperation('op-sub-1');
      expect(subReceipt!.result, TvAssistResult.applied);
      expect(calls, hasLength(3));
      expect(calls.last.action, TvAssistAction.submitSubtitle);
      expect(calls.last.params['name'], 'episode.srt');
      expect(calls.last.params['language'], 'zh');
      expect(calls.last.params['content'], _srt);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes);
      final receiptText = jsonEncode(subReceipt.toJson());
      expect(receiptText.contains('第一句字幕'), isFalse);
      expect(receiptText.contains(_srt), isFalse);
      final dupSub = await client.action(
        connected.token,
        actionBody(
          'op-sub-1',
          'submitSubtitle',
          params: _subtitleParams(),
          sessionId: connected.sessionId,
        ),
      );
      expect(dupSub.map['result'], TvAssistResult.applied);
      expect(dupSub.map['payload']['duplicate'], isTrue);
      expect(dupSub.text.contains('第一句字幕'), isFalse);
      expect(calls, hasLength(3));

      // 4) 播放推送
      final push = await client.action(
        connected.token,
        actionBody(
          'op-push-1',
          'pushPlayback',
          params: _pushParams(),
          sessionId: connected.sessionId,
        ),
      );
      expect(push.map['result'], TvAssistResult.pending);
      final pushSnap = service.pendingOperation!;
      expect(pushSnap.action, TvAssistAction.pushPlayback);
      final pushTv = pushSnap.toTvJson();
      expect(pushTv['source'], 'media.example.com');
      expect(pushTv['title'], '第 1 集');
      expect(pushTv['episodeName'], '第1集');
      expect(pushTv['positionMs'], 12000);
      final pushReceipt = await service.approveOperation('op-push-1');
      expect(pushReceipt!.result, TvAssistResult.applied);
      expect(calls, hasLength(4));
      expect(calls.last.action, TvAssistAction.pushPlayback);
      expect(calls.last.params['title'], '第 1 集');
      expect(calls.last.params['episodeName'], '第1集');
      expect(calls.last.params['positionMs'], 12000);

      // 统计与审计事件不含任何字幕正文或地址查询串。
      final metricsText = jsonEncode(service.metrics.toJson());
      expect(metricsText.contains('第一句字幕'), isFalse);
      expect(metricsText.contains('from=phone'), isFalse);
      expect(service.metrics.operationRequests, 5); // 4 次通过 + 1 次 busy
      expect(service.metrics.operationPendingCreated, 4);
      expect(service.metrics.operationApplied, 4);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
    });

    test('字幕支持 VTT 与 ASS 文本格式', () async {
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      service.setActionHandler(
        (command) async => TvAssistOperationResult.applied(),
      );
      final connected = await pairAndApprove(service, client);

      final vtt = await client.action(
        connected.token,
        actionBody(
          'op-vtt-1',
          'submitSubtitle',
          params: _subtitleParams(
            name: 'ep.vtt',
            content: _vtt,
            language: 'en',
          ),
          sessionId: connected.sessionId,
        ),
      );
      expect(vtt.map['result'], TvAssistResult.pending);
      expect(
        (await service.approveOperation('op-vtt-1'))!.result,
        TvAssistResult.applied,
      );

      final ass = await client.action(
        connected.token,
        actionBody(
          'op-ass-1',
          'submitSubtitle',
          params: _subtitleParams(
            name: 'ep.ass',
            content: _ass,
            language: null,
          ),
          sessionId: connected.sessionId,
        ),
      );
      expect(ass.map['result'], TvAssistResult.pending);
      expect(
        (await service.approveOperation('op-ass-1'))!.result,
        TvAssistResult.applied,
      );
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
    });
  });

  group('拒绝、失效与过期', () {
    test('电视拒绝/订阅变化失效/待确认超时都产生最终回执并回收字幕暂存', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      var calls = 0;
      service.setActionHandler((command) async {
        calls++;
        return TvAssistOperationResult.applied();
      });
      final connected = await pairAndApprove(service, client);
      final subBytes = utf8.encode(_srt).length;

      // 拒绝
      final rejBody = actionBody(
        'op-rej-1',
        'submitSubtitle',
        params: _subtitleParams(name: 'rej.srt'),
        sessionId: connected.sessionId,
      );
      final rej = await client.action(connected.token, rejBody);
      expect(rej.map['result'], TvAssistResult.pending);
      expect(service.metrics.operationSubtitleTempHeldBytes, subBytes);
      final rejReceipt = await service.rejectOperation('op-rej-1');
      expect(rejReceipt!.ok, isFalse);
      expect(rejReceipt.result, TvAssistResult.rejected);
      expect(rejReceipt.reason, TvAssistRejectReason.unauthorized);
      expect(rejReceipt.message, '电视已拒绝该操作');
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes);
      expect(calls, 0);
      expect(await service.rejectOperation('op-rej-1'), isNull);
      final dupRej = await client.action(connected.token, rejBody);
      expect(dupRej.map['result'], TvAssistResult.rejected);
      expect(dupRej.map['payload']['duplicate'], isTrue);
      expect(calls, 0);

      // 订阅变化失效：连接保留，待确认操作 invalidated，字幕回收
      final invBody = actionBody(
        'op-inv-1',
        'submitSubtitle',
        params: _subtitleParams(name: 'inv.srt'),
        sessionId: connected.sessionId,
      );
      final inv = await client.action(connected.token, invBody);
      expect(inv.map['result'], TvAssistResult.pending);
      service.notifyContextChanged(subscriptionChanged: true);
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes * 2);
      final invReceipt = service.operationReceipt('op-inv-1')!;
      expect(invReceipt.result, TvAssistResult.invalidated);
      expect(invReceipt.reason, TvAssistRejectReason.expired);
      expect(invReceipt.message, '电视内容已更新，待确认操作已失效');
      expect(service.state.phase, TvAssistPhase.connected);
      final dupInv = await client.action(connected.token, invBody);
      expect(dupInv.map['result'], TvAssistResult.invalidated);
      expect(dupInv.map['payload']['duplicate'], isTrue);
      expect(calls, 0);
      expect(await service.approveOperation('op-inv-1'), isNull);

      // 待确认超时（90s）：回执 expired，会话仍保持（空闲上限 10 分钟）
      final expBody = actionBody(
        'op-exp-1',
        'submitSubtitle',
        params: _subtitleParams(name: 'exp.srt'),
        sessionId: connected.sessionId,
      );
      final exp = await client.action(connected.token, expBody);
      expect(exp.map['result'], TvAssistResult.pending);
      clock.advance(const Duration(seconds: 90));
      service.checkExpiry();
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes * 3);
      final expReceipt = service.operationReceipt('op-exp-1')!;
      expect(expReceipt.result, TvAssistResult.expired);
      expect(expReceipt.reason, TvAssistRejectReason.expired);
      expect(service.state.phase, TvAssistPhase.connected);
      final dupExp = await client.action(connected.token, expBody);
      expect(dupExp.map['result'], TvAssistResult.expired);
      expect(dupExp.map['payload']['duplicate'], isTrue);
      expect(await service.approveOperation('op-exp-1'), isNull);
      expect(calls, 0);
      expect(service.metrics.operationExpired, 1);
      expect(service.metrics.operationInvalidated, 1);
      expect(service.metrics.operationRejectedByTv, 1);

      // 过期后同一手机可提交新的受限操作
      final next = await client.action(
        connected.token,
        actionBody(
          'op-next-1',
          'submitLive',
          params: _liveParams(),
          sessionId: connected.sessionId,
        ),
      );
      expect(next.map['result'], TvAssistResult.pending);
      expect(
        (await service.approveOperation('op-next-1'))!.result,
        TvAssistResult.applied,
      );
      expect(calls, 1);
    });

    test('处理器拒绝、抛错与超时都落 rejected 回执且不再执行', () async {
      final service = await startAssist(
        clock: FakeClock(),
        limits: looseLimits(
          maxActionTimeout: const Duration(milliseconds: 150),
        ),
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      var mode = 'reject';
      service.setActionHandler((command) async {
        switch (mode) {
          case 'reject':
            return TvAssistOperationResult.reject(
              reason: TvAssistRejectReason.targetUnavailable,
              message: '当前页面没有直播列表',
              retryable: true,
            );
          case 'throw':
            throw StateError('boom');
          case 'hang':
            await Completer<void>().future;
            return TvAssistOperationResult.applied();
          default:
            return TvAssistOperationResult.applied();
        }
      });
      final connected = await pairAndApprove(service, client);

      final rejBody = actionBody(
        'op-handler-rej',
        'submitLive',
        params: _liveParams(),
        sessionId: connected.sessionId,
      );
      await client.action(connected.token, rejBody);
      var receipt = await service.approveOperation('op-handler-rej');
      expect(receipt!.result, TvAssistResult.rejected);
      expect(receipt.reason, TvAssistRejectReason.targetUnavailable);
      expect(receipt.retryable, isTrue);
      expect(receipt.message, '当前页面没有直播列表');
      final dup = await client.action(connected.token, rejBody);
      expect(dup.map['result'], TvAssistResult.rejected);
      expect(dup.map['reason'], 'targetUnavailable');

      mode = 'throw';
      await client.action(
        connected.token,
        actionBody(
          'op-handler-throw',
          'submitEpg',
          params: _epgParams(),
          sessionId: connected.sessionId,
        ),
      );
      receipt = await service.approveOperation('op-handler-throw');
      expect(receipt!.result, TvAssistResult.rejected);
      expect(receipt.reason, TvAssistRejectReason.internal);
      expect(receipt.retryable, isTrue);
      expect(service.pendingOperation, isNull);

      mode = 'hang';
      await client.action(
        connected.token,
        actionBody(
          'op-handler-hang',
          'pushPlayback',
          params: _pushParams(),
          sessionId: connected.sessionId,
        ),
      );
      receipt = await service.approveOperation('op-handler-hang');
      expect(receipt!.result, TvAssistResult.rejected);
      expect(receipt.reason, TvAssistRejectReason.internal);
      expect(receipt.retryable, isTrue);
      expect(receipt.message, contains('超时'));
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationRejectedByTv, 3);
    });
  });

  group('服务端校验', () {
    test('四类操作拒绝错误协议/格式/目标类型/伪装内容/路径名/超长/多余参数', () async {
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      var calls = 0;
      service.setActionHandler((command) async {
        calls++;
        return TvAssistOperationResult.applied();
      });
      final connected = await pairAndApprove(service, client);

      final cases = <({String action, Map<String, dynamic> params, String why})>[
        // submitLive
        (
          action: 'submitLive',
          params: {'url': 'ftp://live.example.com/a.m3u8'},
          why: 'ftp 协议',
        ),
        (
          action: 'submitLive',
          params: {'url': 'file:///etc/passwd'},
          why: 'file 协议',
        ),
        (
          action: 'submitLive',
          params: {'url': 'http://user:pass@live.example.com/a.m3u8'},
          why: '含账号口令',
        ),
        (
          action: 'submitLive',
          params: {'url': 'https://live.example.com/a.m3u8?token=secret'},
          why: '含令牌查询串',
        ),
        (
          action: 'submitLive',
          params: {'url': 'https://live.example.com/a.exe'},
          why: '目标类型不符',
        ),
        (
          action: 'submitLive',
          params: {'url': 'http://127.0.0.1:19880/assist/state'},
          why: '回环地址',
        ),
        (
          action: 'submitLive',
          params: {'url': 'http://localhost/a.m3u8'},
          why: 'localhost',
        ),
        (
          action: 'submitLive',
          params: {'url': 'http://169.254.1.1/a.m3u8'},
          why: '链路本地',
        ),
        (
          action: 'submitLive',
          params: {'url': 'https://live.example.com/${'a' * 2050}.m3u8'},
          why: '超长 URL',
        ),
        (
          action: 'submitLive',
          params: {'url': 'https://live.example.com/a.m3u8', 'extra': 1},
          why: '多余参数',
        ),
        (
          action: 'submitLive',
          params: {'url': 'https://live.example.com/a.m3u8', 'name': 'a\nb'},
          why: '名称控制字符',
        ),
        (
          action: 'submitLive',
          params: {'url': 'https://live.example.com/a.m3u8', 'name': 'n' * 81},
          why: '名称过长',
        ),
        (action: 'submitLive', params: {'url': 123}, why: 'URL 类型不符'),
        // submitEpg
        (
          action: 'submitEpg',
          params: {'url': 'https://epg.example.com/list.m3u8'},
          why: 'EPG 非 XMLTV',
        ),
        (
          action: 'submitEpg',
          params: {'url': 'https://epg.example.com/file.exe'},
          why: 'EPG 目标类型',
        ),
        (
          action: 'submitEpg',
          params: {'url': 'https://epg.example.com/epg.xml', 'name': 'x' * 81},
          why: 'EPG 名称过长',
        ),
        (
          action: 'submitEpg',
          params: {'url': 'https://epg.example.com/epg.xml?key=1'},
          why: 'EPG 含凭据',
        ),
        (action: 'submitEpg', params: <String, dynamic>{}, why: 'EPG 缺地址'),
        // submitSubtitle
        (
          action: 'submitSubtitle',
          params: {'name': '../ep.srt', 'content': _srt},
          why: '路径穿越',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'a/b.srt', 'content': _srt},
          why: '路径分隔符',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': r'a\b.srt', 'content': _srt},
          why: '反斜杠',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.exe', 'content': _srt},
          why: '非白名单扩展名',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'CON.srt', 'content': _srt},
          why: '系统保留名',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': '.srt', 'content': _srt},
          why: '空基名',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': '.hidden.srt', 'content': _srt},
          why: '点开头',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep:1.srt', 'content': _srt},
          why: '非法字符',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': '${'n' * 129}.srt', 'content': _srt},
          why: '文件名过长',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.srt', 'content': ''},
          why: '空内容',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.srt', 'content': '   \n  '},
          why: '空白内容',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.srt', 'content': 'just text'},
          why: 'SRT 缺时间轴',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.vtt', 'content': _srt},
          why: 'VTT 缺头',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.ass', 'content': '[Script Info]\n[Events]\n'},
          why: 'ASS 缺 Dialogue',
        ),
        (
          action: 'submitSubtitle',
          params: {
            'name': 'ep.srt',
            'content': '1\n00:00:01,000 --> 00:00:03,000\n\u0000bin',
          },
          why: '二进制控制字符',
        ),
        (
          action: 'submitSubtitle',
          params: {
            'name': 'ep.srt',
            'content': '1\n00:00:01,000 --> 00:00:03,000\n\uFFFD',
          },
          why: '错误编码',
        ),
        (
          action: 'submitSubtitle',
          params: {
            'name': 'ep.srt',
            'content': '<html><script>x</script></html>\n1\n00:00:01,000 --> 00:00:03,000\nx',
          },
          why: '网页伪装',
        ),
        (
          action: 'submitSubtitle',
          params: {
            'name': 'ep.srt',
            'content': 'MZfake\n00:00:01,000 --> 00:00:03,000\nx',
          },
          why: '可执行伪装',
        ),
        (
          action: 'submitSubtitle',
          params: {
            'name': 'ep.srt',
            'content': 'PK\u0003\u0004zip\n00:00:01,000 --> 00:00:03,000\nx',
          },
          why: '压缩包伪装',
        ),
        (
          action: 'submitSubtitle',
          params: {
            'name': 'ep.srt',
            'content':
                '1\n00:00:01,000 --> 00:00:03,000\n${'x' * (kTvAssistMaxSubtitleBytes + 8)}',
          },
          why: '超过 256KB',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.srt', 'content': _srt, 'language': 'zh 中文'},
          why: '语言标识非法',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.srt', 'content': _srt, 'extra': 1},
          why: '字幕多余参数',
        ),
        (
          action: 'submitSubtitle',
          params: {'name': 'ep.srt', 'content': 42},
          why: '内容类型不符',
        ),
        // pushPlayback
        (
          action: 'pushPlayback',
          params: {'url': 'https://media.example.com/a.mp4', 'title': ''},
          why: '空标题',
        ),
        (
          action: 'pushPlayback',
          params: {
            'url': 'https://media.example.com/a.mp4',
            'title': 't' * 121,
          },
          why: '标题过长',
        ),
        (
          action: 'pushPlayback',
          params: {'url': 'https://media.example.com/a.mp4', 'title': 't\nb'},
          why: '标题控制字符',
        ),
        (
          action: 'pushPlayback',
          params: {
            'url': 'https://media.example.com/a.mp4',
            'title': 't',
            'positionMs': -1,
          },
          why: '负播放位置',
        ),
        (
          action: 'pushPlayback',
          params: {
            'url': 'https://media.example.com/a.mp4',
            'title': 't',
            'positionMs': '12',
          },
          why: '位置类型不符',
        ),
        (
          action: 'pushPlayback',
          params: {'url': 'https://media.example.com/a.sh', 'title': 't'},
          why: '播放目标类型',
        ),
        (
          action: 'pushPlayback',
          params: {
            'url': 'https://media.example.com/a.mp4',
            'title': 't',
            'episodeName': 'e' * 121,
          },
          why: '剧集名过长',
        ),
        (
          action: 'pushPlayback',
          params: {'url': 'https://media.example.com/a.mp4'},
          why: '缺标题',
        ),
        (
          action: 'pushPlayback',
          params: {
            'url': 'https://media.example.com/a.mp4',
            'title': 't',
            'extra': true,
          },
          why: '推送多余参数',
        ),
      ];

      var index = 0;
      for (final item in cases) {
        final requestId = 'op-bad-${index++}';
        final response = await client.action(
          connected.token,
          actionBody(
            requestId,
            item.action,
            params: item.params,
            sessionId: connected.sessionId,
          ),
        );
        expect(response.status, 200, reason: '${item.why} 应返回 200 拒绝');
        expect(response.map['ok'], isFalse, reason: item.why);
        expect(
          response.map['result'],
          TvAssistResult.rejected,
          reason: item.why,
        );
        expect(response.map['reason'], 'invalidParams', reason: item.why);
        expect(service.pendingOperation, isNull, reason: item.why);
        expect(service.operationReceipt(requestId), isNull, reason: item.why);
      }
      expect(calls, 0);
      expect(service.metrics.operationPendingCreated, 0);
      expect(service.metrics.operationValidationRejected, cases.length);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);

      // 协议版本 1 的四类动作仍被拒绝（不静默降级）。
      final oldProto = await client.action(
        connected.token,
        actionBody(
          'op-old-proto',
          'submitLive',
          params: _liveParams(),
          sessionId: connected.sessionId,
          protocolVersion: '1',
        ),
      );
      expect(oldProto.map['ok'], isFalse);
      expect(oldProto.map['reason'], 'unsupported');
      expect(service.pendingOperation, isNull);
    });

    test('HTTP 字幕体量：字幕可用动作额度，非字幕超 maxBodyBytes 仍 413', () async {
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      service.setActionHandler(
        (command) async => TvAssistOperationResult.applied(),
      );
      final connected = await pairAndApprove(service, client);

      // 约 36KB 的合法 SRT：超过 maxBodyBytes(16KB)，低于 256KB 上限。
      final lines = List<String>.generate(
        400,
        (i) =>
            '${i + 1}\n'
            '00:00:${(i % 60).toString().padLeft(2, '0')},000 --> '
            '00:00:${(i % 60).toString().padLeft(2, '0')},500\n'
            '字幕行 $i 内容内容内容内容内容内容内容内容\n',
      ).join('\n');
      final lineBytes = utf8.encode(lines).length;
      expect(lineBytes, greaterThan(16 * 1024));
      expect(lineBytes, lessThan(kTvAssistMaxSubtitleBytes));

      final ok = await client.action(
        connected.token,
        actionBody(
          'op-http-sub',
          'submitSubtitle',
          params: _subtitleParams(name: 'big.srt', content: lines),
          sessionId: connected.sessionId,
        ),
      );
      expect(ok.status, 200);
      expect(ok.map['result'], TvAssistResult.pending);
      expect(service.metrics.operationSubtitleTempHeldBytes, lineBytes);
      expect(
        (await service.rejectOperation('op-http-sub'))!.result,
        TvAssistResult.rejected,
      );
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);

      // 非字幕动作超过 maxBodyBytes：413 且不登记待确认。
      final bigSearch = await client.action(
        connected.token,
        actionBody(
          'op-http-search',
          'search',
          params: {'query': 'q' * 20000},
          sessionId: connected.sessionId,
        ),
      );
      expect(bigSearch.status, 413);
      expect(bigSearch.map['reason'], 'invalidParams');
      expect(bigSearch.map['message'], '请求内容过大');
      expect(service.pendingOperation, isNull);

      // 字幕正文超过 256KB：200 拒绝 invalidParams，不暂存。
      final over =
          '1\n00:00:01,000 --> 00:00:03,000\n${'x' * (kTvAssistMaxSubtitleBytes + 8)}';
      final tooBig = await client.action(
        connected.token,
        actionBody(
          'op-http-over',
          'submitSubtitle',
          params: _subtitleParams(name: 'over.srt', content: over),
          sessionId: connected.sessionId,
        ),
      );
      expect(tooBig.status, 200);
      expect(tooBig.map['ok'], isFalse);
      expect(tooBig.map['reason'], 'invalidParams');
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationValidationRejected, 1);
    });
  });

  group('会话、档案、权限与上下文复核', () {
    test('切档、撤权、网络变化与电视断开：待确认操作失效、字幕回收、旧令牌不可用', () async {
      Future<void> runCase({
        required String label,
        required String expectReason,
        required void Function(
          void Function() setMember,
          void Function() setAllowed,
          TvAssistService service,
        )
        trigger,
      }) async {
        final clock = FakeClock();
        var member = 'member-1';
        var allowed = true;
        final service = await startAssist(
          clock: clock,
          currentMemberIdProvider: () => member,
          memberAllowedProvider: () => allowed,
        );
        final client = PhoneClient(service.port);
        var calls = 0;
        service.setActionHandler((command) async {
          calls++;
          return TvAssistOperationResult.applied();
        });
        final connected = await pairAndApprove(service, client);
        final body = actionBody(
          'op-$label-1',
          'submitSubtitle',
          params: _subtitleParams(name: '$label.srt'),
          sessionId: connected.sessionId,
        );
        final submitted = await client.action(connected.token, body);
        expect(submitted.map['result'], TvAssistResult.pending, reason: label);
        final subBytes = utf8.encode(_srt).length;
        expect(service.metrics.operationSubtitleTempHeldBytes, subBytes);
        expect(service.pendingOperation, isNotNull, reason: label);

        trigger(() => member = 'member-2', () => allowed = false, service);
        service.checkExpiry();

        expect(service.pendingOperation, isNull, reason: label);
        expect(
          service.metrics.operationSubtitleTempHeldBytes,
          0,
          reason: label,
        );
        expect(
          service.metrics.operationSubtitleTempCleared,
          subBytes,
          reason: label,
        );
        expect(
          await service.approveOperation('op-$label-1'),
          isNull,
          reason: label,
        );
        expect(service.operationReceipt('op-$label-1'), isNull, reason: label);
        expect(calls, 0, reason: label);
        final after = await client.getState(token: connected.token);
        expect(after.map['ok'], isFalse, reason: label);
        expect(after.map['reason'], expectReason, reason: label);
        final resubmit = await client.action(connected.token, body);
        expect(resubmit.map['ok'], isFalse, reason: label);
        expect(resubmit.map['reason'], 'unauthorized', reason: label);
        expect(service.pendingOperation, isNull, reason: label);

        client.close();
        await service.dispose();
      }

      await runCase(
        label: 'member',
        expectReason: 'memberChanged',
        trigger: (setMember, setAllowed, service) => setMember(),
      );
      await runCase(
        label: 'permission',
        expectReason: 'permissionDenied',
        trigger: (setMember, setAllowed, service) => setAllowed(),
      );
      await runCase(
        label: 'network',
        expectReason: 'networkChanged',
        trigger: (setMember, setAllowed, service) =>
            service.notifyContextChanged(reason: 'networkChanged'),
      );
      await runCase(
        label: 'revoke',
        expectReason: 'endedByTv',
        trigger: (setMember, setAllowed, service) {
          unawaited(service.revokeSession());
        },
      );
    });

    test('批准前复核权限与目标页面：不允许时拒绝且不执行、回收字幕', () async {
      final clock = FakeClock();
      var allowOps = true;
      var targetOk = true;
      final service = await startAssist(
        clock: clock,
        allowsActionProvider: (action) =>
            action == TvAssistAction.submitSubtitle ? allowOps : true,
        targetAvailableProvider: (action) =>
            action == TvAssistAction.submitSubtitle ? targetOk : true,
      );
      final client = PhoneClient(service.port);
      addServiceTearDown(service, [client]);
      var calls = 0;
      service.setActionHandler((command) async {
        calls++;
        return TvAssistOperationResult.applied();
      });
      final connected = await pairAndApprove(service, client);
      final subBytes = utf8.encode(_srt).length;

      final permBody = actionBody(
        'op-perm-1',
        'submitSubtitle',
        params: _subtitleParams(name: 'perm.srt'),
        sessionId: connected.sessionId,
      );
      expect(
        (await client.action(connected.token, permBody)).map['result'],
        TvAssistResult.pending,
      );
      allowOps = false;
      final permReceipt = await service.approveOperation('op-perm-1');
      expect(permReceipt!.result, TvAssistResult.rejected);
      expect(permReceipt.reason, TvAssistRejectReason.unauthorized);
      expect(permReceipt.retryable, isFalse);
      expect(calls, 0);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes);

      allowOps = true;
      final targetBody = actionBody(
        'op-target-1',
        'submitSubtitle',
        params: _subtitleParams(name: 'target.srt'),
        sessionId: connected.sessionId,
      );
      expect(
        (await client.action(connected.token, targetBody)).map['result'],
        TvAssistResult.pending,
      );
      targetOk = false;
      final targetReceipt = await service.approveOperation('op-target-1');
      expect(targetReceipt!.result, TvAssistResult.rejected);
      expect(targetReceipt.reason, TvAssistRejectReason.targetUnavailable);
      expect(targetReceipt.retryable, isTrue);
      expect(calls, 0);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes * 2);
      final dup = await client.action(connected.token, targetBody);
      expect(dup.map['result'], TvAssistResult.rejected);
      expect(dup.map['reason'], 'targetUnavailable');
      expect(dup.map['payload']['duplicate'], isTrue);
      expect(calls, 0);
      // 恢复目标页面后可正常提交与批准。
      targetOk = true;
      final ok = await client.action(
        connected.token,
        actionBody(
          'op-target-2',
          'submitSubtitle',
          params: _subtitleParams(name: 'ok.srt'),
          sessionId: connected.sessionId,
        ),
      );
      expect(ok.map['result'], TvAssistResult.pending);
      expect(
        (await service.approveOperation('op-target-2'))!.result,
        TvAssistResult.applied,
      );
      expect(calls, 1);
    });

    test('旧手机与换机：换机后旧令牌被拒、旧待确认操作失效且不重复执行', () async {
      final clock = FakeClock();
      final service = await startAssist(clock: clock);
      final phoneA = PhoneClient(service.port);
      final phoneB = PhoneClient(service.port);
      addServiceTearDown(service, [phoneA, phoneB]);
      var calls = 0;
      service.setActionHandler((command) async {
        calls++;
        return TvAssistOperationResult.applied();
      });
      final a = await pairAndApprove(service, phoneA, requestId: 'pair-a');
      final subBytes = utf8.encode(_srt).length;

      final subA = await phoneA.action(
        a.token,
        actionBody(
          'op-old-1',
          'submitSubtitle',
          params: _subtitleParams(name: 'a.srt'),
          sessionId: a.sessionId,
        ),
      );
      expect(subA.map['result'], TvAssistResult.pending);
      expect(service.metrics.operationSubtitleTempHeldBytes, subBytes);

      // 换机：刷新入口 → B 申请 → 电视批准，旧会话被撤销。
      await service.refreshPairing();
      final switchPairing = service.pairing!;
      final bApply = await phoneB.apply(
        requestId: 'pair-b',
        secret: switchPairing.secret,
        phoneLabel: '手机B',
      );
      final bPendingToken =
          (bApply.map['payload'] as Map)['pendingToken'] as String;
      final switchPending = await service.pendingRequests();
      expect(service.isSwitchRequest(switchPending.single.requestId), isTrue);
      await service.approve(switchPending.single.requestId);

      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes);
      expect(service.operationReceipt('op-old-1'), isNull);
      expect(await service.approveOperation('op-old-1'), isNull);

      final bExchange = await phoneB.getState(pending: bPendingToken);
      expect(bExchange.map['ok'], isTrue, reason: bExchange.body);
      final tokenB = bExchange.map['sessionToken'] as String;

      // 旧手机持旧令牌提交受限操作 → 拒绝，不产生待确认、不执行。
      final oldSubmit = await phoneA.action(
        a.token,
        actionBody(
          'op-old-2',
          'submitLive',
          params: _liveParams(),
          sessionId: a.sessionId,
        ),
      );
      expect(oldSubmit.map['ok'], isFalse);
      expect(oldSubmit.map['reason'], 'unauthorized');
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationPendingCreated, 1);

      // 新手机正常提交与批准。
      final newSubmit = await phoneB.action(
        tokenB,
        actionBody(
          'op-new-1',
          'submitLive',
          params: _liveParams(),
          sessionId: a.sessionId,
        ),
      );
      expect(newSubmit.map['result'], TvAssistResult.pending);
      final receipt = await service.approveOperation('op-new-1');
      expect(receipt!.result, TvAssistResult.applied);
      expect(calls, 1);
    });

    test('停止服务或重启时回收字幕暂存并清空待确认', () async {
      final service = await startAssist(clock: FakeClock());
      final client = PhoneClient(service.port);
      service.setActionHandler(
        (command) async => TvAssistOperationResult.applied(),
      );
      final connected = await pairAndApprove(service, client);
      final subBytes = utf8.encode(_srt).length;
      final submitted = await client.action(
        connected.token,
        actionBody(
          'op-stop-1',
          'submitSubtitle',
          params: _subtitleParams(name: 'stop.srt'),
          sessionId: connected.sessionId,
        ),
      );
      expect(submitted.map['result'], TvAssistResult.pending);
      expect(service.metrics.operationSubtitleTempHeldBytes, subBytes);

      await service.stop(reason: 'user');
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
      expect(service.metrics.operationSubtitleTempCleared, subBytes);
      expect(await service.approveOperation('op-stop-1'), isNull);
      expect(service.operationReceipt('op-stop-1'), isNull);
      expect(service.metrics.operationInvalidated, 1);

      await service.start(
        memberId: 'member-1',
        tvName: '客厅电视',
        bindAddress: InternetAddress.loopbackIPv4,
        port: 0,
        hostAddress: '127.0.0.1',
      );
      final restartedClient = PhoneClient(service.port);
      addServiceTearDown(service, [client, restartedClient]);
      final restarted = await restartedClient.getState(token: connected.token);
      expect(restarted.map['ok'], isFalse);
      expect(service.pendingOperation, isNull);
      expect(service.metrics.operationSubtitleTempHeldBytes, 0);
    });
  });
}
