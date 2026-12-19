// MISA-06-01 B：生成脱敏的配对服务证据（真实本机 HTTP + 两个隔离客户端 + 可控时钟）。
//
// 运行：dart run test/tv_assist_service/tv_assist_evidence.dart
// 输出：../evidence/tv-assist-service-evidence.json
// 约束：只记录方法/路径/结果/原因/计数；不写入 secret、短码、令牌、校验码、
//       订阅地址或完整 IP。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/tv_assist/tv_assist_service.dart';
import 'package:kniephos/services/tv_assist/tv_assist_types.dart';

class _Clock {
  DateTime now = DateTime(2026, 12, 18, 12, 0, 0);
  void advance(Duration d) => now = now.add(d);
}

class _Phone {
  _Phone(this.port) : client = HttpClient();
  final int port;
  final HttpClient client;
  final List<Map<String, dynamic>> log = <Map<String, dynamic>>[];

  Future<Map<String, dynamic>> request(
    String method,
    String path, {
    Map<String, String> headers = const <String, String>{},
    Object? body,
    String label = '',
  }) async {
    final req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    headers.forEach((k, v) => req.headers.set(k, v));
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      req.headers.contentType = ContentType(
        'application',
        'json',
        charset: 'utf-8',
      );
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close();
    final text = await utf8.decoder.bind(res).join();
    Map<String, dynamic> json = <String, dynamic>{};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) json = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    final state = json['state'] is Map
        ? Map<String, dynamic>.from(json['state'] as Map)
        : <String, dynamic>{};
    log.add(<String, dynamic>{
      'label': label,
      'method': method,
      'path': path,
      'status': res.statusCode,
      'ok': json['ok'],
      'result': json['result'],
      'reason': json['reason'],
      'retryable': json['retryable'],
      'phase': state['phase'],
      'canControl': state['canControl'],
      'duplicate': json['payload'] is Map
          ? (json['payload'] as Map)['duplicate'] == true
          : false,
    });
    return <String, dynamic>{
      'status': res.statusCode,
      'json': json,
      'state': state,
      'text': text,
    };
  }

  Future<Map<String, dynamic>> state({String? token, String? pending}) =>
      request(
        'GET',
        '/assist/state',
        headers: <String, String>{
          'x-misa-session': ?token,
          'x-misa-pending': ?pending,
        },
        label: token != null
            ? 'state-with-token'
            : (pending != null ? 'state-pending' : 'state-public'),
      );

  Future<Map<String, dynamic>> apply(
    String requestId, {
    String? secret,
    String? shortCode,
    String phoneLabel = 'Pixel 8',
  }) => request(
    'POST',
    '/assist/apply',
    body: <String, dynamic>{
      'protocolVersion': kTvAssistProtocolVersion,
      'requestId': requestId,
      'secret': ?secret,
      'shortCode': ?shortCode,
      'phoneLabel': phoneLabel,
    },
    label: shortCode != null ? 'apply-short-code' : 'apply-qr-secret',
  );

  Future<Map<String, dynamic>> action(
    String token,
    String requestId,
    String action, {
    Map<String, dynamic>? params,
    String sessionId = '',
  }) => request(
    'POST',
    '/assist/action',
    headers: <String, String>{'x-misa-session': token},
    body: <String, dynamic>{
      'protocolVersion': kTvAssistProtocolVersion,
      'requestId': requestId,
      'sessionId': sessionId,
      'action': action,
      'params': ?params,
      'clientTimeMs': 0,
    },
    label: 'action-$action',
  );

  void close() => client.close(force: true);
}

