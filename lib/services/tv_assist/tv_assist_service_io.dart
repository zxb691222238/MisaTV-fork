// MISA-06-01 / 06-02 手机协助电视：B 的本机短时配对与遥控服务（IO 实现）。
//
// 设计边界：
//   · 只在电视用户主动打开“手机协助”时启动；默认不监听任何端口；
//   · 监听与授权完全独立于 lan_server（同步/设备流转）与播放中继；
//     停止本服务不影响原有同步、流转或播放；
//   · 配对凭据（secret/短码）一次性、短时有效；批准后才发放当前会话令牌；
//   · 手机只提交候选导入地址与限定动作，不接触订阅原文、历史或本地路径；
//   · 导入确认、替换配置、放宽家庭限制、中断其他播放只能由电视本机确认；
//   · 06-02：直播/EPG/字幕/播放推送四类受限操作只做服务端校验与状态流转，
//     收到后先回 `pending`，必须由电视本机批准（approveOperation）才交给宿主
//     执行；同一请求编号只执行一次，回执带原 requestId；字幕正文只暂存内存，
//     拒绝/超时/切集/断开即回收；
//   · 凭据、令牌、订阅地址、字幕正文不写日志/统计/审计事件。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../models/tv_assist_contract.dart';
import 'tv_assist_types.dart';

/// 手机协助电视服务（IO 平台真实本机 HTTP）。
class TvAssistService {
  TvAssistService({
    DateTime Function()? now,
    this.currentMemberIdProvider,
    this.memberAllowedProvider,
    this.allowsActionProvider,
    this.targetAvailableProvider,
    this.localConfirmRequiredProvider,
    this.hasSubscriptionProvider,
    this.scanTtl = kTvAssistScanTtl,
    this.idleTtl = kTvAssistIdleTtl,
    this.sessionTtl = kTvAssistSessionTtl,
    this.limits = const TvAssistLimits(),
    this.defaultPort = 19880,
    TvAssistServiceMetrics? metrics,
  }) : _now = now ?? DateTime.now,
       metrics = metrics ?? TvAssistServiceMetrics();

  final DateTime Function() _now;

  /// 当前电视档案；与启动时成员不一致时立即结束连接（A 注入 activeViewerId）。
  final String Function()? currentMemberIdProvider;

  /// 当前成员是否仍允许手机协助（A 注入家庭权限/儿童规则）。
  final bool Function()? memberAllowedProvider;

  /// 该动作在当前成员/页面是否允许（例如锁定、儿童档案、无播放器）。
  final bool Function(TvAssistAction action)? allowsActionProvider;

  /// 该动作的目标页面是否可用（不可用时拒绝且不执行）。
  final bool Function(TvAssistAction action)? targetAvailableProvider;

  /// 电视上正显示需要本机确认的对话框（导入确认/替换配置/放宽限制/中断播放）
  /// 时返回 true；此时手机的 confirm 不得穿透，必须由电视遥控器操作。
  final bool Function()? localConfirmRequiredProvider;

  /// 电视是否已有可用订阅（宿主只读回调）；状态读取时实时取值，导入确认后
  /// 宿主调用 [notifyContextChanged] 会触发状态广播，手机随即看到最新值。
  final bool Function()? hasSubscriptionProvider;

  final Duration scanTtl;
  final Duration idleTtl;
  final Duration sessionTtl;
  final TvAssistLimits limits;
  final int defaultPort;
  final TvAssistServiceMetrics metrics;

  Future<TvAssistActionOutcome> Function(TvAssistActionCommand command)?
  _actionHandler;

  void setActionHandler(
    Future<TvAssistActionOutcome> Function(TvAssistActionCommand) handler,
  ) {
    _actionHandler = handler;
  }

  HttpServer? _server;
  Timer? _timer;
  int _port = 0;
  InternetAddress? _boundAddress;
  String _host = '';
  Set<String> _allowedHosts = <String>{};
  String _memberId = '';
  String _tvName = 'MisaTV';
  String Function(String path)? _assetReader;
  String _sessionId = '';

  TvAssistPhase _phase = TvAssistPhase.off;
  String _message = '';
  String _endedReason = '';
  bool _ticking = false;
  bool _disposed = false;

  DateTime? _entryCreatedAt;
  DateTime? _entryExpiresAt;
  String _pairingSecret = '';
  String _shortCode = '';
  int _pairAttempts = 0;

  _PendingRequest? _pending;
  final Map<String, _PendingRequest> _approvedPending =
      <String, _PendingRequest>{};
  _Session? _session;

  /// 当前等待电视本机确认的受限操作（直播/EPG/字幕/播放推送，最多一条）。
  _PendingOperation? _pendingOperation;

  /// 本会话内受限操作的完成回执（按 requestId，仅内存，不含字幕正文）。
  final Map<String, _OperationReceipt> _receipts =
      <String, _OperationReceipt>{};

  final Map<String, _DedupeEntry> _dedupe = <String, _DedupeEntry>{};
  final Map<String, _HoldState> _holds = <String, _HoldState>{};
  final List<DateTime> _sessionActionTimes = <DateTime>[];

  final Map<String, List<DateTime>> _ipRequests = <String, List<DateTime>>{};
  final Map<String, List<DateTime>> _ipPairFailures =
      <String, List<DateTime>>{};

  Future<void> _queueTail = Future<void>.value();
  int _queued = 0;
  int _generation = 0;

  /// 会话代号：每次批准新手机连接、结束/过期连接或停止监听都会递增。
  /// 宿主据此把异步流程（订阅导入确认、受限操作确认）绑定到发起时的连接，
  /// 换机/断开/超时后旧确认自动失效；不进入协议 JSON。
  int _sessionEpoch = 0;

  final StreamController<TvAssistSessionState> _statesController =
      StreamController<TvAssistSessionState>.broadcast();

  final Random _random = Random.secure();

  bool get running => _server != null;
  int get port => _port;
  String get tvName => _tvName;

  /// 当前连接代号（仅进程内宿主使用，不写入协议或日志）。
  int get sessionEpoch => _sessionEpoch;

  /// 当前状态；读取时按可控时钟结算过期。
  TvAssistSessionState get state {
    _tick();
    return _buildState();
  }

  /// 状态变化流（电视面板/宿主监听）。
  Stream<TvAssistSessionState> get states => _statesController.stream;

  /// 当前有效的配对入口（二维码 secret 只在此返回，不进入状态 JSON 或日志）。
  TvAssistPairingInfo? get pairing {
    _tick();
    final exp = _entryExpiresAt;
    if (exp == null || _pairingSecret.isEmpty) return null;
    if (_phase != TvAssistPhase.waitingScan &&
        _phase != TvAssistPhase.connected) {
      return null;
    }
    if (!_now().isBefore(exp)) return null;
    return TvAssistPairingInfo(
      sessionId: _sessionId,
      secret: _pairingSecret,
      pairingUrl: pairingUrl,
      shortCode: _shortCode,
      expiresAtMs: exp.millisecondsSinceEpoch,
      tvName: _tvName,
    );
  }

  /// 手机浏览器可直接打开的配对入口地址（页面内从 URL fragment 读取一次性
  /// secret；fragment 不随 HTTP 请求发送，不进入访问日志）。
  String? get qrEntryUrl {
    final info = pairing;
    if (info == null) return null;
    return '${info.pairingUrl}#session=${info.sessionId}&secret=${info.secret}';
  }

  String get pairingUrl => _port > 0 ? 'http://$_host:$_port/assist/' : '';

  /// 启动监听并生成一次性配对入口。端口被占用时回落到临时端口。
  Future<TvAssistSessionState> start({
    required String memberId,
    required String tvName,
    String Function(String path)? assetReader,
    InternetAddress? bindAddress,
    int? port,
    String? hostAddress,
  }) async {
    final member = memberId.trim();
    if (member.isEmpty) {
      throw ArgumentError.value(memberId, 'memberId', '必须指定当前成员');
    }
    if (_disposed) throw StateError('服务已释放');
    if (_server != null) {
      await stop(reason: 'restart');
    }
    _memberId = member;
    _tvName = tvName.trim().isEmpty ? 'MisaTV' : tvName.trim();
    _assetReader = assetReader;
    final address = bindAddress ?? InternetAddress.anyIPv4;
    final wantPort = port ?? defaultPort;
    HttpServer server;
    try {
      server = await HttpServer.bind(address, wantPort);
    } on SocketException {
      if (wantPort == 0) rethrow;
      server = await HttpServer.bind(address, 0);
    }
    _server = server;
    _port = server.port;
    _boundAddress = address;
    _host = await _resolveHost(address, hostAddress);
    _allowedHosts = await _resolveAllowedHosts(_host);
    server.listen((request) {
      unawaited(_handle(request));
    }, onError: (_) {});
    _sessionId = 'sess-${_randomHex(6)}';
    _sessionEpoch++;
    _session = null;
    _pending = null;
    _approvedPending.clear();
    _clearPendingOperation();
    _receipts.clear();
    metrics.operationSubtitleTempHeldBytes = 0;
    _dedupe.clear();
    _holds.clear();
    _sessionActionTimes.clear();
    _ipRequests.clear();
    _ipPairFailures.clear();
    _queued = 0;
    _generation = 0;
    _queueTail = Future<void>.value();
    _phase = TvAssistPhase.waitingScan;
    _message = '';
    _endedReason = '';
    _newEntry();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    _emit();
    return _buildState();
  }

  /// 停止监听并作废全部凭据、待确认申请、会话与未执行请求。
  Future<void> stop({String reason = 'user'}) async {
    if (_phase == TvAssistPhase.off && _server == null) return;
    _timer?.cancel();
    _timer = null;
    final server = _server;
    _server = null;
    _port = 0;
    _clearEntry();
    _sessionEpoch++;
    _session = null;
    _pending = null;
    _approvedPending.clear();
    _dropPendingOperation(expired: false);
    _clearPendingOperation();
    _receipts.clear();
    metrics.operationSubtitleTempHeldBytes = 0;
    _dedupe.clear();
    _holds.clear();
    _sessionActionTimes.clear();
    _queued = 0;
    _generation = 0;
    _queueTail = Future<void>.value();
    _phase = TvAssistPhase.ended;
    _endedReason = reason;
    _message = _messageForEndReason(reason);
    _emit();
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    await stop(reason: 'dispose');
    _disposed = true;
    await _statesController.close();
  }

  /// 生成新的配对入口：
  /// · 未连接/已结束/已过期：作废旧申请，回到等待扫码；
  /// · 已连接：保留旧连接，仅生成“换机申请”入口，新手机申请后仍需电视确认，
  ///   批准时先撤销旧连接再切换。
  Future<TvAssistSessionState> refreshPairing() async {
    if (_phase == TvAssistPhase.off) return state;
    _tick();
    if (_phase == TvAssistPhase.connected) {
      _newEntry();
      _message = '';
      _emit();
      return _buildState();
    }
    _pending = null;
    _newEntry();
    _phase = TvAssistPhase.waitingScan;
    _endedReason = '';
    _message = '';
    _emit();
    return _buildState();
  }

  /// 电视查看待确认申请（最多一条；连接中可能是换机申请）。
  Future<List<TvAssistPairRequest>> pendingRequests() async {
    _tick();
    final p = _pending;
    if (p == null) return const <TvAssistPairRequest>[];
    return <TvAssistPairRequest>[
      TvAssistPairRequest(
        requestId: p.requestId,
        sessionId: _sessionId,
        phoneLabel: p.phoneLabel,
        requestedAtMs: p.requestedAt.millisecondsSinceEpoch,
        addressHint: p.addressHint,
        verifyCode: p.verifyCode,
      ),
    ];
  }

  bool isSwitchRequest(String requestId) =>
      _pending != null &&
      _pending!.requestId == requestId &&
      _pending!.switchRequest;

  /// 电视本机批准连接申请；连接中批准换机时先撤销旧连接再发放新令牌。
  Future<TvAssistSessionState> approve(String requestId) async {
    if (_phase == TvAssistPhase.off) return state;
    _tick();
    final p = _pending;
    if (p == null || p.requestId != requestId) return _buildState();
    final member = currentMemberIdProvider?.call() ?? _memberId;
    if (member.isEmpty || member != _memberId) {
      _pending = null;
      _clearEntry();
      _phase = TvAssistPhase.ended;
      _endedReason = 'memberChanged';
      _message = '当前档案已切换，连接申请已失效';
      metrics.memberChanges++;
      _event({
        'type': 'approve',
        'requestId': p.requestId,
        'result': 'rejected',
        'reason': 'memberChanged',
      });
      _emit();
      return _buildState();
    }
    if (memberAllowedProvider != null && memberAllowedProvider!() != true) {
      _pending = null;
      _clearEntry();
      _phase = TvAssistPhase.ended;
      _endedReason = 'permissionDenied';
      _message = '当前档案没有手机协助权限，连接申请已失效';
      metrics.permissionRevokes++;
      _event({
        'type': 'approve',
        'requestId': p.requestId,
        'result': 'rejected',
        'reason': 'permissionDenied',
      });
      _emit();
      return _buildState();
    }
    final now = _now();
    final token = _randomToken(32);
    final hadOldSession = _session != null;
    if (hadOldSession) metrics.revokes++;
    // 新连接接管前，旧会话遗留的待确认操作作废并回收字幕暂存；旧回执清除。
    _dropPendingOperation(expired: false);
    _receipts.clear();
    _dedupe.clear();
    _holds.clear();
    _sessionActionTimes.clear();
    _session = _Session(
      sessionId: _sessionId,
      memberId: member,
      phoneLabel: p.phoneLabel,
      verifyCode: p.verifyCode,
      token: token,
      createdAt: now,
      lastActivityAt: now,
      maxExpiresAt: now.add(sessionTtl),
    );
    _sessionEpoch++;
    p.approved = true;
    p.sessionToken = token;
    p.approvedAt = now;
    _pending = null;
    _approvedPending[p.pendingToken] = p;
    _clearEntry();
    _phase = TvAssistPhase.connected;
    _endedReason = '';
    _message = '';
    metrics.approvals++;
    _event({
      'type': 'approve',
      'requestId': p.requestId,
      'result': 'approved',
      'switchPhone': p.switchRequest,
      'replacedSession': hadOldSession,
    });
    _emit();
    return _buildState();
  }

