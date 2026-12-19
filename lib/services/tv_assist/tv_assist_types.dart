// MISA-06-01 / 06-02 手机协助电视：B 服务层共享的统计、审计与待确认操作类型。
//
// 只记录脱敏后的计数与动作名，不保存配对 secret、短码、会话令牌、
// 订阅原文、字幕正文、私人地址或完整 IP。
import '../../models/tv_assist_contract.dart';

/// 服务运行统计（供证据与脱敏审计）。
class TvAssistServiceMetrics {
  int httpRequests = 0;
  int httpRejected = 0;

  int pairAttempts = 0;
  int pairAccepted = 0;
  int pairRejected = 0;
  int pairWrongCode = 0;
  int pairRateLimited = 0;
  int switchRequests = 0;

  int approvals = 0;
  int rejections = 0;
  int revokes = 0;
  int expiries = 0;
  int memberChanges = 0;
  int permissionRevokes = 0;
  int contextInvalidations = 0;

  int actionsReceived = 0;
  int actionsExecuted = 0;
  int actionsAccepted = 0;
  int actionsRejected = 0;
  int actionsDeduplicated = 0;
  int actionsBusy = 0;
  int actionsUnauthorized = 0;
  int actionsInvalid = 0;
  int actionsUnknown = 0;
  int actionsTargetUnavailable = 0;
  int actionsLocalConfirmBlocked = 0;
  int actionsRepeatLimited = 0;
  int actionsSessionLostAfterAwait = 0;

  // 06-02：四类受限操作（直播/EPG/字幕/播放推送）的校验、待确认、回执计数。
  int operationRequests = 0;
  int operationValidationRejected = 0;
  int operationPendingCreated = 0;
  int operationPendingBusy = 0;
  int operationApplied = 0;
  int operationAccepted = 0;
  int operationReceiptUpdated = 0;
  int operationRejectedByTv = 0;
  int operationExpired = 0;
  int operationInvalidated = 0;
  int operationDeduplicated = 0;
  int operationSessionLostAfterApply = 0;
  int operationSubtitleBytesPeak = 0;
  int operationSubtitleTempCleared = 0;
  int operationSubtitleTempHeldBytes = 0;

  final List<Map<String, dynamic>> events = <Map<String, dynamic>>[];

  void addEvent(Map<String, dynamic> event) {
    if (events.length >= 200) events.removeAt(0);
    events.add(event);
  }

  Map<String, dynamic> toJson() => {
    'httpRequests': httpRequests,
    'httpRejected': httpRejected,
    'pairAttempts': pairAttempts,
    'pairAccepted': pairAccepted,
    'pairRejected': pairRejected,
    'pairWrongCode': pairWrongCode,
    'pairRateLimited': pairRateLimited,
    'switchRequests': switchRequests,
    'approvals': approvals,
    'rejections': rejections,
    'revokes': revokes,
    'expiries': expiries,
    'memberChanges': memberChanges,
    'permissionRevokes': permissionRevokes,
    'contextInvalidations': contextInvalidations,
    'actionsReceived': actionsReceived,
    'actionsExecuted': actionsExecuted,
    'actionsAccepted': actionsAccepted,
    'actionsRejected': actionsRejected,
    'actionsDeduplicated': actionsDeduplicated,
    'actionsBusy': actionsBusy,
    'actionsUnauthorized': actionsUnauthorized,
    'actionsInvalid': actionsInvalid,
    'actionsUnknown': actionsUnknown,
    'actionsTargetUnavailable': actionsTargetUnavailable,
    'actionsLocalConfirmBlocked': actionsLocalConfirmBlocked,
    'actionsRepeatLimited': actionsRepeatLimited,
    'actionsSessionLostAfterAwait': actionsSessionLostAfterAwait,
    'operationRequests': operationRequests,
    'operationValidationRejected': operationValidationRejected,
    'operationPendingCreated': operationPendingCreated,
    'operationPendingBusy': operationPendingBusy,
    'operationApplied': operationApplied,
    'operationAccepted': operationAccepted,
    'operationReceiptUpdated': operationReceiptUpdated,
    'operationRejectedByTv': operationRejectedByTv,
    'operationExpired': operationExpired,
    'operationInvalidated': operationInvalidated,
    'operationDeduplicated': operationDeduplicated,
    'operationSessionLostAfterApply': operationSessionLostAfterApply,
    'operationSubtitleBytesPeak': operationSubtitleBytesPeak,
    'operationSubtitleTempCleared': operationSubtitleTempCleared,
    'operationSubtitleTempHeldBytes': operationSubtitleTempHeldBytes,
    'events': List<Map<String, dynamic>>.from(events),
  };
}