Future<void> generateTvAssistEvidence() async {
  final scenarios = <Map<String, dynamic>>[];
  final sensitive = <String>[];
  final checks = <Map<String, dynamic>>[];
  void check(String name, bool ok) {
    checks.add(<String, dynamic>{'check': name, 'ok': ok});
    if (!ok) throw StateError('check failed: $name');
  }

  // 1) 默认未启动
  final idle = TvAssistService(limits: const TvAssistLimits());
  check('defaultNotRunning', !idle.running && idle.port == 0);
  check('defaultOff', idle.state.phase == TvAssistPhase.off);
  await idle.dispose();
  scenarios.add(<String, dynamic>{
    'name': 'default_not_started',
    'running': false,
    'port': 0,
    'phase': 'off',
  });

  // 2) 扫码申请 → 确认前无操作权 → 批准 → 动作 → 重复下一集
  final clock = _Clock();
  final service = TvAssistService(now: () => clock.now);
  await service.start(
    memberId: 'member-1',
    tvName: '客厅电视',
    bindAddress: InternetAddress.loopbackIPv4,
    port: 0,
    hostAddress: '127.0.0.1',
    assetReader: (name) => name == 'index.html' ? '<html>phone</html>' : '',
  );
  final phoneA = _Phone(service.port);
  final phoneB = _Phone(service.port);
  var executedNextEpisode = 0;
  final executedActions = <String>[];
  service.setActionHandler((command) async {
    if (command.action == TvAssistAction.nextEpisode) executedNextEpisode++;
    executedActions.add(command.action.wire);
    return TvAssistActionOutcome.done(message: '已执行');
  });
  final pairing = service.pairing!;
  sensitive.addAll(<String>[
    pairing.secret,
    pairing.shortCode,
    pairing.sessionId,
  ]);

  final applied = await phoneA.apply('ev-pair-1', secret: pairing.secret);
  final pendingToken =
      (applied['json']['payload'] as Map)['pendingToken'] as String;
  final verifyCode =
      (applied['json']['payload'] as Map)['verifyCode'] as String;
  sensitive.addAll(<String>[pendingToken, verifyCode]);
  final beforeApprove = await phoneA.action(
    pendingToken,
    'ev-early',
    'nextEpisode',
    sessionId: pairing.sessionId,
  );
  check('waitingConfirmNoControl', beforeApprove['json']['ok'] == false);
  check('waitingConfirmExecutedZero', executedNextEpisode == 0);
  final pendingList = await service.pendingRequests();
  final approved = await service.approve(pendingList.first.requestId);
  check('connectedAfterApprove', approved.phase == TvAssistPhase.connected);
  final exchange = await phoneA.state(pending: pendingToken);
  final tokenA = exchange['json']['sessionToken'] as String;
  sensitive.add(tokenA);
  final next1 = await phoneA.action(
    tokenA,
    'ev-next-1',
    'nextEpisode',
    sessionId: pairing.sessionId,
  );
  final next2 = await phoneA.action(
    tokenA,
    'ev-next-1',
    'nextEpisode',
    sessionId: pairing.sessionId,
  );
  check(
    'duplicateNextReturnsOriginal',
    next1['json']['ok'] == true && next2['json']['ok'] == true,
  );
  check(
    'duplicateFlagOnSecond',
    (next2['json']['payload'] as Map)['duplicate'] == true,
  );
  check('duplicateNextExecutedOnce', executedNextEpisode == 1);
  scenarios.add(<String, dynamic>{
    'name': 'scan_pair_once_confirm_and_dedupe',
    'requests': List<Map<String, dynamic>>.from(phoneA.log),
    'tvStateAfterApprove': approved.phase.wire,
    'executedNextEpisode': executedNextEpisode,
    'executedActions': executedActions,
  });

  // 3) 第二手机换机：旧连接不被抢走；批准后旧令牌立即失效
  final steal = await phoneB.apply('ev-steal', secret: 'expired-secret');
  check('secondPhoneCannotSteal', steal['json']['ok'] == false);
  await service.refreshPairing();
  final switchPairing = service.pairing!;
  sensitive.add(switchPairing.secret);
  final bApply = await phoneB.apply(
    'ev-b-1',
    secret: switchPairing.secret,
    phoneLabel: '手机B',
  );
  final bPendingToken =
      (bApply['json']['payload'] as Map)['pendingToken'] as String;
  sensitive.add(bPendingToken);
  final switchPending = await service.pendingRequests();
  final isSwitch = service.isSwitchRequest(switchPending.first.requestId);
  final switchApproved = await service.approve(switchPending.first.requestId);
  final oldTokenTry = await phoneA.action(
    tokenA,
    'ev-old-token',
    'pause',
    sessionId: pairing.sessionId,
  );
  check('oldTokenInvalidAfterSwitch', oldTokenTry['json']['ok'] == false);
  final bExchange = await phoneB.state(pending: bPendingToken);
  final tokenB = bExchange['json']['sessionToken'] as String;
  sensitive.add(tokenB);
  final bAction = await phoneB.action(
    tokenB,
    'ev-b-pause',
    'pause',
    sessionId: pairing.sessionId,
  );
  check('newPhoneWorksAfterSwitch', bAction['json']['ok'] == true);
  scenarios.add(<String, dynamic>{
    'name': 'second_phone_requires_switch_confirm',
    'secondPhoneStealRejected': steal['json']['reason'],
    'switchRequestFlagged': isSwitch,
    'tvPhoneAfterSwitch': switchApproved.phoneLabel,
    'oldTokenRejectedReason': oldTokenTry['json']['reason'],
    'newPhoneActionOk': bAction['json']['ok'],
    'requests': List<Map<String, dynamic>>.from(phoneB.log),
  });

  // 4) 过期：2 分钟配对入口、10 分钟空闲
  final clockExpire = _Clock();
  final expService = TvAssistService(now: () => clockExpire.now);
  await expService.start(
    memberId: 'member-1',
    tvName: '客厅电视',
    bindAddress: InternetAddress.loopbackIPv4,
    port: 0,
    hostAddress: '127.0.0.1',
  );
  final expPhone = _Phone(expService.port);
  final expPairing = expService.pairing!;
  sensitive.add(expPairing.secret);
  clockExpire.advance(kTvAssistScanTtl);
  final expiredEntry = expService.state;
  final lateApply = await expPhone.apply('ev-late', secret: expPairing.secret);
  check('scanEntryExpires', expiredEntry.phase == TvAssistPhase.expired);
  check('lateApplyRejectedExpired', lateApply['json']['reason'] == 'expired');
  await expService.dispose();
  expPhone.close();

  final clockIdle = _Clock();
  final idleService = TvAssistService(now: () => clockIdle.now);
  await idleService.start(
    memberId: 'member-1',
    tvName: '客厅电视',
    bindAddress: InternetAddress.loopbackIPv4,
    port: 0,
    hostAddress: '127.0.0.1',
  );
  final idlePhone = _Phone(idleService.port);
  final idlePairing = idleService.pairing!;
  sensitive.add(idlePairing.secret);
  final idleApply = await idlePhone.apply(
    'ev-idle-pair',
    secret: idlePairing.secret,
  );
  final idlePending =
      (idleApply['json']['payload'] as Map)['pendingToken'] as String;
  sensitive.add(idlePending);
  final idlePendingList = await idleService.pendingRequests();
  await idleService.approve(idlePendingList.first.requestId);
  final idleExchange = await idlePhone.state(pending: idlePending);
  final idleToken = idleExchange['json']['sessionToken'] as String;
  sensitive.add(idleToken);
  clockIdle.advance(kTvAssistIdleTtl);
  final idleState = await idlePhone.state(token: idleToken);
  check(
    'idleExpires',
    idleState['json']['ok'] == false &&
        idleState['json']['reason'] == 'expired',
  );
  scenarios.add(<String, dynamic>{
    'name': 'expiry_scan_and_idle',
    'scanExpiredPhase': expiredEntry.phase.wire,
    'lateApplyReason': lateApply['json']['reason'],
    'idleStateReason': idleState['json']['reason'],
    'idleStatePhase': idleState['state']['phase'],
  });
  await idleService.dispose();
  idlePhone.close();

  // 5) 切档与订阅变化
  var member = 'member-1';
  final ctxClock = _Clock();
  final ctxService = TvAssistService(
    now: () => ctxClock.now,
    currentMemberIdProvider: () => member,
  );
  await ctxService.start(
    memberId: 'member-1',
    tvName: '客厅电视',
    bindAddress: InternetAddress.loopbackIPv4,
    port: 0,
    hostAddress: '127.0.0.1',
  );
  final ctxPhone = _Phone(ctxService.port);
  var ctxExecuted = 0;
  ctxService.setActionHandler((command) async {
    ctxExecuted++;
    return TvAssistActionOutcome.done();
  });
  final ctxPairing = ctxService.pairing!;
  sensitive.add(ctxPairing.secret);
  final ctxApply = await ctxPhone.apply('ev-ctx', secret: ctxPairing.secret);
  final ctxPending =
      (ctxApply['json']['payload'] as Map)['pendingToken'] as String;
  sensitive.add(ctxPending);
  final ctxPendingList = await ctxService.pendingRequests();
  await ctxService.approve(ctxPendingList.first.requestId);
  final ctxExchange = await ctxPhone.state(pending: ctxPending);
  final ctxToken = ctxExchange['json']['sessionToken'] as String;
  sensitive.add(ctxToken);
  final subImport = await ctxPhone.action(
    ctxToken,
    'ev-sub-import',
    'submitImport',
    params: <String, dynamic>{'url': 'https://example.com/list.m3u'},
    sessionId: ctxPairing.sessionId,
  );
  sensitive.add('https://example.com/list.m3u');
  ctxService.notifyContextChanged(subscriptionChanged: true);
  final afterSub = await ctxPhone.state(token: ctxToken);
  check('subscriptionChangeKeepsSession', afterSub['json']['ok'] == true);
  final dupImport = await ctxPhone.action(
    ctxToken,
    'ev-sub-import',
    'submitImport',
    params: <String, dynamic>{'url': 'https://example.com/list.m3u'},
    sessionId: ctxPairing.sessionId,
  );
  check(
    'importDedupedAfterSubscriptionChange',
    (dupImport['json']['payload'] as Map)['duplicate'] == true &&
        ctxExecuted == 1,
  );
  member = 'member-2';
  final afterMemberChange = await ctxPhone.state(token: ctxToken);
  check(
    'memberChangeEndsSession',
    afterMemberChange['json']['ok'] == false &&
        afterMemberChange['json']['reason'] == 'memberChanged',
  );
  scenarios.add(<String, dynamic>{
    'name': 'context_changes',
    'submitImportOk': subImport['json']['ok'],
    'afterSubscriptionChangeOk': afterSub['json']['ok'],
    'duplicateImportAfterSubscriptionChange':
        (dupImport['json']['payload'] as Map)['duplicate'] == true,
    'executedAfterDuplicate': ctxExecuted,
    'memberChangeReason': afterMemberChange['json']['reason'],
    'memberChangePhase': afterMemberChange['state']['phase'],
  });
  await ctxService.dispose();
  ctxPhone.close();

  // 6) 06-02 受限操作：核对码、订阅状态、四类操作 pending/批准/拒绝/失效/过期
  const evSrt =
      '1\n'
      '00:00:01,000 --> 00:00:03,000\n'
      '第一句证据字幕\n';
  final opClock = _Clock();
  var opHasSub = false;
  var opMember = 'member-1';
  final opService = TvAssistService(
    now: () => opClock.now,
    currentMemberIdProvider: () => opMember,
    hasSubscriptionProvider: () => opHasSub,
  );
  await opService.start(
    memberId: 'member-1',
    tvName: '客厅电视',
    bindAddress: InternetAddress.loopbackIPv4,
    port: 0,
    hostAddress: '127.0.0.1',
  );
  final opPhone = _Phone(opService.port);
  final opHandlerCalls = <String>[];
  opService.setActionHandler((command) async {
    opHandlerCalls.add(command.action.wire);
    return TvAssistOperationResult.applied(
      message: '已应用',
      payload: <String, dynamic>{
        'applied': true,
        'changed': 1,
        'removed': 0,
        // 处理器即使误传地址/正文，也不得进入回执或证据。
        'url': 'https://leak.example.com/should-not-leak',
        'content': evSrt,
      },
    );
  });
  final opPairing = opService.pairing!;
  sensitive.add(opPairing.secret);
  final opApply = await opPhone.apply('ev-op-pair', secret: opPairing.secret);
  final opPendingToken =
      (opApply['json']['payload'] as Map)['pendingToken'] as String;
  final opVerify = (opApply['json']['payload'] as Map)['verifyCode'] as String;
  sensitive.addAll(<String>[opPendingToken, opVerify]);
  final opPendingList = await opService.pendingRequests();
  final opVerifyMatches =
      opPendingList.single.verifyCode == opVerify &&
      opVerify != opPairing.shortCode &&
      RegExp(r'^\d{6}$').hasMatch(opVerify);
  check('verifyCodeConsistentAndSeparate', opVerifyMatches);
  await opService.approve(opPendingList.first.requestId);
  final opExchange = await opPhone.state(pending: opPendingToken);
  final opToken = opExchange['json']['sessionToken'] as String;
  sensitive.add(opToken);
  check(
    'connectedVerifyCodeInState',
    opExchange['state']['verifyCode'] == opVerify,
  );
  check(
    'hasSubscriptionInitiallyFalse',
    opExchange['state']['hasSubscription'] == false,
  );
  opHasSub = true;
  opService.notifyContextChanged(subscriptionChanged: true);
  final opSubState = await opPhone.state(token: opToken);
  check(
    'hasSubscriptionRefreshes',
    opSubState['state']['hasSubscription'] == true,
  );
  final opSid = opPairing.sessionId;

  final liveParams = <String, dynamic>{
    'url': 'https://live.example.com/list.m3u8?from=phone',
    'name': '证据直播',
  };
  sensitive.add('from=phone');
  final liveSubmit = await opPhone.action(
    opToken,
    'ev-op-live',
    'submitLive',
    params: liveParams,
    sessionId: opSid,
  );
  final livePending =
      liveSubmit['json']['result'] == 'pending' &&
      liveSubmit['state']['pendingAction'] == 'submitLive' &&
      liveSubmit['state']['pendingRequestId'] == 'ev-op-live';
  check('livePendingFirst', livePending);
  check('handlerNotCalledBeforeApprove', opHandlerCalls.isEmpty);
  final liveSnap = opService.pendingOperation!;
  final liveSnapJson = liveSnap.toTvJson();
  check(
    'liveSnapshotSanitized',
    liveSnapJson['source'] == 'live.example.com' &&
        !jsonEncode(liveSnapJson).contains('from=phone'),
  );
  final busy = await opPhone.action(
    opToken,
    'ev-op-busy',
    'submitEpg',
    params: <String, dynamic>{'url': 'https://epg.example.com/xmltv.xml'},
    sessionId: opSid,
  );
  check(
    'pendingBusyRejected',
    busy['json']['ok'] == false && busy['json']['reason'] == 'busy',
  );
  final liveDupPending = await opPhone.action(
    opToken,
    'ev-op-live',
    'submitLive',
    params: liveParams,
    sessionId: opSid,
  );
  check(
    'pendingDeduplicated',
    liveDupPending['json']['result'] == 'pending' &&
        (liveDupPending['json']['payload'] as Map)['duplicate'] == true,
  );
  final liveReceipt = await opService.approveOperation('ev-op-live');
  check(
    'liveApprovedOnce',
    liveReceipt != null &&
        liveReceipt.result == 'applied' &&
        opHandlerCalls.length == 1 &&
        liveReceipt.payload['changed'] == 1 &&
        !liveReceipt.payload.containsKey('url'),
  );
  final liveDupApplied = await opPhone.action(
    opToken,
    'ev-op-live',
    'submitLive',
    params: liveParams,
    sessionId: opSid,
  );
  check(
    'appliedReceiptOnDuplicate',
    liveDupApplied['json']['result'] == 'applied' &&
        (liveDupApplied['json']['payload'] as Map)['duplicate'] == true &&
        opHandlerCalls.length == 1,
  );

  final epgSubmit = await opPhone.action(
    opToken,
    'ev-op-epg',
    'submitEpg',
    params: <String, dynamic>{'url': 'https://epg.example.com/xmltv.xml'},
    sessionId: opSid,
  );
  check('epgPending', epgSubmit['json']['result'] == 'pending');
  final epgReceipt = await opService.approveOperation('ev-op-epg');
  check(
    'epgApproved',
    epgReceipt != null &&
        epgReceipt.result == 'applied' &&
        opHandlerCalls.length == 2,
  );

  final subBytes = utf8.encode(evSrt).length;
  final subParams = <String, dynamic>{
    'name': 'ev.srt',
    'content': evSrt,
    'language': 'zh',
  };
  sensitive.addAll(<String>[evSrt, '第一句证据字幕']);
  final subSubmit = await opPhone.action(
    opToken,
    'ev-op-sub',
    'submitSubtitle',
    params: subParams,
    sessionId: opSid,
  );
  final subHeld = opService.metrics.operationSubtitleTempHeldBytes;
  final subSnap = opService.pendingOperation!;
  final subSnapText = jsonEncode(subSnap.toTvJson());
  check(
    'subtitlePendingHeld',
    subSubmit['json']['result'] == 'pending' &&
        subHeld == subBytes &&
        subSnap.contentHeld == true,
  );
  check(
    'subtitleSnapshotNoBody',
    !subSnap.params.containsKey('content') &&
        !subSnapText.contains(evSrt) &&
        !subSnapText.contains('"content"'),
  );
  final subReceipt = await opService.approveOperation('ev-op-sub');
  check(
    'subtitleApprovedAndCleared',
    subReceipt != null &&
        subReceipt.result == 'applied' &&
        opService.metrics.operationSubtitleTempHeldBytes == 0 &&
        opService.metrics.operationSubtitleTempCleared == subBytes &&
        opHandlerCalls.length == 3,
  );
  check(
    'subtitleReceiptNoBody',
    !jsonEncode(subReceipt!.toJson()).contains('第一句证据字幕') &&
        !jsonEncode(subReceipt.toJson()).contains(evSrt),
  );

  final pushSubmit = await opPhone.action(
    opToken,
    'ev-op-push',
    'pushPlayback',
    params: <String, dynamic>{
      'url': 'https://media.example.com/ep01.mp4',
      'title': '第 1 集',
      'episodeName': '第1集',
      'positionMs': 12000,
    },
    sessionId: opSid,
  );
  check('pushPending', pushSubmit['json']['result'] == 'pending');
  final pushReceipt = await opService.approveOperation('ev-op-push');
  check(
    'pushApproved',
    pushReceipt != null &&
        pushReceipt.result == 'applied' &&
        opHandlerCalls.length == 4,
  );

  await opPhone.action(
    opToken,
    'ev-op-rej',
    'submitSubtitle',
    params: <String, dynamic>{'name': 'rej.srt', 'content': evSrt},
    sessionId: opSid,
  );
  final rejReceipt = await opService.rejectOperation('ev-op-rej');
  check(
    'rejectedAndCleared',
    rejReceipt != null &&
        rejReceipt.result == 'rejected' &&
        opService.metrics.operationSubtitleTempHeldBytes == 0,
  );

  await opPhone.action(
    opToken,
    'ev-op-inv',
    'submitSubtitle',
    params: <String, dynamic>{'name': 'inv.srt', 'content': evSrt},
    sessionId: opSid,
  );
  opService.notifyContextChanged(subscriptionChanged: true);
  final invReceipt = opService.operationReceipt('ev-op-inv');
  check(
    'invalidatedAndCleared',
    invReceipt != null &&
        invReceipt.result == 'invalidated' &&
        opService.metrics.operationSubtitleTempHeldBytes == 0 &&
        opService.state.phase == TvAssistPhase.connected,
  );

  await opPhone.action(
    opToken,
    'ev-op-exp',
    'submitSubtitle',
    params: <String, dynamic>{'name': 'exp.srt', 'content': evSrt},
    sessionId: opSid,
  );
  opClock.advance(const Duration(seconds: 90));
  opService.checkExpiry();
  final expReceipt = opService.operationReceipt('ev-op-exp');
  check(
    'expiredAndCleared',
    expReceipt != null &&
        expReceipt.result == 'expired' &&
        opService.metrics.operationSubtitleTempHeldBytes == 0 &&
        opService.state.phase == TvAssistPhase.connected,
  );

  final badLive = await opPhone.action(
    opToken,
    'ev-op-bad-live',
    'submitLive',
    params: <String, dynamic>{'url': 'file:///etc/passwd'},
    sessionId: opSid,
  );
  final badSub = await opPhone.action(
    opToken,
    'ev-op-bad-sub',
    'submitSubtitle',
    params: <String, dynamic>{'name': '../evil.srt', 'content': evSrt},
    sessionId: opSid,
  );
  final badPush = await opPhone.action(
    opToken,
    'ev-op-bad-push',
    'pushPlayback',
    params: <String, dynamic>{
      'url': 'https://media.example.com/a.sh',
      'title': 't',
    },
    sessionId: opSid,
  );
  check(
    'validationRejectedSamples',
    badLive['json']['reason'] == 'invalidParams' &&
        badSub['json']['reason'] == 'invalidParams' &&
        badPush['json']['reason'] == 'invalidParams' &&
        opService.pendingOperation == null,
  );

  await opPhone.action(
    opToken,
    'ev-op-mem',
    'submitSubtitle',
    params: <String, dynamic>{'name': 'mem.srt', 'content': evSrt},
    sessionId: opSid,
  );
  opMember = 'member-2';
  opService.checkExpiry();
  final memState = await opPhone.state(token: opToken);
  check(
    'memberChangeClearsPending',
    opService.pendingOperation == null &&
        opService.metrics.operationSubtitleTempHeldBytes == 0 &&
        memState['json']['ok'] == false &&
        memState['json']['reason'] == 'memberChanged',
  );

  scenarios.add(<String, dynamic>{
    'name': 'restricted_operations_pending_confirm_receipts',
    'verifyCodeConsistent': opVerifyMatches,
    'hasSubscriptionRefreshed': opSubState['state']['hasSubscription'] == true,
    'livePending': livePending,
    'liveDuplicateWhilePending':
        (liveDupPending['json']['payload'] as Map)['duplicate'] == true,
    'liveAppliedPayloadKeys':
        (liveReceipt?.payload.keys.toList() ?? const <String>[])..sort(),
    'liveDuplicateAfterApplied': liveDupApplied['json']['result'],
    'handlerCalls': opHandlerCalls,
    'subtitleBytesHeldThenCleared': <String, dynamic>{
      'bytes': subBytes,
      'peak': opService.metrics.operationSubtitleBytesPeak,
      'clearedTotal': opService.metrics.operationSubtitleTempCleared,
      'heldNow': opService.metrics.operationSubtitleTempHeldBytes,
    },
    'receiptStages': <String, dynamic>{
      'applied': <String>[
        liveReceipt!.result,
        epgReceipt!.result,
        subReceipt.result,
        pushReceipt!.result,
      ],
      'rejected': rejReceipt!.result,
      'invalidated': invReceipt!.result,
      'expired': expReceipt!.result,
    },
    'validationRejectedReasons': <String>[
      badLive['json']['reason'] as String,
      badSub['json']['reason'] as String,
      badPush['json']['reason'] as String,
    ],
    'memberChangeReason': memState['json']['reason'],
    'requests': List<Map<String, dynamic>>.from(opPhone.log),
    'metrics': <String, dynamic>{
      'operationRequests': opService.metrics.operationRequests,
      'operationValidationRejected':
          opService.metrics.operationValidationRejected,
      'operationPendingCreated': opService.metrics.operationPendingCreated,
      'operationPendingBusy': opService.metrics.operationPendingBusy,
      'operationApplied': opService.metrics.operationApplied,
      'operationRejectedByTv': opService.metrics.operationRejectedByTv,
      'operationExpired': opService.metrics.operationExpired,
      'operationInvalidated': opService.metrics.operationInvalidated,
      'operationDeduplicated': opService.metrics.operationDeduplicated,
      'operationSubtitleBytesPeak':
          opService.metrics.operationSubtitleBytesPeak,
      'operationSubtitleTempCleared':
          opService.metrics.operationSubtitleTempCleared,
      'operationSubtitleTempHeldBytes':
          opService.metrics.operationSubtitleTempHeldBytes,
    },
  });
  final opMetricsText = jsonEncode(opService.metrics.toJson());
  for (final value in <String>[
    opVerify,
    opToken,
    opPendingToken,
    evSrt,
    '第一句证据字幕',
    'from=phone',
  ]) {
    check(
      'operationMetricsHasNoSensitiveValue',
      !opMetricsText.contains(value),
    );
  }
  check('operationMetricsNoLocalIp', !opMetricsText.contains('127.0.0.1'));
  await opService.dispose();
  opPhone.close();

  // 7) 停止、重启与端口释放
  final portBefore = service.port;
  await service.stop(reason: 'user');
  check('stoppedReleasesPort', !service.running && service.port == 0);
  final restarted = await service.start(
    memberId: 'member-1',
    tvName: '客厅电视',
    bindAddress: InternetAddress.loopbackIPv4,
    port: portBefore,
    hostAddress: '127.0.0.1',
  );
  final newSecret = service.pairing!.secret;
  sensitive.add(newSecret);
  check(
    'restartSamePort',
    service.port == portBefore && restarted.phase == TvAssistPhase.waitingScan,
  );
  check('restartNewSecret', newSecret != pairing.secret);
  final oldTokenAfterRestart = await phoneA.action(
    tokenA,
    'ev-after-restart',
    'pause',
    sessionId: pairing.sessionId,
  );
  check(
    'oldTokenInvalidAfterRestart',
    oldTokenAfterRestart['json']['ok'] == false,
  );
  scenarios.add(<String, dynamic>{
    'name': 'stop_restart_release_port',
    'portBefore': portBefore,
    'portAfterRestart': service.port,
    'restartedPhase': restarted.phase.wire,
    'newSecretDifferent': newSecret != pairing.secret,
    'oldTokenAfterRestartReason': oldTokenAfterRestart['json']['reason'],
  });

  // 7) 脱敏检查
  final metricsJson = jsonEncode(service.metrics.toJson());
  final allLogsJson = jsonEncode(scenarios);
  for (final value in sensitive) {
    check('metricsHasNoSecretValue', !metricsJson.contains(value));
    check('evidenceLogsHaveNoSecretValue', !allLogsJson.contains(value));
  }
  check('metricsHasNoLocalIp', !metricsJson.contains('127.0.0.1'));

  phoneA.close();
  phoneB.close();
  await service.dispose();

  final evidence = <String, dynamic>{
    'round': 'MISA-06-02',
    'rounds': <String>['MISA-06-01', 'MISA-06-02'],
    'role': 'B',
    'protocolVersion': kTvAssistProtocolVersion,
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'transport': 'real local HTTP (127.0.0.1 loopback) + two isolated HttpClient clients',
    'clock': 'injected controllable clock; durations scanTtl=120000ms idleTtl=600000ms sessionTtl=1800000ms pendingOperationTtl=90000ms',
    'sanitized': true,
    'excludedFromEvidence': <String>[
      'pairing secret',
      'short code',
      'session token',
      'pending token',
      'verify code',
      'import candidate URL',
      'live/EPG/playback URL and query string',
      'subtitle body and full file content',
      'full IP address',
    ],
    'scenarios': scenarios,
    'checks': checks,
    'metrics': service.metrics.toJson(),
    'actualExecutionCounts': <String, dynamic>{
      'nextEpisodeExecuted': executedNextEpisode,
      'executedActions': executedActions,
      'deduplicatedRequests': service.metrics.actionsDeduplicated,
    },
    'environmentLimits': <String>[
      '真实手机扫码与跨设备局域网访问需 A 在联合验收中接入电视页面后验证；本轮为回环地址真实 HTTP + 两个隔离客户端。',
      '公网来源地址被拒逻辑通过回环绑定限制与私网判定实现；本机无法伪造公网源地址，未做公网来源实测。',
      'Web 预览降级桩通过静态分析验证（不启动真实监听）。',
      '四类受限操作只做服务端校验、待确认与回执；实际导入/替换直播、EPG、字幕与播放推送由 A 的电视宿主在批准后执行。',
    ],
  };
  final envDir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
  final outDir = Directory(
    (envDir != null && envDir.isNotEmpty) ? envDir : '../evidence',
  );
  if (!outDir.existsSync()) outDir.createSync(recursive: true);
  final outFile = File('${outDir.path}/tv-assist-service-evidence.json');
  outFile.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(evidence),
    encoding: utf8,
  );
  stdout.writeln(
    'wrote ${outFile.path} (${checks.length} checks, ${scenarios.length} scenarios)',
  );
}