  /// 电视本机拒绝申请；连接中拒绝换机时旧连接保持不变。
  Future<TvAssistSessionState> reject(String requestId) async {
    if (_phase == TvAssistPhase.off) return state;
    _tick();
    final p = _pending;
    if (p == null || p.requestId != requestId) return _buildState();
    _pending = null;
    metrics.rejections++;
    if (_phase == TvAssistPhase.connected) {
      _clearEntry();
      _message = '';
      _event({
        'type': 'reject',
        'requestId': p.requestId,
        'result': 'rejected',
        'switchPhone': true,
      });
      _emit();
      return _buildState();
    }
    _clearEntry();
    _phase = TvAssistPhase.ended;
    _endedReason = 'rejected';
    _message = '电视已拒绝连接申请，请在电视上刷新配对码';
    _event({
      'type': 'reject',
      'requestId': p.requestId,
      'result': 'rejected',
      'switchPhone': false,
    });
    _emit();
    return _buildState();
  }

  /// 电视结束当前连接/待确认申请（旧令牌立即失效）；监听保留以便刷新配对码。
  Future<TvAssistSessionState> revokeSession({
    String reason = 'endedByTv',
  }) async {
    if (_phase == TvAssistPhase.off) return state;
    _tick();
    if (_phase == TvAssistPhase.waitingScan &&
        _entryExpiresAt == null &&
        _session == null &&
        _pending == null) {
      return _buildState();
    }
    _endSession(reason, _messageForEndReason(reason), expired: false);
    _emit();
    return _buildState();
  }

  /// 宿主通知上下文变化。
  ///
  /// [subscriptionChanged] = true 表示电视刚完成一次订阅导入/提交：保留当前
  /// 手机连接（仅限原成员与仍允许的遥控动作），作废全部旧预览/去重结果与
  /// 排队中的旧请求。其他上下文变化（切档、撤权、换网络、退出等）无法确定
  /// 时直接结束连接与待确认申请。
  void notifyContextChanged({
    String reason = 'contextChanged',
    bool subscriptionChanged = false,
    String? memberId,
  }) {
    if (_phase == TvAssistPhase.off) return;
    _tick();
    if (subscriptionChanged) {
      // 订阅变化：保留当前手机连接与原请求去重记录（重复 ID 仍返回原结果，
      // 不会重复执行）；递增上下文代号，使排队中尚未执行的旧请求在出队时
      // 作废，并清空长按状态（旧页面预览全部失效）。
      _generation++;
      _holds.clear();
      // 订阅变化后旧的待确认操作按旧上下文作废并回收字幕临时内容。
      invalidatePendingOperation(
        reason: 'subscriptionChanged',
        message: '电视内容已更新，待确认操作已失效',
      );
      metrics.contextInvalidations++;
      final s = _session;
      if (s != null && !_sessionContextValid(s, overrideMemberId: memberId)) {
        _endForContext(s);
      }
      _event({'type': 'context', 'result': 'subscriptionChanged'});
      _emit();
      return;
    }
    _endSession(reason, _messageForEndReason(reason), expired: false);
    _event({'type': 'context', 'result': 'ended', 'reason': reason});
    _emit();
  }

  /// 可控时钟测试或宿主定时器调用：结算过期、清理长按与已批准令牌。
  void checkExpiry() => _tick();