/// 默认限制（可由构造参数覆盖，便于测试与后续调整）。
class TvAssistLimits {
  const TvAssistLimits({
    this.maxPairAttempts = 5,
    this.maxPendingRequests = 1,
    this.maxActionsPerSecond = 20,
    this.maxQueueDepth = 8,
    this.maxDirectionRepeats = 15,
    this.minDirectionRepeatInterval = const Duration(milliseconds: 45),
    this.maxActionTimeout = const Duration(seconds: 8),
    this.maxBodyBytes = 16 * 1024,
    this.maxActionBodyBytes = 544 * 1024,
    this.maxDedupeEntries = 200,
    this.approvedTokenGrace = const Duration(seconds: 30),
    this.ipRequestsPerTenSeconds = 60,
    this.ipFailedPairAttempts = 10,
    this.maxHoldAge = const Duration(seconds: 6),
    this.pendingOperationTtl = const Duration(seconds: 90),
    this.maxReceiptEntries = 32,
  });

  final int maxPairAttempts;
  final int maxPendingRequests;
  final int maxActionsPerSecond;
  final int maxQueueDepth;
  final int maxDirectionRepeats;
  final Duration minDirectionRepeatInterval;
  final Duration maxActionTimeout;
  final int maxBodyBytes;

  /// 动作请求体上限：需容纳 256KB 字幕正文及其 JSON 转义开销。
  final int maxActionBodyBytes;
  final int maxDedupeEntries;
  final Duration approvedTokenGrace;
  final int ipRequestsPerTenSeconds;
  final int ipFailedPairAttempts;
  final Duration maxHoldAge;

  /// 待电视本机确认操作的有效期；超时后回执为 `expired` 并回收临时内容。
  final Duration pendingOperationTtl;

  /// 内存中保留的完成回执条数上限（仅本会话）。
  final int maxReceiptEntries;
}

/// 电视端看到的待确认操作快照（只读副本；字幕正文不进入此对象与日志）。
class TvAssistPendingOperation {
  const TvAssistPendingOperation({
    required this.requestId,
    required this.action,
    required this.phoneLabel,
    required this.createdAtMs,
    required this.expiresAtMs,
    this.params = const <String, dynamic>{},
    this.subtitleBytes = 0,
    this.subtitlePreview = '',
    this.subtitleName = '',
    this.subtitleLanguage = '',
    this.contentHeld = false,
  });

  final String requestId;
  final TvAssistAction action;
  final String phoneLabel;
  final int createdAtMs;
  final int expiresAtMs;

  /// 已规整的参数副本；字幕操作不包含 `content`。
  final Map<String, dynamic> params;
  final int subtitleBytes;
  final String subtitlePreview;
  final String subtitleName;
  final String subtitleLanguage;

  /// 字幕正文是否仍由服务在内存中暂存（批准时交给电视处理器，拒绝/超时/断开即清）。
  final bool contentHeld;

  bool get isSubtitle => action == TvAssistAction.submitSubtitle;

  TvAssistLiveCandidate? get live {
    if (action != TvAssistAction.submitLive) return null;
    return TvAssistLiveCandidate.tryFromParams(params);
  }

  TvAssistEpgCandidate? get epg {
    if (action != TvAssistAction.submitEpg) return null;
    return TvAssistEpgCandidate.tryFromParams(params);
  }

  TvAssistPlaybackPush? get playback {
    if (action != TvAssistAction.pushPlayback) return null;
    return TvAssistPlaybackPush.tryFromParams(params);
  }

  /// 脱敏展示信息：只含动作、来源主机/名称/标题/字幕摘要，不含 URL 查询串、
  /// 字幕正文或令牌。
  Map<String, dynamic> toTvJson() => <String, dynamic>{
    'requestId': requestId,
    'action': action.wire,
    'phoneLabel': phoneLabel,
    'createdAtMs': createdAtMs,
    'expiresAtMs': expiresAtMs,
    'contentHeld': contentHeld,
    'source': ?switch (action) {
      TvAssistAction.submitLive => live?.displaySource,
      TvAssistAction.submitEpg => _hostOf(epg?.url),
      TvAssistAction.pushPlayback => _hostOf(playback?.url),
      _ => null,
    },
    'name': ?_nonEmpty(params['name']),
    'title': ?_nonEmpty(params['title']),
    'episodeName': ?_nonEmpty(params['episodeName']),
    if (action == TvAssistAction.pushPlayback)
      'positionMs': (params['positionMs'] as num?)?.toInt() ?? 0,
    if (isSubtitle) 'subtitleName': subtitleName,
    if (isSubtitle) 'subtitleLanguage': subtitleLanguage,
    if (isSubtitle) 'subtitleBytes': subtitleBytes,
    if (isSubtitle && subtitlePreview.isNotEmpty)
      'subtitlePreview': subtitlePreview,
  };

  static String? _hostOf(String? url) {
    final uri = Uri.tryParse(url ?? '');
    return uri == null || uri.host.isEmpty ? null : uri.host;
  }

  static String? _nonEmpty(Object? value) {
    final text = (value ?? '').toString().trim();
    return text.isEmpty ? null : text;
  }
}

/// 受限操作完成回执（同一 requestId 只产生一次最终回执；不含字幕正文）。
class TvAssistOperationReceipt {
  const TvAssistOperationReceipt({
    required this.requestId,
    required this.action,
    required this.ok,
    required this.result,
    this.reason = TvAssistRejectReason.none,
    this.retryable = false,
    this.message = '',
    this.payload = const <String, dynamic>{},
    this.atMs = 0,
  });

  final String requestId;
  final TvAssistAction action;
  final bool ok;

  /// `applied` / `rejected` / `expired` / `invalidated`。
  final String result;
  final TvAssistRejectReason reason;
  final bool retryable;
  final String message;
  final Map<String, dynamic> payload;
  final int atMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'protocolVersion': kTvAssistProtocolVersion,
    'requestId': requestId,
    'action': action.wire,
    'ok': ok,
    'result': result,
    'reason': reason.wire,
    'retryable': retryable,
    'message': message,
    'payload': payload,
    'atMs': atMs,
  };
}

/// 电视处理器（A）返回的受限操作结果：可携带脱敏的处理摘要（如新增/替换计数）。
///
/// 仍是 [TvAssistActionOutcome]，可直接由 `setActionHandler` 的回调返回。
class TvAssistOperationResult extends TvAssistActionOutcome {
  const TvAssistOperationResult({
    required super.executed,
    super.retryable,
    super.message,
    super.reason,
    this.payload = const <String, dynamic>{},
    this.result = '',
  });

  factory TvAssistOperationResult.applied({
    String message = '',
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) => TvAssistOperationResult(
    executed: true,
    message: message,
    payload: payload,
  );

  /// 电视已接收并开始异步处理，但尚未确认最终生效（例如播放推送已交给
  /// 播放器打开、尚未收到起播反馈）：回执 result=accepted，不报“已起播”。
  factory TvAssistOperationResult.accepted({
    String message = '',
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) => TvAssistOperationResult(
    executed: true,
    message: message,
    payload: payload,
    result: TvAssistResult.accepted,
  );

  factory TvAssistOperationResult.reject({
    required TvAssistRejectReason reason,
    String message = '',
    bool retryable = false,
  }) => TvAssistOperationResult(
    executed: false,
    reason: reason,
    retryable: retryable,
    message: message,
  );

  /// 只放脱敏计数/标识（如 changed、removed、pushStatus），不得放字幕正文或原始地址。
  final Map<String, dynamic> payload;

  /// 覆盖最终回执 result（为空时按 executed 取 applied/rejected）；目前仅
  /// `accepted` 用于“已接收、尚未确认起播”的中间回执。
  final String result;
}