  /// 进程内提交手机请求（供 A 的集成测试/宿主调用；HTTP 路径会先校验令牌）。
  Future<TvAssistResponse> submitFromPhone(TvAssistRequest request) async {
    _tick();
    final s = _session;
    if (s == null ||
        _phase != TvAssistPhase.connected ||
        request.sessionId.isEmpty ||
        request.sessionId != s.sessionId) {
      metrics.actionsUnauthorized++;
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unauthorized,
        message: '电视尚未确认连接或连接已结束',
        state: _staleState(),
      );
    }
    if (!_sessionContextValid(s)) {
      _endForContext(s);
      _emit();
      metrics.actionsUnauthorized++;
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unauthorized,
        message: '当前档案或权限已变化，连接已结束',
        state: _staleState(),
      );
    }
    if (request.protocolVersion != kTvAssistProtocolVersion) {
      metrics.actionsRejected++;
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unsupported,
        message: '协议版本不受支持',
        state: _phoneStateForSession(s),
      );
    }
    return _enqueueOrDedupe(s, request);
  }

  // ---------------------------------------------------------------------------
  // 06-02 受限操作：待确认、电视本机批准/拒绝与完成回执
  // ---------------------------------------------------------------------------

  /// 电视面板查看当前待确认的受限操作（脱敏快照；字幕正文不在此对象中）。
  TvAssistPendingOperation? get pendingOperation {
    _tick();
    return _pendingOperation?.snapshot();
  }

  /// 电视本机批准待确认操作：复核会话/档案/权限/上下文后，把动作交给宿主
  /// 处理器执行一次，并生成带原 requestId 的最终回执（applied/rejected）。
  ///
  /// 同一 requestId 只执行一次：批准前已从待确认槽位移除，重复调用返回 null；
  /// 手机重复提交同一 requestId 会直接拿到这份回执而不再次执行。
  Future<TvAssistOperationReceipt?> approveOperation(String requestId) async {
    _tick();
    final op = _pendingOperation;
    if (op == null || op.requestId != requestId) return null;
    final now = _now();
    final session = op.session;
    final expired = !now.isBefore(op.expiresAt);
    final sessionAlive =
        identical(_session, session) &&
        _phase == TvAssistPhase.connected &&
        _sessionContextValid(session);
    if (expired || !sessionAlive) {
      final result = expired
          ? TvAssistResult.expired
          : TvAssistResult.invalidated;
      final reason = expired
          ? TvAssistRejectReason.expired
          : TvAssistRejectReason.unauthorized;
      final message = expired ? '等待电视确认已超时，操作已失效' : '连接已结束或上下文已变化，操作已失效';
      final receipt = _finalizePendingOperation(
        op,
        ok: false,
        result: result,
        reason: reason,
        message: message,
      );
      if (expired) {
        metrics.operationExpired++;
      } else {
        metrics.operationInvalidated++;
      }
      if (identical(_session, session) && !_sessionContextValid(session)) {
        _endForContext(session);
      }
      _event({
        'type': 'operation',
        'requestId': op.requestId,
        'action': op.action.wire,
        'result': result,
        'reason': reason.wire,
      });
      _emit();
      return receipt;
    }
    // 确认前再次核对权限与目标页面；确认后到执行前不再有异步间隙。
    final allows = allowsActionProvider;
    if (allows != null && !allows(op.action)) {
      return _rejectPendingOperation(
        op,
        reason: TvAssistRejectReason.unauthorized,
        message: '当前档案或页面不允许该操作',
        retryable: false,
      );
    }
    final targetAvailable = targetAvailableProvider;
    if (targetAvailable != null && !targetAvailable(op.action)) {
      return _rejectPendingOperation(
        op,
        reason: TvAssistRejectReason.targetUnavailable,
        message: '当前页面不可用，操作未应用',
        retryable: true,
      );
    }
    final handler = _actionHandler;
    if (handler == null) {
      return _rejectPendingOperation(
        op,
        reason: TvAssistRejectReason.unsupported,
        message: '电视尚未接入操作处理',
        retryable: false,
      );
    }
    // 先移出待确认槽位，保证并发/重复批准不会执行第二次。
    _pendingOperation = null;
    session.lastActivityAt = now;
    _sessionActionTimes.add(now);
    TvAssistActionOutcome outcome;
    try {
      outcome = await handler(
        TvAssistActionCommand(
          requestId: op.requestId,
          action: op.action,
          params: Map<String, dynamic>.unmodifiable(op.commandParams()),
        ),
      ).timeout(limits.maxActionTimeout);
    } on TimeoutException {
      outcome = const TvAssistActionOutcome(
        executed: false,
        retryable: true,
        reason: TvAssistRejectReason.internal,
        message: '电视响应超时，操作未应用',
      );
    } catch (_) {
      outcome = const TvAssistActionOutcome(
        executed: false,
        retryable: true,
        reason: TvAssistRejectReason.internal,
        message: '电视处理失败，操作未应用',
      );
    }
    final applied = outcome.executed;
    final rawPayload = outcome is TvAssistOperationResult
        ? outcome.payload
        : const <String, dynamic>{};
    final payload = _sanitizeReceiptPayload(rawPayload);
    final reason = applied
        ? TvAssistRejectReason.none
        : (outcome.reason == TvAssistRejectReason.none
              ? TvAssistRejectReason.internal
              : outcome.reason);
    final overrideResult = outcome is TvAssistOperationResult
        ? outcome.result
        : '';
    final result = applied
        ? (overrideResult == TvAssistResult.accepted
              ? TvAssistResult.accepted
              : TvAssistResult.applied)
        : TvAssistResult.rejected;
    final message = outcome.message.isNotEmpty
        ? outcome.message
        : (applied ? '电视已应用该操作' : '电视未应用该操作');
    final receipt = _finalizePendingOperation(
      op,
      ok: applied,
      result: result,
      reason: reason,
      message: message,
      retryable: applied ? false : outcome.retryable,
      payload: payload,
      store: identical(_session, session),
    );
    if (result == TvAssistResult.accepted) {
      metrics.operationAccepted++;
    } else if (applied) {
      metrics.operationApplied++;
      if (!identical(_session, session)) {
        metrics.operationSessionLostAfterApply++;
      }
    } else {
      metrics.operationRejectedByTv++;
    }
    if (identical(_session, session) && !_sessionContextValid(session)) {
      _endForContext(session);
    }
    _event({
      'type': 'operation',
      'requestId': op.requestId,
      'action': op.action.wire,
      'result': receipt.result,
      'reason': receipt.reason.wire,
    });
    _emit();
    return receipt;
  }

  /// 电视本机拒绝待确认操作：回执 result=rejected，立即回收字幕临时内容。
  Future<TvAssistOperationReceipt?> rejectOperation(
    String requestId, {
    String message = '',
  }) async {
    _tick();
    final op = _pendingOperation;
    if (op == null || op.requestId != requestId) return null;
    return _rejectPendingOperation(
      op,
      reason: TvAssistRejectReason.unauthorized,
      message: message.isNotEmpty ? message : '电视已拒绝该操作',
      retryable: false,
    );
  }

  /// 主动作废当前待确认操作（如订阅/上下文变化）：回执 result=invalidated，
  /// 重复提交同一 requestId 会拿到这份失效回执。
  void invalidatePendingOperation({
    String reason = 'contextChanged',
    String message = '',
  }) {
    if (_phase == TvAssistPhase.off) return;
    _tick();
    final op = _pendingOperation;
    if (op == null) return;
    _finalizePendingOperation(
      op,
      ok: false,
      result: TvAssistResult.invalidated,
      reason: TvAssistRejectReason.expired,
      message: message.isNotEmpty ? message : '上下文已变化，待确认操作已失效',
    );
    metrics.operationInvalidated++;
    _event({
      'type': 'operation',
      'requestId': op.requestId,
      'action': op.action.wire,
      'result': TvAssistResult.invalidated,
      'reason': reason,
    });
    _emit();
  }

  /// 本会话内某请求编号的最终回执（无则返回 null）；不含字幕正文。
  TvAssistOperationReceipt? operationReceipt(String requestId) =>
      _receipts[requestId];

  /// 异步操作（播放推送）在回执已给出 `accepted` 后，收到播放器真实反馈时
  /// 更新同一 requestId 的回执为 applied（已起播）或 rejected（失败）。
  ///
  /// 只更新当前会话内已存在的回执；会话已结束/换机/清除回执时返回 false，
  /// 不新建回执、不触碰待确认槽位。手机重复提交同一编号会拿到更新后的回执。
  bool updateOperationReceipt(
    String requestId, {
    required bool ok,
    required String result,
    String message = '',
    TvAssistRejectReason reason = TvAssistRejectReason.none,
    bool retryable = false,
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) {
    _tick();
    if (_phase != TvAssistPhase.connected) return false;
    final s = _session;
    if (s == null || !_sessionContextValid(s)) return false;
    final existing = _receipts[requestId];
    if (existing == null) return false;
    if (existing.result != TvAssistResult.accepted &&
        existing.result != TvAssistResult.pending) {
      // 已有最终回执（applied/rejected/expired/invalidated）不再改写。
      return false;
    }
    final receipt = TvAssistOperationReceipt(
      requestId: existing.requestId,
      action: existing.action,
      ok: ok,
      result: result,
      reason: ok ? TvAssistRejectReason.none : reason,
      retryable: ok ? false : retryable,
      message: message.isNotEmpty ? message : (ok ? '电视已应用该操作' : '电视未应用该操作'),
      payload: _sanitizeReceiptPayload(payload),
      atMs: _now().millisecondsSinceEpoch,
    );
    _storeReceipt(receipt);
    metrics.operationReceiptUpdated++;
    if (ok) {
      metrics.operationApplied++;
    } else {
      metrics.operationRejectedByTv++;
    }
    _event({
      'type': 'operation',
      'requestId': requestId,
      'action': receipt.action.wire,
      'result': receipt.result,
      'reason': receipt.reason.wire,
      'updated': true,
    });
    _emit();
    return true;
  }

  TvAssistOperationReceipt _rejectPendingOperation(
    _PendingOperation op, {
    required TvAssistRejectReason reason,
    required String message,
    required bool retryable,
  }) {
    final receipt = _finalizePendingOperation(
      op,
      ok: false,
      result: TvAssistResult.rejected,
      reason: reason,
      message: message,
      retryable: retryable,
    );
    metrics.operationRejectedByTv++;
    _event({
      'type': 'operation',
      'requestId': op.requestId,
      'action': op.action.wire,
      'result': TvAssistResult.rejected,
      'reason': reason.wire,
    });
    _emit();
    return receipt;
  }

  // ---------------------------------------------------------------------------
  // 状态与过期
  // ---------------------------------------------------------------------------

  void _newEntry() {
    final now = _now();
    _entryCreatedAt = now;
    _entryExpiresAt = now.add(scanTtl);
    _pairingSecret = _randomToken(24);
    String code;
    do {
      code = (100000 + _random.nextInt(900000)).toString();
    } while (code == _shortCode);
    _shortCode = code;
    _pairAttempts = 0;
  }

  void _clearEntry() {
    _entryCreatedAt = null;
    _entryExpiresAt = null;
    _pairingSecret = '';
    _shortCode = '';
    _pairAttempts = 0;
  }

  bool _sessionContextValid(_Session session, {String? overrideMemberId}) {
    final current = overrideMemberId ?? currentMemberIdProvider?.call();
    if (overrideMemberId != null && overrideMemberId != session.memberId) {
      return false;
    }
    if (currentMemberIdProvider != null && current != session.memberId) {
      return false;
    }
    if (memberAllowedProvider != null && memberAllowedProvider!() != true) {
      return false;
    }
    return true;
  }

  void _endForContext(_Session session) {
    final memberChanged =
        currentMemberIdProvider != null &&
        currentMemberIdProvider!.call() != session.memberId;
    final permission =
        memberAllowedProvider != null && memberAllowedProvider!() != true;
    final reason = memberChanged
        ? 'memberChanged'
        : (permission ? 'permissionDenied' : 'contextChanged');
    final message = memberChanged
        ? '当前档案已切换，连接已结束'
        : (permission ? '当前档案权限已变化，连接已结束' : '上下文已变化，连接已结束');
    _endSession(reason, message, expired: false);
  }

  void _endSession(String reason, String message, {required bool expired}) {
    final hadSession = _session != null;
    final hadPending = _pending != null;
    _sessionEpoch++;
    _session = null;
    _pending = null;
    _approvedPending.clear();
    _dropPendingOperation(expired: expired);
    _receipts.clear();
    _dedupe.clear();
    _holds.clear();
    _sessionActionTimes.clear();
    _clearEntry();
    _phase = expired ? TvAssistPhase.expired : TvAssistPhase.ended;
    _endedReason = reason;
    _message = message;
    if (hadSession || hadPending) {
      switch (reason) {
        case 'expired':
          metrics.expiries++;
        case 'memberChanged':
          metrics.memberChanges++;
        case 'permissionDenied':
          metrics.permissionRevokes++;
        default:
          metrics.revokes++;
      }
    }
    _event({
      'type': 'end',
      'reason': reason,
      'hadSession': hadSession,
      'hadPending': hadPending,
    });
  }

  String _messageForEndReason(String reason) {
    switch (reason) {
      case 'expired':
        return '连接已过期，请重新扫码';
      case 'memberChanged':
        return '当前档案已切换，连接已结束';
      case 'permissionDenied':
        return '当前档案权限已变化，连接已结束';
      case 'networkChanged':
        return '网络已变化，请在电视上刷新配对码后重新连接';
      case 'replacedByNewPhone':
        return '电视已切换为新的手机连接';
      case 'rejected':
        return '电视已拒绝连接申请';
      case 'tvExit':
      case 'dispose':
      case 'user':
        return '手机协助已结束';
      default:
        return '连接已结束，请重新扫码';
    }
  }

  void _tick() {
    if (_ticking) return;
    if (_phase == TvAssistPhase.off) return;
    _ticking = true;
    try {
      final now = _now();
      var changed = false;
      _cleanupHolds(now);
      final pendingOp = _pendingOperation;
      if (pendingOp != null && !now.isBefore(pendingOp.expiresAt)) {
        // 待确认操作超时：作废回执为 expired，并回收字幕临时内容。
        _finalizePendingOperation(
          pendingOp,
          ok: false,
          result: TvAssistResult.expired,
          reason: TvAssistRejectReason.expired,
          message: '等待电视确认已超时，操作已失效',
        );
        metrics.operationExpired++;
        _event({
          'type': 'operation',
          'requestId': pendingOp.requestId,
          'action': pendingOp.action.wire,
          'result': TvAssistResult.expired,
        });
        changed = true;
      }
      _approvedPending.removeWhere((_, p) {
        final at = p.approvedAt;
        return at == null || now.difference(at) > limits.approvedTokenGrace;
      });
      if (_entryExpiresAt != null && !now.isBefore(_entryExpiresAt!)) {
        if (_phase == TvAssistPhase.waitingScan) {
          _clearEntry();
          _phase = TvAssistPhase.expired;
          _endedReason = 'expired';
          _message = '配对码已过期，请在电视上刷新';
          metrics.expiries++;
          _event({'type': 'expire', 'what': 'pairingEntry'});
          changed = true;
        } else if (_phase == TvAssistPhase.waitingConfirm) {
          _pending = null;
          _clearEntry();
          _phase = TvAssistPhase.expired;
          _endedReason = 'expired';
          _message = '等待电视确认已超时，请刷新配对码';
          metrics.expiries++;
          _event({'type': 'expire', 'what': 'pendingRequest'});
          changed = true;
        } else if (_phase == TvAssistPhase.connected) {
          // 换机入口过期：旧连接不受影响。
          _clearEntry();
          changed = true;
        }
      }
      if (_phase == TvAssistPhase.connected) {
        final s = _session;
        if (s == null) {
          _phase = TvAssistPhase.ended;
          _endedReason = 'contextChanged';
          _message = '连接已结束';
          changed = true;
        } else if (!_sessionContextValid(s)) {
          _endForContext(s);
          changed = true;
        } else if (!now.isBefore(s.maxExpiresAt) ||
            !now.isBefore(s.lastActivityAt.add(idleTtl))) {
          _endSession('expired', '连接已过期，请重新扫码', expired: true);
          changed = true;
        }
      }
      if (changed) _emit();
    } finally {
      _ticking = false;
    }
  }

  void _emit() {
    if (_disposed || _statesController.isClosed) return;
    _statesController.add(_buildState());
  }

  bool _hasSubscriptionValue() => hasSubscriptionProvider?.call() == true;

  /// 当前属于 [session] 的待确认操作（仅内存、未过期）。
  _PendingOperation? _pendingOperationFor(_Session session) {
    final op = _pendingOperation;
    if (op == null) return null;
    if (!identical(op.session, session)) return null;
    return op;
  }

  TvAssistSessionState _buildState() {
    final now = _now();
    final hasSub = _hasSubscriptionValue();
    switch (_phase) {
      case TvAssistPhase.off:
        return TvAssistSessionState(
          phase: TvAssistPhase.off,
          tvName: _tvName,
          message: _message,
          hasSubscription: hasSub,
        );
      case TvAssistPhase.waitingScan:
        return TvAssistSessionState(
          phase: TvAssistPhase.waitingScan,
          sessionId: _sessionId,
          memberId: _memberId,
          tvName: _tvName,
          shortCode: _shortCode,
          pairingUrl: pairingUrl,
          createdAtMs: _entryCreatedAt?.millisecondsSinceEpoch ?? 0,
          expiresAtMs: _entryExpiresAt?.millisecondsSinceEpoch ?? 0,
          remainingMs: _remainingMs(_entryExpiresAt, now),
          canControl: false,
          awaitingConfirm: false,
          message: _message,
          hasSubscription: hasSub,
        );
      case TvAssistPhase.waitingConfirm:
        final p = _pending;
        return TvAssistSessionState(
          phase: TvAssistPhase.waitingConfirm,
          sessionId: _sessionId,
          memberId: _memberId,
          tvName: _tvName,
          phoneLabel: p?.phoneLabel ?? '',
          shortCode: '',
          pairingUrl: pairingUrl,
          createdAtMs: _entryCreatedAt?.millisecondsSinceEpoch ?? 0,
          expiresAtMs: _entryExpiresAt?.millisecondsSinceEpoch ?? 0,
          remainingMs: _remainingMs(_entryExpiresAt, now),
          canControl: false,
          awaitingConfirm: true,
          message: _message.isEmpty ? '等待电视确认' : _message,
          hasSubscription: hasSub,
          verifyCode: p?.verifyCode ?? '',
        );
      case TvAssistPhase.connected:
        final s = _session;
        if (s == null) {
          return TvAssistSessionState(
            phase: TvAssistPhase.ended,
            tvName: _tvName,
            message: '连接已结束',
            hasSubscription: hasSub,
          );
        }
        final expiresAt = _sessionExpiresAt(s);
        final pending = _pendingOperationFor(s);
        return TvAssistSessionState(
          phase: TvAssistPhase.connected,
          sessionId: s.sessionId,
          memberId: s.memberId,
          tvName: _tvName,
          phoneLabel: s.phoneLabel,
          shortCode: _entryExpiresAt != null ? _shortCode : '',
          pairingUrl: pairingUrl,
          createdAtMs: s.createdAt.millisecondsSinceEpoch,
          expiresAtMs: expiresAt.millisecondsSinceEpoch,
          remainingMs: _remainingMs(expiresAt, now),
          canControl: true,
          awaitingConfirm: false,
          message: '',
          hasSubscription: hasSub,
          verifyCode: s.verifyCode,
          pendingAction: pending?.action.wire ?? '',
          pendingRequestId: pending?.requestId ?? '',
          pendingSinceMs: pending?.createdAt.millisecondsSinceEpoch ?? 0,
        );
      case TvAssistPhase.ended:
      case TvAssistPhase.expired:
        return TvAssistSessionState(
          phase: _phase,
          sessionId: _sessionId,
          tvName: _tvName,
          message: _message,
          hasSubscription: hasSub,
        );
    }
  }

  DateTime _sessionExpiresAt(_Session s) {
    final idle = s.lastActivityAt.add(idleTtl);
    return s.maxExpiresAt.isBefore(idle) ? s.maxExpiresAt : idle;
  }

  int _remainingMs(DateTime? expiry, DateTime now) {
    if (expiry == null) return 0;
    final diff = expiry.difference(now).inMilliseconds;
    return diff > 0 ? diff : 0;
  }

  TvAssistSessionState _phoneStateForSession(_Session s) {
    final now = _now();
    final expiresAt = _sessionExpiresAt(s);
    final remaining = _remainingMs(expiresAt, now);
    final pending = _pendingOperationFor(s);
    return TvAssistSessionState(
      phase: TvAssistPhase.connected,
      sessionId: s.sessionId,
      memberId: s.memberId,
      tvName: _tvName,
      phoneLabel: s.phoneLabel,
      createdAtMs: s.createdAt.millisecondsSinceEpoch,
      expiresAtMs: expiresAt.millisecondsSinceEpoch,
      remainingMs: remaining,
      canControl: remaining > 0 && _sessionContextValid(s),
      awaitingConfirm: false,
      message: '',
      hasSubscription: _hasSubscriptionValue(),
      verifyCode: s.verifyCode,
      pendingAction: pending?.action.wire ?? '',
      pendingRequestId: pending?.requestId ?? '',
      pendingSinceMs: pending?.createdAt.millisecondsSinceEpoch ?? 0,
    );
  }

  TvAssistSessionState _pendingState(_PendingRequest p) {
    final now = _now();
    final remaining = _remainingMs(p.expiresAt, now);
    return TvAssistSessionState(
      phase: TvAssistPhase.waitingConfirm,
      sessionId: _sessionId,
      tvName: _tvName,
      phoneLabel: p.phoneLabel,
      createdAtMs: p.requestedAt.millisecondsSinceEpoch,
      expiresAtMs: p.expiresAt.millisecondsSinceEpoch,
      remainingMs: remaining,
      canControl: false,
      awaitingConfirm: true,
      message: p.switchRequest ? '等待电视确认更换手机' : '等待电视确认',
      hasSubscription: _hasSubscriptionValue(),
      verifyCode: p.verifyCode,
    );
  }

  TvAssistSessionState _publicState() {
    final now = _now();
    final hasSub = _hasSubscriptionValue();
    switch (_phase) {
      case TvAssistPhase.off:
        return TvAssistSessionState(
          phase: TvAssistPhase.off,
          tvName: _tvName,
          message: _message,
          hasSubscription: hasSub,
        );
      case TvAssistPhase.waitingScan:
        return TvAssistSessionState(
          phase: TvAssistPhase.waitingScan,
          tvName: _tvName,
          remainingMs: _remainingMs(_entryExpiresAt, now),
          canControl: false,
          awaitingConfirm: false,
          hasSubscription: hasSub,
        );
      case TvAssistPhase.waitingConfirm:
        return TvAssistSessionState(
          phase: TvAssistPhase.waitingConfirm,
          tvName: _tvName,
          remainingMs: _remainingMs(_entryExpiresAt, now),
          canControl: false,
          awaitingConfirm: true,
          hasSubscription: hasSub,
        );
      case TvAssistPhase.connected:
        final s = _session;
        return TvAssistSessionState(
          phase: TvAssistPhase.connected,
          tvName: _tvName,
          remainingMs: s == null ? 0 : _remainingMs(_sessionExpiresAt(s), now),
          canControl: false,
          awaitingConfirm: false,
          hasSubscription: hasSub,
        );
      case TvAssistPhase.ended:
      case TvAssistPhase.expired:
        return TvAssistSessionState(
          phase: _phase,
          tvName: _tvName,
          message: _message,
          hasSubscription: hasSub,
        );
    }
  }

  /// 旧令牌/失效凭据返回的状态：不泄露新连接的 sessionId 或可控制状态。
  TvAssistSessionState _staleState() {
    if (_phase == TvAssistPhase.connected) {
      return TvAssistSessionState(
        phase: TvAssistPhase.ended,
        tvName: _tvName,
        message: _staleMessage(),
      );
    }
    final pub = _publicState();
    if (pub.phase == TvAssistPhase.waitingScan ||
        pub.phase == TvAssistPhase.waitingConfirm) {
      return TvAssistSessionState(
        phase: TvAssistPhase.ended,
        tvName: _tvName,
        message: _staleMessage(),
      );
    }
    return pub;
  }

  String _staleMessage() {
    if (_phase == TvAssistPhase.connected) {
      return '连接已结束或已被新手机替换，请重新扫码';
    }
    if (_message.isNotEmpty) return _message;
    return '电视尚未确认连接或连接已结束';
  }

  Map<String, dynamic> _pendingInfo(_PendingRequest p) => {
    'requestId': p.requestId,
    'verifyCode': p.verifyCode,
    'phoneLabel': p.phoneLabel,
    'addressHint': p.addressHint,
    'expiresAtMs': p.expiresAt.millisecondsSinceEpoch,
    'switchPhone': p.switchRequest,
  };

  // ---------------------------------------------------------------------------
  // 配对申请
  // ---------------------------------------------------------------------------

  TvAssistResponse _applyRejected(
    String requestId,
    TvAssistRejectReason reason,
    String message, {
    bool retryable = false,
    TvAssistSessionState? state,
  }) {
    metrics.pairRejected++;
    _event({
      'type': 'pair',
      'requestId': requestId,
      'result': 'rejected',
      'reason': reason.wire,
      'retryable': retryable,
    });
    return TvAssistResponse.rejected(
      requestId: requestId,
      reason: reason,
      retryable: retryable,
      message: message,
      state: state ?? _publicState(),
    );
  }

  TvAssistResponse _apply(
    Map<String, dynamic> body,
    InternetAddress remote,
    String remoteKey,
  ) {
    _tick();
    metrics.pairAttempts++;
    final requestId = (body['requestId'] ?? '').toString().trim();
    final proto = (body['protocolVersion'] ?? '').toString().trim();
    if (proto != kTvAssistProtocolVersion) {
      return _applyRejected(
        requestId,
        TvAssistRejectReason.unsupported,
        '协议版本不受支持',
      );
    }
    final now = _now();
    final failures = _ipPairFailures[remoteKey];
    if (failures != null) {
      failures.removeWhere(
        (t) => now.difference(t) > const Duration(minutes: 1),
      );
      if (failures.length >= limits.ipFailedPairAttempts) {
        metrics.pairRateLimited++;
        return _applyRejected(
          requestId,
          TvAssistRejectReason.busy,
          '尝试次数过多，请稍后再试',
          retryable: true,
        );
      }
    }
    if (_pending != null) {
      return _applyRejected(
        requestId,
        TvAssistRejectReason.busy,
        '已有待电视确认的申请，请稍候',
        retryable: true,
      );
    }
    final entryActive =
        _entryExpiresAt != null &&
        _pairingSecret.isNotEmpty &&
        now.isBefore(_entryExpiresAt!);
    if (!entryActive) {
      if (_phase == TvAssistPhase.connected) {
        return _applyRejected(
          requestId,
          TvAssistRejectReason.unauthorized,
          '当前已有手机连接，请在电视上结束连接后重新扫码',
        );
      }
      if (_phase == TvAssistPhase.expired) {
        return _applyRejected(
          requestId,
          TvAssistRejectReason.expired,
          '配对码已过期，请在电视上刷新',
        );
      }
      return _applyRejected(
        requestId,
        TvAssistRejectReason.unauthorized,
        '配对码已失效，请在电视上刷新',
      );
    }
    final secret = (body['secret'] ?? '').toString().trim();
    final shortCode = (body['shortCode'] ?? '').toString().trim();
    final secretOk =
        secret.isNotEmpty && _constantTimeEquals(secret, _pairingSecret);
    final codeOk =
        shortCode.isNotEmpty && _constantTimeEquals(shortCode, _shortCode);
    if (!secretOk && !codeOk) {
      _pairAttempts++;
      metrics.pairWrongCode++;
      _ipPairFailures.putIfAbsent(remoteKey, () => <DateTime>[]).add(now);
      final exhausted = _pairAttempts >= limits.maxPairAttempts;
      if (exhausted) {
        _clearEntry();
        _phase = TvAssistPhase.expired;
        _endedReason = 'expired';
        _message = '尝试次数过多，请在电视上刷新配对码';
        metrics.expiries++;
        _emit();
      }
      return _applyRejected(
        requestId,
        TvAssistRejectReason.unauthorized,
        exhausted ? '尝试次数过多，请在电视上刷新配对码' : '配对码或短码不正确',
      );
    }
    var phoneLabel = _sanitizeLabel(
      (body['phoneLabel'] ?? '').toString(),
      fallback: '手机浏览器',
    );
    if (phoneLabel.isEmpty) phoneLabel = '手机浏览器';
    final isSwitch = _phase == TvAssistPhase.connected && _session != null;
    final pending = _PendingRequest(
      requestId: 'req-${_randomHex(8)}',
      pendingToken: _randomToken(24),
      phoneLabel: phoneLabel,
      verifyCode: _randomDigits(6),
      addressHint: _maskAddress(remote),
      requestedAt: now,
      expiresAt: _entryExpiresAt!,
      switchRequest: isSwitch,
    );
    _pending = pending;
    // 扫码口令/短码一次性使用：申请提交后立即失效，需电视刷新才能再次使用。
    _pairingSecret = '';
    _shortCode = '';
    _pairAttempts = 0;
    if (!isSwitch) {
      _phase = TvAssistPhase.waitingConfirm;
      _message = '等待电视确认';
    }
    metrics.pairAccepted++;
    if (isSwitch) metrics.switchRequests++;
    _event({
      'type': 'pair',
      'requestId': pending.requestId,
      'result': 'accepted',
      'switchPhone': isSwitch,
      'phoneLabel': phoneLabel,
    });
    _emit();
    return TvAssistResponse.accepted(
      requestId: pending.requestId,
      result: 'accepted',
      message: isSwitch ? '等待电视确认更换手机' : '等待电视确认',
      state: _pendingState(pending),
      payload: <String, dynamic>{
        'pendingToken': pending.pendingToken,
        'verifyCode': pending.verifyCode,
        'phoneLabel': pending.phoneLabel,
        'addressHint': pending.addressHint,
        'expiresAtMs': pending.expiresAt.millisecondsSinceEpoch,
        'tvName': _tvName,
        'switchPhone': isSwitch,
      },
    );
  }

  // ---------------------------------------------------------------------------
  // 动作：鉴权、去重、排队、执行与返回前复核
  // ---------------------------------------------------------------------------

  Future<TvAssistResponse> _enqueueOrDedupe(
    _Session session,
    TvAssistRequest request,
  ) async {
    metrics.actionsReceived++;
    final fingerprint = _fingerprint(request);
    final existing = _dedupe[request.requestId];
    if (existing != null) {
      if (existing.fingerprint != fingerprint) {
        metrics.actionsInvalid++;
        metrics.actionsRejected++;
        return TvAssistResponse.rejected(
          requestId: request.requestId,
          reason: TvAssistRejectReason.invalidParams,
          message: '请求 ID 与先前内容不一致，已拒绝',
          state: _phoneStateForSession(session),
        );
      }
      // 受限操作已产生最终回执（applied/rejected/expired/invalidated）时，
      // 重复提交同一请求编号直接返回该回执，不重复执行。
      final receipt = _receipts[request.requestId];
      if (receipt != null) {
        metrics.operationDeduplicated++;
        _event({
          'type': 'operation',
          'requestId': request.requestId,
          'action': request.action.wire,
          'result': receipt.result,
          'reason': receipt.reason.wire,
          'duplicate': true,
        });
        return _withDuplicate(_receiptResponse(receipt, session));
      }
      final original = await existing.future;
      metrics.actionsDeduplicated++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': original.result,
        'reason': original.reason.wire,
        'executed': original.ok,
        'duplicate': true,
      });
      return _withDuplicate(original);
    }
    if (_queued >= limits.maxQueueDepth) {
      metrics.actionsBusy++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.busy.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.busy,
        retryable: true,
        message: '操作排队已满，请稍后重试',
        state: _phoneStateForSession(session),
      );
    }
    final completer = Completer<TvAssistResponse>();
    final generation = _generation;
    _dedupe[request.requestId] = _DedupeEntry(
      fingerprint: fingerprint,
      future: completer.future,
      generation: generation,
    );
    _trimDedupe();
    _queued++;
    final previous = _queueTail;
    final gate = Completer<void>();
    _queueTail = gate.future;
    unawaited(
      previous.then((_) async {
        try {
          final response = await _executeAction(
            session,
            request,
            generation: generation,
          );
          if (!completer.isCompleted) completer.complete(response);
        } catch (_) {
          if (!completer.isCompleted) {
            completer.complete(
              TvAssistResponse.rejected(
                requestId: request.requestId,
                reason: TvAssistRejectReason.internal,
                retryable: true,
                message: '电视处理失败',
                state: _phoneStateForSession(session),
              ),
            );
          }
        } finally {
          _queued--;
          if (!gate.isCompleted) gate.complete();
        }
      }),
    );
    return completer.future;
  }

  Future<TvAssistResponse> _executeAction(
    _Session session,
    TvAssistRequest request, {
    required int generation,
  }) async {
    _tick();
    if (generation != _generation) {
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.unauthorized.wire,
        'executed': false,
        'staleContext': true,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unauthorized,
        message: '电视内容已更新，旧操作未执行',
        state: _phoneStateForSession(session),
      );
    }
    if (!identical(_session, session) || !_sessionContextValid(session)) {
      if (identical(_session, session)) {
        _endForContext(session);
        _emit();
      }
      metrics.actionsUnauthorized++;
      metrics.actionsRejected++;
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unauthorized,
        message: '连接已结束，操作未执行',
        state: _staleState(),
      );
    }
    if (_isOperationAction(request.action)) metrics.operationRequests++;
    final invalid = _validateParams(request);
    if (invalid != null) {
      if (_isOperationAction(request.action)) {
        metrics.operationValidationRejected++;
      }
      metrics.actionsInvalid++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': invalid.reason.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: invalid.reason,
        message: invalid.message,
        state: _phoneStateForSession(session),
      );
    }
    final holdReject = _checkDirectionHold(request);
    if (holdReject != null) {
      metrics.actionsRejected++;
      if (holdReject.limited) metrics.actionsRepeatLimited++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': holdReject.reason.wire,
        'executed': false,
        'limited': holdReject.limited,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: holdReject.reason,
        retryable: holdReject.retryable,
        message: holdReject.message,
        state: _phoneStateForSession(session),
      );
    }
    final now = _now();
    _sessionActionTimes.removeWhere(
      (t) => now.difference(t) >= const Duration(seconds: 1),
    );
    if (_sessionActionTimes.length >= limits.maxActionsPerSecond) {
      metrics.actionsBusy++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.busy.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.busy,
        retryable: true,
        message: '操作过于频繁，请稍后重试',
        state: _phoneStateForSession(session),
      );
    }
    if (request.action == TvAssistAction.confirm &&
        (localConfirmRequiredProvider?.call() ?? false)) {
      metrics.actionsLocalConfirmBlocked++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.targetUnavailable.wire,
        'executed': false,
        'localConfirmBlocked': true,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.targetUnavailable,
        message: '该确认需在电视上操作，手机不能代为确认',
        state: _phoneStateForSession(session),
      );
    }
    final allows = allowsActionProvider;
    if (allows != null && !allows(request.action)) {
      metrics.actionsRejected++;
      metrics.actionsUnauthorized++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.unauthorized.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unauthorized,
        message: '当前档案或页面不允许该操作',
        state: _phoneStateForSession(session),
      );
    }
    final targetAvailable = targetAvailableProvider;
    if (targetAvailable != null && !targetAvailable(request.action)) {
      metrics.actionsTargetUnavailable++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.targetUnavailable.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.targetUnavailable,
        retryable: true,
        message: '当前页面不可用，操作未执行',
        state: _phoneStateForSession(session),
      );
    }
    final handler = _actionHandler;
    if (handler == null) {
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.unsupported.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unsupported,
        message: '电视尚未接入操作处理',
        state: _phoneStateForSession(session),
      );
    }
    if (_isOperationAction(request.action)) {
      return _submitOperation(session, request);
    }
    session.lastActivityAt = now;
    _sessionActionTimes.add(now);
    TvAssistActionOutcome outcome;
    try {
      outcome = await handler(
        TvAssistActionCommand(
          requestId: request.requestId,
          action: request.action,
          params: Map<String, dynamic>.unmodifiable(request.params),
        ),
      ).timeout(limits.maxActionTimeout);
    } on TimeoutException {
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.internal.wire,
        'executed': false,
        'timeout': true,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.internal,
        retryable: true,
        message: '电视响应超时，请重试',
        state: _phoneStateForSession(session),
      );
    } catch (_) {
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.internal.wire,
        'executed': false,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.internal,
        retryable: true,
        message: '电视处理失败',
        state: _phoneStateForSession(session),
      );
    }
    // 异步结果返回前复核：会话/成员/权限/上下文在等待期间变化时不得按成功返回。
    final contextChanged = generation != _generation;
    final stillActive =
        identical(_session, session) &&
        _sessionContextValid(session) &&
        !contextChanged;
    if (!stillActive) {
      final keptForContextChange =
          contextChanged &&
          identical(_session, session) &&
          _sessionContextValid(session);
      if (!keptForContextChange && identical(_session, session)) {
        _endForContext(session);
        _emit();
      }
      metrics.actionsSessionLostAfterAwait++;
      if (outcome.executed) {
        if (request.action == TvAssistAction.submitImport) {
          metrics.actionsAccepted++;
        } else {
          metrics.actionsExecuted++;
        }
      } else {
        metrics.actionsRejected++;
      }
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'rejected',
        'reason': TvAssistRejectReason.unauthorized.wire,
        'executed': outcome.executed,
        'sessionLostAfterAwait': true,
      });
      return TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unauthorized,
        message: keptForContextChange ? '电视内容已更新，操作结果未生效' : '连接已结束，操作结果未生效',
        state: keptForContextChange
            ? _phoneStateForSession(session)
            : _staleState(),
      );
    }
    session.lastActivityAt = _now();
    if (outcome.executed) {
      _approvedPending.removeWhere((_, p) => p.sessionToken == session.token);
      if (request.action == TvAssistAction.submitImport) {
        metrics.actionsAccepted++;
        _event({
          'type': 'action',
          'requestId': request.requestId,
          'action': request.action.wire,
          'result': 'accepted',
          'reason': TvAssistRejectReason.none.wire,
          'executed': true,
        });
        return TvAssistResponse.accepted(
          requestId: request.requestId,
          result: 'accepted',
          message: outcome.message.isNotEmpty ? outcome.message : '已交给电视预览',
          state: _phoneStateForSession(session),
        );
      }
      metrics.actionsExecuted++;
      _event({
        'type': 'action',
        'requestId': request.requestId,
        'action': request.action.wire,
        'result': 'executed',
        'reason': TvAssistRejectReason.none.wire,
        'executed': true,
      });
      return TvAssistResponse.accepted(
        requestId: request.requestId,
        result: 'executed',
        message: outcome.message,
        state: _phoneStateForSession(session),
      );
    }
    metrics.actionsRejected++;
    final reason = outcome.reason == TvAssistRejectReason.none
        ? TvAssistRejectReason.targetUnavailable
        : outcome.reason;
    if (reason == TvAssistRejectReason.busy) metrics.actionsBusy++;
    _event({
      'type': 'action',
      'requestId': request.requestId,
      'action': request.action.wire,
      'result': 'rejected',
      'reason': reason.wire,
      'executed': false,
      'retryable': outcome.retryable,
    });
    return TvAssistResponse.rejected(
      requestId: request.requestId,
      reason: reason,
      retryable: outcome.retryable,
      message: outcome.message.isNotEmpty
          ? outcome.message
          : _defaultRejectMessage(reason),
      state: _phoneStateForSession(session),
    );
  }

  // ---------------------------------------------------------------------------
  // 06-02 受限操作：提交（只登记待确认）与回执
  // ---------------------------------------------------------------------------

  bool _isOperationAction(TvAssistAction action) =>
      action == TvAssistAction.submitLive ||
      action == TvAssistAction.submitEpg ||
      action == TvAssistAction.submitSubtitle ||
      action == TvAssistAction.pushPlayback;

  /// 受限操作校验通过后只登记为待确认并回 `pending`，绝不直接执行；
  /// 真正应用由电视本机 [approveOperation] 触发。
  Future<TvAssistResponse> _submitOperation(
    _Session session,
    TvAssistRequest request,
  ) async {
    final now = _now();
    final existing = _pendingOperation;
    if (existing != null) {
      final active =
          identical(existing.session, session) &&
          now.isBefore(existing.expiresAt);
      if (active) {
        metrics.operationPendingBusy++;
        metrics.actionsRejected++;
        _event({
          'type': 'operation',
          'requestId': request.requestId,
          'action': request.action.wire,
          'result': 'rejected',
          'reason': TvAssistRejectReason.busy.wire,
        });
        return TvAssistResponse.rejected(
          requestId: request.requestId,
          reason: TvAssistRejectReason.busy,
          retryable: true,
          message: '已有待电视确认的操作，请先处理或稍候',
          state: _phoneStateForSession(session),
        );
      }
      final expired = !now.isBefore(existing.expiresAt);
      final result = expired
          ? TvAssistResult.expired
          : TvAssistResult.invalidated;
      final reason = expired
          ? TvAssistRejectReason.expired
          : TvAssistRejectReason.unauthorized;
      _finalizePendingOperation(
        existing,
        ok: false,
        result: result,
        reason: reason,
        message: expired ? '等待电视确认已超时，操作已失效' : '连接已变化，待确认操作已失效',
      );
      if (expired) {
        metrics.operationExpired++;
      } else {
        metrics.operationInvalidated++;
      }
      _event({
        'type': 'operation',
        'requestId': existing.requestId,
        'action': existing.action.wire,
        'result': result,
        'reason': reason.wire,
      });
    }
    final params = request.params;
    var commandParams = <String, dynamic>{};
    var subtitleName = '';
    var subtitleLanguage = '';
    String? subtitleContent;
    var subtitleBytes = 0;
    var subtitlePreview = '';
    switch (request.action) {
      case TvAssistAction.submitLive:
      case TvAssistAction.submitEpg:
        final url = (params['url'] as String).trim();
        final name = (params['name'] as String?)?.trim() ?? '';
        commandParams = <String, dynamic>{
          'url': url,
          if (name.isNotEmpty) 'name': name,
        };
      case TvAssistAction.submitSubtitle:
        final name = (params['name'] as String).trim();
        final language = (params['language'] as String?)?.trim() ?? '';
        final content = params['content'] as String;
        subtitleName = name;
        subtitleLanguage = language;
        subtitleContent = content;
        subtitleBytes = utf8.encode(content).length;
        subtitlePreview = _subtitlePreview(content);
        commandParams = <String, dynamic>{
          'name': name,
          if (language.isNotEmpty) 'language': language,
        };
      case TvAssistAction.pushPlayback:
        final url = (params['url'] as String).trim();
        final title = (params['title'] as String).trim();
        final episodeName = (params['episodeName'] as String?)?.trim() ?? '';
        final position = params['positionMs'];
        commandParams = <String, dynamic>{
          'url': url,
          'title': title,
          if (episodeName.isNotEmpty) 'episodeName': episodeName,
          if (position is num) 'positionMs': position.toInt(),
        };
      default:
        break;
    }
    final op = _PendingOperation(
      session: session,
      requestId: request.requestId,
      action: request.action,
      phoneLabel: session.phoneLabel,
      params: Map<String, dynamic>.unmodifiable(commandParams),
      createdAt: now,
      expiresAt: now.add(limits.pendingOperationTtl),
      subtitleContent: subtitleContent,
      subtitleBytes: subtitleBytes,
      subtitlePreview: subtitlePreview,
      subtitleName: subtitleName,
      subtitleLanguage: subtitleLanguage,
    );
    _pendingOperation = op;
    session.lastActivityAt = now;
    _sessionActionTimes.add(now);
    if (op.isSubtitle) {
      metrics.operationSubtitleTempHeldBytes += subtitleBytes;
      if (metrics.operationSubtitleTempHeldBytes >
          metrics.operationSubtitleBytesPeak) {
        metrics.operationSubtitleBytesPeak =
            metrics.operationSubtitleTempHeldBytes;
      }
    }
    metrics.operationPendingCreated++;
    _event({
      'type': 'operation',
      'requestId': request.requestId,
      'action': request.action.wire,
      'result': TvAssistResult.pending,
    });
    _emit();
    final label = switch (request.action) {
      TvAssistAction.submitLive => '直播源',
      TvAssistAction.submitEpg => 'EPG 地址',
      TvAssistAction.submitSubtitle => '字幕',
      TvAssistAction.pushPlayback => '播放推送',
      _ => '操作',
    };
    return TvAssistResponse.pending(
      requestId: request.requestId,
      message: '已收到，等待电视本机确认$label',
      state: _phoneStateForSession(session),
      payload: <String, dynamic>{
        'action': request.action.wire,
        'expiresAtMs': op.expiresAt.millisecondsSinceEpoch,
      },
    );
  }

  String _subtitlePreview(String content) {
    final text = content.startsWith('\uFEFF') ? content.substring(1) : content;
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.length <= 60) return flat;
    return '${flat.substring(0, 60)}…';
  }

  /// 把待确认操作结算为最终回执：移出槽位、回收字幕正文、按需保存回执。
  TvAssistOperationReceipt _finalizePendingOperation(
    _PendingOperation op, {
    required bool ok,
    required String result,
    required TvAssistRejectReason reason,
    String message = '',
    bool retryable = false,
    Map<String, dynamic> payload = const <String, dynamic>{},
    bool store = true,
  }) {
    if (identical(_pendingOperation, op)) _pendingOperation = null;
    _releaseSubtitleContent(op);
    final receipt = TvAssistOperationReceipt(
      requestId: op.requestId,
      action: op.action,
      ok: ok,
      result: result,
      reason: reason,
      retryable: retryable,
      message: message,
      payload: payload,
      atMs: _now().millisecondsSinceEpoch,
    );
    if (store) _storeReceipt(receipt);
    return receipt;
  }

  void _storeReceipt(TvAssistOperationReceipt receipt) {
    _receipts[receipt.requestId] = receipt;
    while (_receipts.length > limits.maxReceiptEntries) {
      _receipts.remove(_receipts.keys.first);
    }
  }

  void _releaseSubtitleContent(_PendingOperation op) {
    if (op.subtitleContent == null) return;
    final bytes = op.subtitleBytes;
    op.subtitleContent = null;
    metrics.operationSubtitleTempHeldBytes -= bytes;
    if (metrics.operationSubtitleTempHeldBytes < 0) {
      metrics.operationSubtitleTempHeldBytes = 0;
    }
    metrics.operationSubtitleTempCleared += bytes;
  }

  void _clearPendingOperation() {
    final op = _pendingOperation;
    if (op != null) _releaseSubtitleContent(op);
    _pendingOperation = null;
  }

  /// 连接结束/过期时作废待确认操作（回执不保留：会话已结束）。
  void _dropPendingOperation({required bool expired}) {
    final op = _pendingOperation;
    if (op == null) return;
    final result = expired
        ? TvAssistResult.expired
        : TvAssistResult.invalidated;
    final reason = expired
        ? TvAssistRejectReason.expired
        : TvAssistRejectReason.unauthorized;
    _finalizePendingOperation(
      op,
      ok: false,
      result: result,
      reason: reason,
      message: expired ? '连接已过期，待确认操作已失效' : '连接已结束，待确认操作已失效',
      store: false,
    );
    if (expired) {
      metrics.operationExpired++;
    } else {
      metrics.operationInvalidated++;
    }
    _event({
      'type': 'operation',
      'requestId': op.requestId,
      'action': op.action.wire,
      'result': result,
      'reason': reason.wire,
    });
  }

  TvAssistResponse _receiptResponse(
    TvAssistOperationReceipt receipt,
    _Session session,
  ) {
    return TvAssistResponse(
      requestId: receipt.requestId,
      ok: receipt.ok,
      result: receipt.result,
      reason: receipt.reason,
      retryable: receipt.retryable,
      message: receipt.message,
      state: _phoneStateForSession(session),
      payload: receipt.payload,
    );
  }

  /// 回执摘要只保留脱敏的计数/布尔/短文本；丢弃疑似地址、正文或凭据字段。
  Map<String, dynamic> _sanitizeReceiptPayload(Map<String, dynamic> raw) {
    final out = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key.toString();
      final lower = key.toLowerCase();
      if (lower.contains('content') ||
          lower.contains('url') ||
          lower.contains('token') ||
          lower.contains('secret') ||
          lower.contains('password') ||
          lower.contains('credential')) {
        continue;
      }
      final value = entry.value;
      if (value is num || value is bool) {
        out[key] = value;
      } else if (value is String) {
        final text = value.trim();
        if (text.length <= 120 && !_hasControlChars(text)) {
          out[key] = text;
        }
      } else if (value is List) {
        final list = <Object?>[];
        for (final item in value.take(20)) {
          if (item is num || item is bool) {
            list.add(item);
          } else if (item is String &&
              item.length <= 120 &&
              !_hasControlChars(item)) {
            list.add(item);
          }
        }
        out[key] = list;
      }
    }
    return out;
  }

  String _defaultRejectMessage(TvAssistRejectReason reason) {
    switch (reason) {
      case TvAssistRejectReason.busy:
        return '电视正忙，请稍后重试';
      case TvAssistRejectReason.targetUnavailable:
        return '当前页面不可用，操作未执行';
      case TvAssistRejectReason.unauthorized:
        return '当前不允许该操作';
      case TvAssistRejectReason.waitingConfirm:
        return '请先在电视上确认连接';
      case TvAssistRejectReason.expired:
        return '连接已过期，请重新扫码';
      case TvAssistRejectReason.unsupported:
        return '当前不支持该操作';
      case TvAssistRejectReason.noSession:
        return '尚未连接';
      case TvAssistRejectReason.invalidParams:
        return '参数无效';
      case TvAssistRejectReason.unknownAction:
        return '未知动作';
      case TvAssistRejectReason.internal:
        return '电视处理失败';
      case TvAssistRejectReason.none:
        return '';
    }
  }

  TvAssistResponse _withDuplicate(TvAssistResponse original) {
    return TvAssistResponse(
      requestId: original.requestId,
      ok: original.ok,
      result: original.result,
      protocolVersion: original.protocolVersion,
      reason: original.reason,
      retryable: original.retryable,
      message: original.message,
      state: original.state,
      payload: <String, dynamic>{...original.payload, 'duplicate': true},
    );
  }

  String _fingerprint(TvAssistRequest request) {
    return '${request.action.wire}|${_canonicalJson(request.params)}';
  }

  String _canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      final parts = <String>[];
      for (final k in keys) {
        parts.add('${jsonEncode(k)}:${_canonicalJson(value[k])}');
      }
      return '{${parts.join(',')}}';
    }
    if (value is List) {
      return '[${value.map(_canonicalJson).join(',')}]';
    }
    return jsonEncode(value);
  }

  void _trimDedupe() {
    while (_dedupe.length > limits.maxDedupeEntries) {
      _dedupe.remove(_dedupe.keys.first);
    }
  }

  // ---------------------------------------------------------------------------
  // 参数校验与长按上限
  // ---------------------------------------------------------------------------

  ({TvAssistRejectReason reason, String message})? _validateParams(
    TvAssistRequest request,
  ) {
    final params = request.params;
    ({TvAssistRejectReason reason, String message}) invalid(String message) =>
        (reason: TvAssistRejectReason.invalidParams, message: message);
    bool onlyKeys(Set<String> allowed) =>
        params.keys.every((k) => allowed.contains(k));
    switch (request.action) {
      case TvAssistAction.search:
        if (!onlyKeys(const {'query'})) return invalid('搜索动作包含未约定的参数');
        final raw = params['query'];
        if (raw is! String) return invalid('搜索词格式无效');
        final query = raw.trim();
        if (query.isEmpty ||
            query.length > kTvAssistMaxSearchLength ||
            _hasControlChars(query)) {
          return invalid('搜索词不能为空且不超过 $kTvAssistMaxSearchLength 字');
        }
        return null;
      case TvAssistAction.submitImport:
        if (!onlyKeys(const {'url', 'note'})) {
          return invalid('导入候选包含未约定的参数');
        }
        final rawUrl = params['url'];
        if (rawUrl is! String) return invalid('订阅地址格式无效');
        final url = rawUrl.trim();
        if (url.isEmpty || url.length > kTvAssistMaxImportUrlLength) {
          return invalid('订阅地址为空或超过 $kTvAssistMaxImportUrlLength 字符');
        }
        final uri = Uri.tryParse(url);
        if (uri == null ||
            uri.host.isEmpty ||
            (uri.scheme != 'http' && uri.scheme != 'https')) {
          return invalid('仅支持 http/https 订阅地址');
        }
        if (uri.userInfo.isNotEmpty || _hasSensitiveCredential(uri)) {
          return invalid('弱保护传输不接收含账号、口令或令牌的地址，请在电视本地导入');
        }
        if (params.containsKey('note')) {
          final note = params['note'];
          if (note is! String || note.length > 200 || _hasControlChars(note)) {
            return invalid('备注格式无效或超过 200 字');
          }
        }
        return null;
      case TvAssistAction.direction:
        if (!onlyKeys(const {'direction', 'holdId', 'seq'})) {
          return invalid('方向动作包含未约定的参数');
        }
        if (TvAssistDirection.tryFromWire(params['direction']) == null) {
          return invalid('方向参数无效');
        }
        final holdRaw = params['holdId'];
        if (holdRaw != null) {
          if (holdRaw is! String ||
              holdRaw.isEmpty ||
              holdRaw.length > 64 ||
              !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(holdRaw)) {
            return invalid('长按标识无效');
          }
        }
        final seqRaw = params['seq'];
        if (seqRaw != null) {
          if (seqRaw is! int ||
              seqRaw < 0 ||
              seqRaw > limits.maxDirectionRepeats) {
            return invalid('长按序号无效');
          }
          if (seqRaw > 0 && holdRaw == null) {
            return invalid('长按序号缺少长按标识');
          }
        }
        return null;
      case TvAssistAction.confirm:
      case TvAssistAction.back:
      case TvAssistAction.pause:
      case TvAssistAction.resume:
      case TvAssistAction.volumeUp:
      case TvAssistAction.volumeDown:
      case TvAssistAction.previousEpisode:
      case TvAssistAction.nextEpisode:
        if (params.isNotEmpty) return invalid('该动作不接受参数');
        return null;
      case TvAssistAction.submitLive:
        if (!onlyKeys(const {'url', 'name'})) {
          return invalid('直播源请求包含未约定的参数');
        }
        final urlError = _validateHttpTarget(
          params['url'],
          maxLength: kTvAssistMaxLiveUrlLength,
          label: '直播源地址',
        );
        if (urlError != null) return invalid(urlError);
        final liveUri = Uri.parse((params['url'] as String).trim());
        if (!_isAllowedLiveTarget(liveUri)) {
          return invalid('直播源地址需指向 m3u/m3u8/txt 等播放列表，不接受该目标类型');
        }
        final name = params['name'];
        if (name != null) {
          if (name is! String ||
              name.trim().length > 80 ||
              _hasControlChars(name)) {
            return invalid('直播源名称格式无效或超过 80 字');
          }
        }
        return null;
      case TvAssistAction.submitEpg:
        if (!onlyKeys(const {'url', 'name'})) {
          return invalid('EPG 请求包含未约定的参数');
        }
        final urlError = _validateHttpTarget(
          params['url'],
          maxLength: kTvAssistMaxEpgUrlLength,
          label: 'EPG 地址',
        );
        if (urlError != null) return invalid(urlError);
        final epgUri = Uri.parse((params['url'] as String).trim());
        if (!_isAllowedEpgTarget(epgUri)) {
          return invalid('EPG 地址需指向 XMLTV 文件（.xml / .xml.gz）');
        }
        final name = params['name'];
        if (name != null) {
          if (name is! String ||
              name.trim().length > 80 ||
              _hasControlChars(name)) {
            return invalid('EPG 名称格式无效或超过 80 字');
          }
        }
        return null;
      case TvAssistAction.submitSubtitle:
        if (!onlyKeys(const {'name', 'content', 'language'})) {
          return invalid('字幕请求包含未约定的参数');
        }
        final rawName = params['name'];
        if (rawName is! String) return invalid('字幕文件名格式无效');
        final nameError = _validateSubtitleName(rawName);
        if (nameError != null) return invalid(nameError);
        final rawContent = params['content'];
        if (rawContent is! String) return invalid('字幕内容格式无效');
        final contentError = _validateSubtitleContent(
          rawName.trim(),
          rawContent,
        );
        if (contentError != null) return invalid(contentError);
        final language = params['language'];
        if (language != null) {
          if (language is! String) return invalid('字幕语言标识格式无效');
          final lang = language.trim();
          if (lang.isNotEmpty &&
              (lang.length > 16 ||
                  !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(lang))) {
            return invalid('字幕语言标识格式无效（如 zh、en、zh-CN）');
          }
        }
        return null;
      case TvAssistAction.pushPlayback:
        if (!onlyKeys(const {'url', 'title', 'episodeName', 'positionMs'})) {
          return invalid('播放推送包含未约定的参数');
        }
        final urlError = _validateHttpTarget(
          params['url'],
          maxLength: kTvAssistMaxPlaybackUrlLength,
          label: '播放地址',
        );
        if (urlError != null) return invalid(urlError);
        final pushUri = Uri.parse((params['url'] as String).trim());
        if (!_isAllowedPlaybackTarget(pushUri)) {
          return invalid('播放地址需指向视频或流媒体地址，不接受该目标类型');
        }
        final title = params['title'];
        if (title is! String) return invalid('推送标题格式无效');
        final trimmedTitle = title.trim();
        if (trimmedTitle.isEmpty ||
            trimmedTitle.length > kTvAssistMaxPushTitleLength ||
            _hasControlChars(trimmedTitle)) {
          return invalid('推送标题不能为空且不超过 $kTvAssistMaxPushTitleLength 字');
        }
        final episodeName = params['episodeName'];
        if (episodeName != null) {
          if (episodeName is! String ||
              episodeName.trim().length > kTvAssistMaxPushTitleLength ||
              _hasControlChars(episodeName)) {
            return invalid('剧集名称格式无效或超过 $kTvAssistMaxPushTitleLength 字');
          }
        }
        final position = params['positionMs'];
        if (position != null) {
          if (position is! num ||
              position.isNaN ||
              position.isInfinite ||
              position < 0 ||
              position > 7 * 24 * 3600 * 1000) {
            return invalid('播放位置无效（需为非负毫秒数）');
          }
        }
        return null;
    }
  }

  /// http/https 目标地址基础校验（返回错误文案；null 表示通过）。
  String? _validateHttpTarget(
    Object? raw, {
    required int maxLength,
    required String label,
  }) {
    if (raw is! String) return '$label格式无效';
    final url = raw.trim();
    if (url.isEmpty || url.length > maxLength) {
      return '$label为空或超过 $maxLength 字符';
    }
    if (_hasControlChars(url)) return '$label包含控制字符';
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return '$label仅支持 http/https 地址';
    }
    if (uri.userInfo.isNotEmpty || _hasSensitiveCredential(uri)) {
      return '弱保护传输不接收含账号、口令或令牌的地址，请在电视本地操作';
    }
    if (_isBlockedTargetHost(uri.host)) {
      return '$label不能指向本机、回环或链路本地地址';
    }
    return null;
  }

  /// 拒绝指向本机回环/未指定/链路本地/组播的地址，避免把受限操作变成
  /// 访问电视本机服务的通用入口。
  bool _isBlockedTargetHost(String host) {
    final raw = host.trim().toLowerCase();
    if (raw.isEmpty) return true;
    if (raw == 'localhost' || raw.endsWith('.localhost')) return true;
    final literal = raw.startsWith('[') && raw.endsWith(']')
        ? raw.substring(1, raw.length - 1)
        : raw;
    final ip = InternetAddress.tryParse(literal);
    if (ip == null) return false;
    if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) return true;
    if (ip.type == InternetAddressType.IPv4 &&
        ip.rawAddress.every((b) => b == 0)) {
      return true;
    }
    return false;
  }

  /// URL 路径最后一段的扩展名（小写；无扩展名返回空串）。
  String _urlExtension(Uri uri) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return '';
    final last = segments.last.toLowerCase();
    final dot = last.lastIndexOf('.');
    if (dot <= 0 || dot == last.length - 1) return '';
    final ext = last.substring(dot + 1);
    return ext.length > 8 ? '' : ext;
  }

  bool _isAllowedLiveTarget(Uri uri) {
    final ext = _urlExtension(uri);
    const allowed = <String>{
      '',
      'm3u',
      'm3u8',
      'txt',
      'tv',
      'list',
      'json',
      'php',
      'asp',
      'aspx',
      'jsp',
      'cgi',
      'do',
      'action',
    };
    return allowed.contains(ext);
  }

  bool _isAllowedEpgTarget(Uri uri) {
    final ext = _urlExtension(uri);
    final last = uri.pathSegments.isEmpty
        ? ''
        : uri.pathSegments.last.toLowerCase();
    if (ext == 'xml' || ext == 'xmltv') return true;
    if (last.endsWith('.xml.gz') || last.endsWith('.xmltv.gz')) return true;
    if (ext == 'gz' && last.contains('xml')) return true;
    final lowerPath = uri.path.toLowerCase();
    return lowerPath.contains('xmltv') || lowerPath.contains('epg');
  }

  bool _isAllowedPlaybackTarget(Uri uri) {
    final ext = _urlExtension(uri);
    const allowed = <String>{
      '',
      'mp4',
      'mkv',
      'webm',
      'm3u8',
      'm3u',
      'flv',
      'ts',
      'mov',
      'm4v',
      'avi',
      'wmv',
      'mpg',
      'mpeg',
      'rmvb',
      '3gp',
      'ogv',
      'php',
      'asp',
      'aspx',
      'jsp',
      'cgi',
      'do',
      'action',
    };
    return allowed.contains(ext);
  }

  /// 字幕文件名校验：仅白名单文本扩展名；禁止路径分隔符、控制字符、Windows
  /// 非法字符、保留设备名与相对路径片段。
  String? _validateSubtitleName(String raw) {
    final name = raw.trim();
    if (name.isEmpty) return '字幕文件名为空';
    if (name.length > kTvAssistMaxSubtitleNameLength) {
      return '字幕文件名超过 $kTvAssistMaxSubtitleNameLength 字符';
    }
    if (_hasControlChars(name)) return '字幕文件名包含控制字符';
    if (name.contains('/') || name.contains('\\')) {
      return '字幕文件名不能包含路径分隔符';
    }
    if (RegExp(r'[:*?"<>|]').hasMatch(name)) {
      return '字幕文件名包含非法字符';
    }
    if (name.startsWith('.') ||
        name.endsWith('.') ||
        name == '.' ||
        name == '..') {
      return '字幕文件名不能以点开头或结尾';
    }
    final lower = name.toLowerCase();
    String? ext;
    for (final candidate in const ['.srt', '.ass', '.ssa', '.vtt']) {
      if (lower.endsWith(candidate)) {
        ext = candidate;
        break;
      }
    }
    if (ext == null) return '仅支持 .srt/.ass/.ssa/.vtt 文本字幕';
    final base = name.substring(0, name.length - ext.length).trim();
    if (base.isEmpty) return '字幕文件名缺少名称';
    final stem = base.split('.').first.toUpperCase();
    if (RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$').hasMatch(stem)) {
      return '字幕文件名使用了系统保留名称';
    }
    return null;
  }

  /// 字幕内容校验：UTF-8 文本、体积上限、拒绝空内容/错误编码/伪装内容，
  /// 并按扩展名核对格式特征（时间轴 / WEBVTT 头 / ASS 段）。
  String? _validateSubtitleContent(String name, String content) {
    final bytes = utf8.encode(content);
    if (bytes.isEmpty) return '字幕内容为空';
    if (bytes.length > kTvAssistMaxSubtitleBytes) {
      return '字幕内容超过 ${kTvAssistMaxSubtitleBytes ~/ 1024}KB 上限';
    }
    final text = content.startsWith('\uFEFF') ? content.substring(1) : content;
    if (text.trim().isEmpty) return '字幕内容为空';
    if (text.contains('\uFFFD') || content.contains('\uFFFD')) {
      return '字幕编码无效，请使用 UTF-8 文本';
    }
    for (final unit in text.codeUnits) {
      if (unit == 0x09 || unit == 0x0a || unit == 0x0d) continue;
      if (unit < 0x20 || unit == 0x7f) {
        return '字幕内容包含二进制或控制字符';
      }
    }
    final lower = text.toLowerCase();
    if (lower.contains('<script') ||
        lower.contains('<html') ||
        lower.contains('<!doctype') ||
        lower.contains('<iframe') ||
        lower.contains('<?php') ||
        lower.contains('javascript:')) {
      return '字幕内容疑似伪装内容（含脚本或网页标记）';
    }
    if (text.startsWith('MZ') ||
        text.startsWith('PK\u0003\u0004') ||
        text.startsWith('\u007fELF') ||
        text.startsWith('%PDF-')) {
      return '字幕内容疑似伪装内容（非文本文件）';
    }
    final ext = name.toLowerCase();
    if (ext.endsWith('.srt')) {
      final cue = RegExp(
        r'\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->\s*\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}',
      );
      if (!cue.hasMatch(text)) {
        return '字幕内容不符合 SRT 格式（缺少时间轴）';
      }
      return null;
    }
    if (ext.endsWith('.vtt')) {
      final firstLine = text
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty, orElse: () => '');
      if (!RegExp(r'^WEBVTT(\s|$)').hasMatch(firstLine)) {
        return '字幕内容不符合 WebVTT 格式（缺少 WEBVTT 头）';
      }
      if (!text.contains('-->')) {
        return '字幕内容不符合 WebVTT 格式（缺少时间轴）';
      }
      return null;
    }
    // .ass / .ssa
    if (!lower.contains('[script info]') ||
        !lower.contains('[events]') ||
        !RegExp(
          r'^\s*dialogue\s*:',
          caseSensitive: false,
          multiLine: true,
        ).hasMatch(text)) {
      return '字幕内容不符合 ASS/SSA 格式（缺少 Script Info/Events/Dialogue）';
    }
    return null;
  }

  bool _hasControlChars(String value) {
    for (final unit in value.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) return true;
    }
    return false;
  }

  bool _hasSensitiveCredential(Uri uri) {
    final keys = <String>[
      ...uri.queryParameters.keys,
      for (final part in uri.fragment.split('&'))
        if (part.contains('=')) part.split('=').first,
    ];
    for (final raw in keys) {
      final key = raw.trim().toLowerCase();
      if (key.isEmpty) continue;
      if (const {
        'key',
        'sign',
        'code',
        'user',
        'uid',
        'pwd',
        'pass',
        'sid',
      }.contains(key)) {
        return true;
      }
      for (final marker in const [
        'token',
        'passw',
        'secret',
        'apikey',
        'api_key',
        'auth',
        'cookie',
        'session',
        'account',
        'username',
        'credential',
      ]) {
        if (key.contains(marker)) return true;
      }
    }
    return false;
  }

  ({TvAssistRejectReason reason, String message, bool retryable, bool limited})?
  _checkDirectionHold(TvAssistRequest request) {
    if (request.action != TvAssistAction.direction) return null;
    final holdId = (request.params['holdId'] ?? '').toString();
    if (holdId.isEmpty) return null;
    final direction = (request.params['direction'] ?? '').toString();
    final seq = (request.params['seq'] as int?) ?? 0;
    final now = _now();
    final state = _holds[holdId];
    if (seq == 0) {
      _holds[holdId] = _HoldState(count: 1, lastAt: now, direction: direction);
      return null;
    }
    if (state == null || state.direction != direction) {
      return (
        reason: TvAssistRejectReason.busy,
        message: '长按已结束，请松开后重试',
        retryable: false,
        limited: false,
      );
    }
    if (state.count >= limits.maxDirectionRepeats) {
      return (
        reason: TvAssistRejectReason.busy,
        message: '长按次数已达上限，请松开后重试',
        retryable: false,
        limited: true,
      );
    }
    if (seq != state.count) {
      return (
        reason: TvAssistRejectReason.invalidParams,
        message: '长按序列不连续',
        retryable: false,
        limited: false,
      );
    }
    if (now.difference(state.lastAt) < limits.minDirectionRepeatInterval) {
      return (
        reason: TvAssistRejectReason.busy,
        message: '操作过快，请稍后重试',
        retryable: true,
        limited: false,
      );
    }
    state.count++;
    state.lastAt = now;
    return null;
  }

  void _cleanupHolds(DateTime now) {
    _holds.removeWhere((_, s) => now.difference(s.lastAt) > limits.maxHoldAge);
  }

  // ---------------------------------------------------------------------------
  // HTTP 层
  // ---------------------------------------------------------------------------

  Future<void> _handle(HttpRequest request) async {
    metrics.httpRequests++;
    final res = request.response;
    try {
      final remote = request.connectionInfo?.remoteAddress;
      if (remote == null || !_isAllowedRemote(remote)) {
        metrics.httpRejected++;
        return await _plainError(res, 403, 'forbidden');
      }
      if (!_isAllowedHost(request)) {
        metrics.httpRejected++;
        return await _plainError(res, 403, 'forbiddenHost');
      }
      final path = request.uri.path;
      if (path.startsWith('/assist/')) {
        final remoteKey = remote.address;
        if (!_recordIpRequest(remoteKey)) {
          metrics.httpRejected++;
          return await _json(res, 429, <String, dynamic>{
            'protocolVersion': kTvAssistProtocolVersion,
            'requestId': '',
            'ok': false,
            'result': 'rejected',
            'reason': TvAssistRejectReason.busy.wire,
            'retryable': true,
            'message': '请求过于频繁，请稍后重试',
          });
        }
      }
      if (path == '/assist') {
        if (request.method != 'GET') {
          return await _plainError(res, 405, 'methodNotAllowed', allow: 'GET');
        }
        res.statusCode = 308;
        res.headers.set(HttpHeaders.locationHeader, '/assist/');
        await res.close();
        return;
      }
      if (path == '/assist/' || path == '/assist/index.html') {
        if (request.method != 'GET') {
          return await _plainError(res, 405, 'methodNotAllowed', allow: 'GET');
        }
        return await _serveAsset(res, 'index.html');
      }
      if (path.startsWith('/assist/assets/')) {
        if (request.method != 'GET') {
          return await _plainError(res, 405, 'methodNotAllowed', allow: 'GET');
        }
        return await _serveAsset(res, path.substring('/assist/assets/'.length));
      }
      if (path == '/assist/state') {
        if (request.method != 'GET') {
          return await _plainError(res, 405, 'methodNotAllowed', allow: 'GET');
        }
        return await _handleState(request, res);
      }
      if (path == '/assist/apply') {
        if (request.method != 'POST') {
          return await _plainError(res, 405, 'methodNotAllowed', allow: 'POST');
        }
        if (!_originAllowed(request)) {
          metrics.httpRejected++;
          return await _plainError(res, 403, 'forbiddenOrigin');
        }
        return await _handleApplyHttp(request, res, remote);
      }
      if (path == '/assist/action') {
        if (request.method != 'POST') {
          return await _plainError(res, 405, 'methodNotAllowed', allow: 'POST');
        }
        if (!_originAllowed(request)) {
          metrics.httpRejected++;
          return await _plainError(res, 403, 'forbiddenOrigin');
        }
        return await _handleActionHttp(request, res);
      }
      return await _plainError(res, 404, 'notFound');
    } catch (_) {
      try {
        await _plainError(res, 500, 'internal');
      } catch (_) {}
    }
  }

  Future<void> _handleApplyHttp(
    HttpRequest request,
    HttpResponse res,
    InternetAddress remote,
  ) async {
    final raw = await _readJsonBody(request, res);
    if (raw == null) return;
    final response = _apply(raw.data, remote, remote.address);
    await _json(res, 200, response.toJson());
  }

  Future<void> _handleActionHttp(HttpRequest request, HttpResponse res) async {
    final token = _sessionTokenOf(request);
    // 动作接口允许字幕正文（≤256KB，含 JSON 转义开销）；非字幕动作仍按
    // limits.maxBodyBytes 限制，避免以字幕额度放大普通请求。
    final raw = await _readJsonBody(
      request,
      res,
      maxBytes: limits.maxActionBodyBytes,
    );
    if (raw == null) return;
    final body = raw.data;
    final rawRequestId = (body['requestId'] ?? '').toString().trim();
    final earlyAction = TvAssistAction.tryFromWire(body['action']);
    if (raw.bytes > limits.maxBodyBytes &&
        earlyAction != TvAssistAction.submitSubtitle) {
      metrics.actionsInvalid++;
      metrics.actionsRejected++;
      await _json(res, 413, <String, dynamic>{
        'protocolVersion': kTvAssistProtocolVersion,
        'requestId': rawRequestId,
        'ok': false,
        'result': 'rejected',
        'reason': TvAssistRejectReason.invalidParams.wire,
        'retryable': false,
        'message': '请求内容过大',
      });
      return;
    }
    if (token.isEmpty) {
      metrics.actionsUnauthorized++;
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.unauthorized,
          message: '电视尚未确认连接或连接已结束',
          state: _staleState(),
        ).toJson(),
      );
      return;
    }
    final session = _sessionByToken(token);
    if (session == null) {
      metrics.actionsUnauthorized++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': rawRequestId,
        'result': 'rejected',
        'reason': TvAssistRejectReason.unauthorized.wire,
        'executed': false,
      });
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.unauthorized,
          message: _staleMessage(),
          state: _staleState(),
        ).toJson(),
      );
      return;
    }
    _tick();
    if (!identical(_session, session) || !_sessionContextValid(session)) {
      if (identical(_session, session)) {
        _endForContext(session);
        _emit();
      }
      metrics.actionsUnauthorized++;
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.unauthorized,
          message: _staleMessage(),
          state: _staleState(),
        ).toJson(),
      );
      return;
    }
    if (!body.keys.every(
      const {
        'protocolVersion',
        'requestId',
        'sessionId',
        'action',
        'params',
        'clientTimeMs',
      }.contains,
    )) {
      metrics.actionsInvalid++;
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.invalidParams,
          message: '请求包含未约定的字段',
          state: _phoneStateForSession(session),
        ).toJson(),
      );
      return;
    }
    if (rawRequestId.isEmpty || rawRequestId.length > 128) {
      metrics.actionsInvalid++;
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.invalidParams,
          message: '缺少请求 ID 或长度超限',
          state: _phoneStateForSession(session),
        ).toJson(),
      );
      return;
    }
    final action = TvAssistAction.tryFromWire(body['action']);
    if (action == null) {
      metrics.actionsUnknown++;
      metrics.actionsRejected++;
      _event({
        'type': 'action',
        'requestId': rawRequestId,
        'result': 'rejected',
        'reason': TvAssistRejectReason.unknownAction.wire,
        'executed': false,
      });
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.unknownAction,
          message: '未知动作，未执行',
          state: _phoneStateForSession(session),
        ).toJson(),
      );
      return;
    }
    final proto = (body['protocolVersion'] ?? '').toString().trim();
    if (proto != kTvAssistProtocolVersion) {
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.unsupported,
          message: '协议版本不受支持',
          state: _phoneStateForSession(session),
        ).toJson(),
      );
      return;
    }
    final rawParams = body['params'];
    if (rawParams != null && rawParams is! Map) {
      metrics.actionsInvalid++;
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.invalidParams,
          message: '参数格式无效',
          state: _phoneStateForSession(session),
        ).toJson(),
      );
      return;
    }
    final phoneRequest = TvAssistRequest(
      protocolVersion: proto,
      requestId: rawRequestId,
      sessionId: (body['sessionId'] ?? '').toString(),
      action: action,
      params: rawParams is Map
          ? Map<String, dynamic>.from(rawParams)
          : const <String, dynamic>{},
      clientTimeMs: (body['clientTimeMs'] as num?)?.toInt() ?? 0,
    );
    if (phoneRequest.sessionId.isNotEmpty &&
        phoneRequest.sessionId != session.sessionId) {
      metrics.actionsUnauthorized++;
      metrics.actionsRejected++;
      await _json(
        res,
        200,
        TvAssistResponse.rejected(
          requestId: rawRequestId,
          reason: TvAssistRejectReason.unauthorized,
          message: '会话不匹配',
          state: _phoneStateForSession(session),
        ).toJson(),
      );
      return;
    }
    final response = await _enqueueOrDedupe(session, phoneRequest);
    await _json(res, 200, response.toJson());
  }

  Future<void> _handleState(HttpRequest request, HttpResponse res) async {
    _tick();
    final token = _sessionTokenOf(request);
    final pendingToken = (request.headers.value('x-misa-pending') ?? '').trim();
    Map<String, dynamic> body;
    if (token.isNotEmpty) {
      final session = _sessionByToken(token);
      if (session != null && identical(_session, session)) {
        if (!_sessionContextValid(session)) {
          _endForContext(session);
          _emit();
          body = <String, dynamic>{
            'protocolVersion': kTvAssistProtocolVersion,
            'ok': false,
            'reason': _endedReason.isEmpty ? 'unauthorized' : _endedReason,
            'state': _staleState().toPhoneJson(),
            'message': _staleMessage(),
          };
        } else {
          session.lastActivityAt = _now();
          body = <String, dynamic>{
            'protocolVersion': kTvAssistProtocolVersion,
            'ok': true,
            'state': _phoneStateForSession(session).toPhoneJson(),
          };
        }
      } else {
        body = <String, dynamic>{
          'protocolVersion': kTvAssistProtocolVersion,
          'ok': false,
          'reason': _endedReason.isEmpty ? 'unauthorized' : _endedReason,
          'state': _staleState().toPhoneJson(),
          'message': _staleMessage(),
        };
      }
    } else if (pendingToken.isNotEmpty) {
      final pending = _pending;
      if (pending != null &&
          _constantTimeEquals(pendingToken, pending.pendingToken)) {
        body = <String, dynamic>{
          'protocolVersion': kTvAssistProtocolVersion,
          'ok': true,
          'state': _pendingState(pending).toPhoneJson(),
          'pending': _pendingInfo(pending),
          'message': pending.switchRequest ? '等待电视确认更换手机' : '等待电视确认',
        };
      } else {
        _PendingRequest? approved;
        for (final entry in _approvedPending.entries) {
          if (_constantTimeEquals(pendingToken, entry.key)) {
            approved = entry.value;
            break;
          }
        }
        final session = _session;
        if (approved != null &&
            approved.approved &&
            approved.sessionToken.isNotEmpty &&
            session != null &&
            identical(_session, session) &&
            session.token == approved.sessionToken &&
            _sessionContextValid(session)) {
          session.lastActivityAt = _now();
          body = <String, dynamic>{
            'protocolVersion': kTvAssistProtocolVersion,
            'ok': true,
            'state': _phoneStateForSession(session).toPhoneJson(),
            'pending': _pendingInfo(approved),
            'sessionToken': approved.sessionToken,
          };
        } else {
          final reason = _phase == TvAssistPhase.expired
              ? TvAssistRejectReason.expired
              : (_phase == TvAssistPhase.ended
                    ? TvAssistRejectReason.unauthorized
                    : TvAssistRejectReason.unauthorized);
          final message = _phase == TvAssistPhase.expired
              ? (_message.isNotEmpty ? _message : '配对申请已过期，请重新扫码')
              : (_phase == TvAssistPhase.ended
                    ? (_message.isNotEmpty ? _message : '连接申请已被拒绝或已结束')
                    : '配对申请已失效，请重新扫码');
          body = <String, dynamic>{
            'protocolVersion': kTvAssistProtocolVersion,
            'ok': false,
            'reason': reason.wire,
            'state': _staleState().toPhoneJson(),
            'message': message,
          };
        }
      }
    } else {
      body = <String, dynamic>{
        'protocolVersion': kTvAssistProtocolVersion,
        'ok': true,
        'state': _publicState().toPhoneJson(),
      };
    }
    await _json(res, 200, body);
  }

  Future<void> _serveAsset(HttpResponse res, String name) async {
    const contentTypes = <String, String>{
      'index.html': 'text/html; charset=utf-8',
      'app.css': 'text/css; charset=utf-8',
      'styles.css': 'text/css; charset=utf-8',
      'app.js': 'text/javascript; charset=utf-8',
      'phone.js': 'text/javascript; charset=utf-8',
      'manifest.json': 'application/json; charset=utf-8',
      'icon.svg': 'image/svg+xml',
    };
    final contentType = contentTypes[name];
    if (contentType == null) {
      return _plainError(res, 404, 'notFound');
    }
    final reader = _assetReader;
    String content = '';
    if (reader != null) {
      try {
        content = reader(name).trim();
      } catch (_) {
        content = '';
      }
    }
    if (content.isEmpty) {
      if (name == 'index.html') {
        const fallback =
            '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<title>MisaTV 手机协助</title></head><body>'
            '<h1>手机页面资源未注入</h1>'
            '<p>请在电视上使用遥控器操作，或由电视端重新打开手机协助。</p>'
            '</body></html>';
        return _bytes(
          res,
          503,
          utf8.encode(fallback),
          'text/html; charset=utf-8',
          html: true,
        );
      }
      return _plainError(res, 404, 'notFound');
    }
    return _bytes(
      res,
      200,
      utf8.encode(content),
      contentType,
      html: name == 'index.html',
    );
  }

  Future<({Map<String, dynamic> data, int bytes})?> _readJsonBody(
    HttpRequest request,
    HttpResponse res, {
    int? maxBytes,
  }) async {
    final contentType = request.headers.contentType;
    if (contentType == null ||
        contentType.mimeType.toLowerCase() != 'application/json') {
      await _plainError(res, 415, 'unsupportedMediaType');
      return null;
    }
    final limit = maxBytes ?? limits.maxBodyBytes;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > limit) {
        await _json(res, 413, <String, dynamic>{
          'protocolVersion': kTvAssistProtocolVersion,
          'requestId': '',
          'ok': false,
          'result': 'rejected',
          'reason': TvAssistRejectReason.invalidParams.wire,
          'retryable': false,
          'message': '请求内容过大',
        });
        return null;
      }
    }
    if (builder.isEmpty) {
      await _json(res, 400, <String, dynamic>{
        'protocolVersion': kTvAssistProtocolVersion,
        'requestId': '',
        'ok': false,
        'result': 'rejected',
        'reason': TvAssistRejectReason.invalidParams.wire,
        'retryable': false,
        'message': '请求内容为空',
      });
      return null;
    }
    try {
      final rawBytes = builder.takeBytes();
      final decoded = jsonDecode(utf8.decode(rawBytes));
      if (decoded is! Map) throw const FormatException('not map');
      return (data: Map<String, dynamic>.from(decoded), bytes: rawBytes.length);
    } catch (_) {
      await _json(res, 400, <String, dynamic>{
        'protocolVersion': kTvAssistProtocolVersion,
        'requestId': '',
        'ok': false,
        'result': 'rejected',
        'reason': TvAssistRejectReason.invalidParams.wire,
        'retryable': false,
        'message': '请求格式无效',
      });
      return null;
    }
  }

  Future<void> _json(
    HttpResponse res,
    int status,
    Map<String, dynamic> body,
  ) async {
    final bytes = utf8.encode(jsonEncode(body));
    res.statusCode = status;
    res.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('Referrer-Policy', 'no-referrer');
    res.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  Future<void> _bytes(
    HttpResponse res,
    int status,
    List<int> bytes,
    String contentType, {
    bool html = false,
  }) async {
    res.statusCode = status;
    res.headers.set(HttpHeaders.contentTypeHeader, contentType);
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('Referrer-Policy', 'no-referrer');
    res.headers.set('X-Frame-Options', 'DENY');
    if (html) {
      res.headers.set(
        'Content-Security-Policy',
        "default-src 'self'; style-src 'self' 'unsafe-inline'; "
            "script-src 'self' 'unsafe-inline'; img-src 'self' data:; "
            "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; "
            "form-action 'none'",
      );
    }
    res.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  Future<void> _plainError(
    HttpResponse res,
    int status,
    String code, {
    String? allow,
  }) async {
    final bytes = utf8.encode(code);
    res.statusCode = status;
    res.headers.set(HttpHeaders.contentTypeHeader, 'text/plain; charset=utf-8');
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    if (allow != null) res.headers.set(HttpHeaders.allowHeader, allow);
    res.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  // ---------------------------------------------------------------------------
  // 来源、Host、限流与令牌
  // ---------------------------------------------------------------------------

  bool _isAllowedRemote(InternetAddress remote) {
    final bound = _boundAddress;
    if (bound != null && bound.isLoopback) return remote.isLoopback;
    return _isPrivateOrLoopback(remote);
  }

  bool _isPrivateOrLoopback(InternetAddress address) {
    if (address.isLoopback || address.isLinkLocal) return true;
    final raw = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
      final b0 = raw[0];
      final b1 = raw[1];
      if (b0 == 10) return true;
      if (b0 == 172 && b1 >= 16 && b1 <= 31) return true;
      if (b0 == 192 && b1 == 168) return true;
      if (b0 == 169 && b1 == 254) return true;
      return false;
    }
    if (address.type == InternetAddressType.IPv6 && raw.length == 16) {
      if ((raw[0] & 0xfe) == 0xfc) return true;
      if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) return true;
      var mapped = true;
      for (var i = 0; i < 10; i++) {
        if (raw[i] != 0) {
          mapped = false;
          break;
        }
      }
      if (mapped && raw[10] == 0xff && raw[11] == 0xff) {
        final b0 = raw[12];
        final b1 = raw[13];
        if (b0 == 10) return true;
        if (b0 == 172 && b1 >= 16 && b1 <= 31) return true;
        if (b0 == 192 && b1 == 168) return true;
        if (b0 == 169 && b1 == 254) return true;
        if (b0 == 127) return true;
      }
    }
    return false;
  }

  bool _isAllowedHost(HttpRequest request) {
    final raw = request.headers.value(HttpHeaders.hostHeader);
    if (raw == null || raw.trim().isEmpty) return false;
    final hostHeader = raw.trim().toLowerCase();
    String host;
    String? portPart;
    if (hostHeader.startsWith('[')) {
      final end = hostHeader.indexOf(']');
      if (end < 0) return false;
      host = hostHeader.substring(0, end + 1);
      final rest = hostHeader.substring(end + 1);
      if (rest.startsWith(':')) portPart = rest.substring(1);
    } else {
      final idx = hostHeader.lastIndexOf(':');
      if (idx >= 0) {
        host = hostHeader.substring(0, idx);
        portPart = hostHeader.substring(idx + 1);
      } else {
        host = hostHeader;
      }
    }
    if (portPart != null && portPart.isNotEmpty) {
      final port = int.tryParse(portPart);
      if (port == null || port != _port) return false;
    }
    final candidates = <String>{
      host,
      if (host.startsWith('[') && host.endsWith(']'))
        host.substring(1, host.length - 1),
    };
    return candidates.any(_allowedHosts.contains);
  }

  bool _originAllowed(HttpRequest request) {
    final origin = request.headers.value('origin');
    if (origin == null || origin.trim().isEmpty) return true;
    final uri = Uri.tryParse(origin.trim());
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty) return false;
    if (uri.hasPort && uri.port != _port) return false;
    if (!uri.hasPort && _port != 80) return false;
    final host = uri.host.toLowerCase();
    return _allowedHosts.contains(host) || _allowedHosts.contains('[$host]');
  }

  bool _recordIpRequest(String key) {
    final now = _now();
    final list = _ipRequests.putIfAbsent(key, () => <DateTime>[]);
    list.removeWhere((t) => now.difference(t) > const Duration(seconds: 10));
    if (list.length >= limits.ipRequestsPerTenSeconds) return false;
    list.add(now);
    return true;
  }

  String _sessionTokenOf(HttpRequest request) {
    final direct = (request.headers.value('x-misa-session') ?? '').trim();
    if (direct.isNotEmpty) return direct;
    final auth = (request.headers.value(HttpHeaders.authorizationHeader) ?? '')
        .trim();
    if (auth.toLowerCase().startsWith('bearer ')) {
      return auth.substring(7).trim();
    }
    return '';
  }

  _Session? _sessionByToken(String token) {
    final s = _session;
    if (s == null) return null;
    if (!_constantTimeEquals(token, s.token)) return null;
    return s;
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  String _sanitizeLabel(String raw, {required String fallback}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) return fallback;
    return cleaned.length > 40 ? cleaned.substring(0, 40) : cleaned;
  }

  String _maskAddress(InternetAddress address) {
    final raw = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
      return '${raw[0]}.${raw[1]}.${raw[2]}.*';
    }
    final text = address.address;
    if (text.contains(':')) {
      final parts = text.split(':').where((p) => p.isNotEmpty).toList();
      if (parts.length >= 2) return '${parts[0]}:${parts[1]}:*';
    }
    return '局域网设备';
  }

  Future<String> _resolveHost(
    InternetAddress bindAddress,
    String? hostAddress,
  ) async {
    final explicit = (hostAddress ?? '').trim();
    if (explicit.isNotEmpty) return explicit;
    if (bindAddress.isLoopback) return '127.0.0.1';
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final candidates = <(String, String)>[];
      for (final item in interfaces) {
        if (RegExp(
          r'vEthernet|VMware|VirtualBox|Hyper-V|WSL|Docker|Tailscale|ZeroTier',
          caseSensitive: false,
        ).hasMatch(item.name)) {
          continue;
        }
        for (final address in item.addresses) {
          if (address.isLoopback) continue;
          if (!_isPrivateOrLoopback(address)) continue;
          candidates.add((item.name, address.address));
        }
      }
      int score(String ip) {
        if (ip.startsWith('192.168.')) return 0;
        if (ip.startsWith('10.')) return 1;
        if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) return 2;
        return 3;
      }

      candidates.sort((a, b) {
        final byScore = score(a.$2).compareTo(score(b.$2));
        if (byScore != 0) return byScore;
        return a.$2.compareTo(b.$2);
      });
      if (candidates.isNotEmpty) return candidates.first.$2;
    } catch (_) {}
    return '127.0.0.1';
  }

  Future<Set<String>> _resolveAllowedHosts(String host) async {
    final hosts = <String>{'127.0.0.1', 'localhost', '::1', host.toLowerCase()};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.any,
        includeLoopback: true,
      );
      for (final item in interfaces) {
        for (final address in item.addresses) {
          hosts.add(address.address.toLowerCase());
        }
      }
    } catch (_) {}
    return hosts;
  }

  String _randomToken(int bytes) {
    final data = List<int>.generate(bytes, (_) => _random.nextInt(256));
    return base64Url.encode(data).replaceAll('=', '');
  }

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  String _randomDigits(int length) {
    final buffer = StringBuffer();
    for (var i = 0; i < length; i++) {
      buffer.write(_random.nextInt(10));
    }
    return buffer.toString();
  }

  void _event(Map<String, dynamic> event) {
    metrics.addEvent(<String, dynamic>{
      'atMs': _now().millisecondsSinceEpoch,
      ...event,
    });
  }
}

class _PendingRequest {
  _PendingRequest({
    required this.requestId,
    required this.pendingToken,
    required this.phoneLabel,
    required this.verifyCode,
    required this.addressHint,
    required this.requestedAt,
    required this.expiresAt,
    required this.switchRequest,
  });

  final String requestId;
  final String pendingToken;
  final String phoneLabel;
  final String verifyCode;
  final String addressHint;
  final DateTime requestedAt;
  final DateTime expiresAt;
  final bool switchRequest;
  bool approved = false;
  String sessionToken = '';
  DateTime? approvedAt;
}

class _Session {
  _Session({
    required this.sessionId,
    required this.memberId,
    required this.phoneLabel,
    required this.verifyCode,
    required this.token,
    required this.createdAt,
    required this.lastActivityAt,
    required this.maxExpiresAt,
  });

  final String sessionId;
  final String memberId;
  final String phoneLabel;

  /// 批准该手机申请时电视与手机一致的 6 位核对码（与令牌、配对短码分开）。
  final String verifyCode;
  final String token;
  final DateTime createdAt;
  DateTime lastActivityAt;
  final DateTime maxExpiresAt;
}

/// 受限操作的待确认记录（仅内存）：字幕正文单独存放，不进入快照与日志。
class _PendingOperation {
  _PendingOperation({
    required this.session,
    required this.requestId,
    required this.action,
    required this.phoneLabel,
    required this.params,
    required this.createdAt,
    required this.expiresAt,
    this.subtitleContent,
    this.subtitleBytes = 0,
    this.subtitlePreview = '',
    this.subtitleName = '',
    this.subtitleLanguage = '',
  });

  final _Session session;
  final String requestId;
  final TvAssistAction action;
  final String phoneLabel;

  /// 规整后的参数（字幕不含正文）；批准时据此构造给宿主的命令。
  final Map<String, dynamic> params;
  final DateTime createdAt;
  final DateTime expiresAt;
  String? subtitleContent;
  final int subtitleBytes;
  final String subtitlePreview;
  final String subtitleName;
  final String subtitleLanguage;

  bool get isSubtitle => action == TvAssistAction.submitSubtitle;

  /// 交给宿主处理器的参数：字幕动作附带正文（仅内存传递，不落盘）。
  Map<String, dynamic> commandParams() {
    if (!isSubtitle) return Map<String, dynamic>.from(params);
    return <String, dynamic>{...params, 'content': subtitleContent ?? ''};
  }

  TvAssistPendingOperation snapshot() => TvAssistPendingOperation(
    requestId: requestId,
    action: action,
    phoneLabel: phoneLabel,
    createdAtMs: createdAt.millisecondsSinceEpoch,
    expiresAtMs: expiresAt.millisecondsSinceEpoch,
    params: params,
    subtitleBytes: subtitleBytes,
    subtitlePreview: subtitlePreview,
    subtitleName: subtitleName,
    subtitleLanguage: subtitleLanguage,
    contentHeld: subtitleContent != null,
  );
}

typedef _OperationReceipt = TvAssistOperationReceipt;

class _DedupeEntry {
  _DedupeEntry({
    required this.fingerprint,
    required this.future,
    required this.generation,
  });

  final String fingerprint;
  final Future<TvAssistResponse> future;
  final int generation;
}

class _HoldState {
  _HoldState({
    required this.count,
    required this.lastAt,
    required this.direction,
  });

  int count;
  DateTime lastAt;
  final String direction;
}
