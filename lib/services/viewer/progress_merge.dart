// 01C-1 独立成员进度合并内核（纯 Dart，尚未接入播放器/存储/同步）。
//
// 关键约束：
// - 会话归属在打开时绑定到成员，合并只看会话绑定，不读取当前界面活动成员；
// - 进度按序号推进，允许用户回拖；不按设备时钟、不取最大播放位置；
// - 删除单条提升目标代次并使旧会话写入失效；明确重新播放才允许重建；
// - 清空提升成员清空代次，旧队列与旧同步包不能复活旧数据；
// - 待处理事件只含必要标识与进度，不含原始地址、请求头或令牌。
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/viewer_identity.dart';

enum SessionMode {
  normal,
  temporary,
  incognito;

  bool get isEphemeral => this != SessionMode.normal;

  static SessionMode? tryParse(Object? raw) {
    for (final mode in SessionMode.values) {
      if (mode.name == raw) return mode;
    }
    return null;
  }
}

/// 成员授权登记（内存实现）。凭据本身留在设备原存储，这里只记录不透明引用与代次。
class AuthorizationRegistry {
  AuthorizationRegistry({bool authorizeLegacyDefault = false}) {
    if (authorizeLegacyDefault) {
      // 旧默认成员沿用原有权限；新成员默认无授权。
      authorize(ViewerId.defaultMember, credentialRef: 'legacy-default-grant');
    }
  }

  final Map<ViewerId, _Grant> _grants = {};

  void authorize(ViewerId viewerId, {required String credentialRef}) {
    if (credentialRef.trim().isEmpty) {
      throw ArgumentError('credentialRef 不能为空');
    }
    final previous = _grants[viewerId];
    final epoch = (previous?.epoch ?? 0) + 1;
    _grants[viewerId] = _Grant(
      authorized: true,
      epoch: epoch,
      credentialRef: credentialRef,
    );
  }

  void revoke(ViewerId viewerId) {
    final previous = _grants[viewerId];
    final epoch = (previous?.epoch ?? 0) + 1;
    _grants[viewerId] = _Grant(
      authorized: false,
      epoch: epoch,
      credentialRef: previous?.credentialRef ?? '',
    );
  }

  bool isAuthorized(ViewerId viewerId) =>
      _grants[viewerId]?.authorized ?? false;

  int epochOf(ViewerId viewerId) => _grants[viewerId]?.epoch ?? 0;

  String? credentialRefOf(ViewerId viewerId) =>
      _grants[viewerId]?.credentialRef;

  /// 会话必须同时满足：成员当前有授权且授权代次与会话打开时一致。
  bool isSessionValid(PlaybackSession session) =>
      isAuthorized(session.viewerId) &&
      epochOf(session.viewerId) == session.grantEpoch;

  /// 跨重启/跨窗口持久化授权状态（只含不透明引用与代次，不含凭据原文）。
  Map<String, dynamic> exportState() => {
    'grants': {
      for (final entry in _grants.entries)
        entry.key.value: {
          'authorized': entry.value.authorized,
          'epoch': entry.value.epoch,
          'credentialRef': entry.value.credentialRef,
        },
    },
  };

  void importState(Object? raw) {
    _grants.clear();
    if (raw is! Map) return;
    final grants = raw['grants'];
    if (grants is! Map) return;
    for (final entry in grants.entries) {
      final key = entry.key?.toString() ?? '';
      final value = entry.value;
      if (key.isEmpty || value is! Map) continue;
      final authorized = value['authorized'] == true;
      final epoch = value['epoch'];
      final cred = value['credentialRef'];
      _grants[ViewerId(key)] = _Grant(
        authorized: authorized,
        epoch: epoch is int ? epoch : 0,
        credentialRef: cred is String ? cred : '',
      );
    }
  }
}

class _Grant {
  const _Grant({
    required this.authorized,
    required this.epoch,
    required this.credentialRef,
  });

  final bool authorized;
  final int epoch;
  final String credentialRef;
}

/// 一次播放会话的绑定信息。打开时确定成员/目标/代次，之后不改。
class PlaybackSession {
  const PlaybackSession({
    required this.sessionId,
    required this.viewerId,
    required this.target,
    this.mode = SessionMode.normal,
    required this.clearEpoch,
    required this.recordGeneration,
    required this.grantEpoch,
    this.explicitReplay = false,
    this.authorizationRef = '',
  });

  final String sessionId;
  final ViewerId viewerId;
  final MediaTarget target;
  final SessionMode mode;
  final int clearEpoch;
  final int recordGeneration;
  final int grantEpoch;

  /// 目标被删除后，只有明确重新播放的会话才允许从头创建新记录。
  final bool explicitReplay;

  /// 不透明授权引用（不是凭据值）；仅用于界面/审计关联，不进入待处理事件。
  final String authorizationRef;

  bool get isEphemeral => mode.isEphemeral;

  Map<String, dynamic> toJson() => {
    'sessionId': sessionId,
    'viewerId': viewerId.value,
    'target': target.toJson(),
    'mode': mode.name,
    'clearEpoch': clearEpoch,
    'recordGeneration': recordGeneration,
    'grantEpoch': grantEpoch,
    'explicitReplay': explicitReplay,
    'authorizationRef': authorizationRef,
  };

  static PlaybackSession? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final sessionId = map['sessionId'];
    final viewerId = map['viewerId'];
    final target = MediaTarget.tryFromJson(map['target']);
    final mode = SessionMode.tryParse(map['mode']);
    final clearEpoch = map['clearEpoch'];
    final recordGeneration = map['recordGeneration'];
    final grantEpoch = map['grantEpoch'];
    final explicitReplay = map['explicitReplay'];
    final authorizationRef = map['authorizationRef'];
    if (sessionId is! String || sessionId.isEmpty) return null;
    if (viewerId is! String || viewerId.isEmpty) return null;
    if (target == null || mode == null) return null;
    if (clearEpoch is! int || recordGeneration is! int || grantEpoch is! int) {
      return null;
    }
    return PlaybackSession(
      sessionId: sessionId,
      viewerId: ViewerId(viewerId),
      target: target,
      mode: mode,
      clearEpoch: clearEpoch,
      recordGeneration: recordGeneration,
      grantEpoch: grantEpoch,
      explicitReplay: explicitReplay == true,
      authorizationRef: authorizationRef is String ? authorizationRef : '',
    );
  }
}

/// 待处理/子窗口增量事件：只含必要标识与进度。
///
/// 字段白名单由 [jsonKeys] 固定；不包含 URL、请求头、Cookie、令牌等原始地址或凭据。
class PendingProgressEvent {
  const PendingProgressEvent({
    required this.idempotencyId,
    required this.sessionId,
    required this.viewerId,
    required this.target,
    required this.clearEpoch,
    required this.recordGeneration,
    required this.seq,
    required this.positionMs,
    required this.durationMs,
    this.sentAtMs = 0,
  });

  static const List<String> jsonKeys = [
    'idempotencyId',
    'sessionId',
    'viewerId',
    'target',
    'clearEpoch',
    'recordGeneration',
    'seq',
    'positionMs',
    'durationMs',
    'sentAtMs',
  ];

  final String idempotencyId;
  final String sessionId;
  final ViewerId viewerId;
  final MediaTarget target;
  final int clearEpoch;
  final int recordGeneration;
  final int seq;
  final int positionMs;
  final int durationMs;

  /// 设备时钟（仅作记录参考，不参与排序/裁决）。
  final int sentAtMs;

  Map<String, dynamic> toJson() => {
    'idempotencyId': registerSafeId('ev', idempotencyId),
    'sessionId': registerSafeId('ses', sessionId),
    'viewerId': viewerId.value,
    'target': target.toJson(),
    'clearEpoch': clearEpoch,
    'recordGeneration': recordGeneration,
    'seq': seq,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'sentAtMs': sentAtMs,
  };

  /// 严格解析；结构损坏返回 `null`，由调用方隔离，不阻塞其他会话。
  static PendingProgressEvent? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final rawId = map['idempotencyId'];
    final rawSession = map['sessionId'];
    final viewerId = map['viewerId'];
    final target = MediaTarget.tryFromJson(map['target']);
    final clearEpoch = map['clearEpoch'];
    final recordGeneration = map['recordGeneration'];
    final seq = map['seq'];
    final positionMs = map['positionMs'];
    final durationMs = map['durationMs'];
    final sentAtMs = map['sentAtMs'];
    if (rawId is! String || rawId.isEmpty) return null;
    if (rawSession is! String || rawSession.isEmpty) return null;
    if (viewerId is! String || viewerId.isEmpty) return null;
    if (target == null) return null;
    if (clearEpoch is! int || recordGeneration is! int || seq is! int) {
      return null;
    }
    if (positionMs is! int || durationMs is! int) return null;
    if (sentAtMs != null && sentAtMs is! int) return null;
    final idempotencyId = resolveSafeId(rawId);
    final sessionId = resolveSafeId(rawSession);
    return PendingProgressEvent(
      idempotencyId: idempotencyId,
      sessionId: sessionId,
      viewerId: ViewerId(viewerId),
      target: target,
      clearEpoch: clearEpoch,
      recordGeneration: recordGeneration,
      seq: seq,
      positionMs: positionMs,
      durationMs: durationMs,
      sentAtMs: sentAtMs is int ? sentAtMs : 0,
    );
  }

  @override
  String toString() =>
      'PendingProgressEvent(id=$idempotencyId, session=$sessionId, viewer=${viewerId.value}, seq=$seq, pos=$positionMs, clear=$clearEpoch, gen=$recordGeneration)';
}

/// 事件结构校验；返回 `null` 表示合法，否则返回原因标签。
String? validateProgressEvent(PendingProgressEvent event) {
  if (event.idempotencyId.trim().isEmpty) return 'idempotencyId';
  if (event.sessionId.trim().isEmpty) return 'sessionId';
  if (event.seq < 1) return 'seq';
  if (event.clearEpoch < 0) return 'clearEpoch';
  if (event.recordGeneration < 0) return 'recordGeneration';
  if (event.positionMs < 0) return 'positionMs';
  if (event.durationMs < 0) return 'durationMs';
  return null;
}

enum ProgressOutcome { accepted, ignored, conflict }

/// 稳定、可判定的合并结果原因。
enum MergeReason {
  accepted,
  duplicateIgnored,
  invalidPayload,
  unknownSession,
  sessionBindingMismatch,
  wrongViewer,
  unauthorized,
  sessionRevoked,
  sessionSuperseded,
  ephemeralNotPersisted,
  seqGap,
  staleSeq,
  futureClearEpoch,
  clearedStaleEpoch,
  futureGeneration,
  staleGeneration,
  deletedTombstone,
  replayRequired,
  notPaired,
  unknownViewer,
  bundleViewerMismatch,
  staleBundleClearEpoch,
  futureBundleClearEpoch,
  concurrentWriterConflict,
  invalidTarget,
  invalidClearEpoch,
  invalidTombstone,
}

class EventDecision {
  const EventDecision({
    required this.idempotencyId,
    required this.sessionId,
    required this.outcome,
    required this.reason,
    this.positionMs,
    this.message,
  });

  final String idempotencyId;
  final String sessionId;
  final ProgressOutcome outcome;
  final MergeReason reason;
  final int? positionMs;
  final String? message;

  bool get accepted => outcome == ProgressOutcome.accepted;

  Map<String, dynamic> toJson() => {
    'idempotencyId': idempotencyId,
    'sessionId': sessionId,
    'outcome': outcome.name,
    'reason': reason.name,
    if (positionMs != null) 'positionMs': positionMs,
    if (message != null) 'message': message,
  };

  @override
  String toString() =>
      'EventDecision($idempotencyId, ${outcome.name}, ${reason.name})';
}

class ProgressRecord {
  const ProgressRecord({
    required this.viewerId,
    required this.target,
    required this.positionMs,
    required this.durationMs,
    required this.recordGeneration,
    required this.lastSeq,
    required this.writerSessionId,
    required this.updatedAtMs,
    required this.clearEpoch,
    this.explicitReplayOf,
  });

  final ViewerId viewerId;
  final MediaTarget target;
  final int positionMs;
  final int durationMs;
  final int recordGeneration;
  final int lastSeq;
  final String writerSessionId;

  /// 写入端时钟，仅作展示/审计参考，不用于合并裁决。
  final int updatedAtMs;
  final int clearEpoch;

  /// 明确重播的因果凭据：引用被重播覆盖的墓碑 token；旧包/普通新会话没有该凭据。
  final String? explicitReplayOf;

  Map<String, dynamic> toJson() => {
    'viewerId': viewerId.value,
    'target': target.toJson(),
    'positionMs': positionMs,
    'durationMs': durationMs,
    'recordGeneration': recordGeneration,
    'lastSeq': lastSeq,
    'writerSessionId': registerSafeId('ses', writerSessionId),
    'updatedAtMs': updatedAtMs,
    'clearEpoch': clearEpoch,
    if (explicitReplayOf != null) 'explicitReplayOf': explicitReplayOf,
  };

  static ProgressRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final viewerId = map['viewerId'];
    final target = MediaTarget.tryFromJson(map['target']);
    final positionMs = map['positionMs'];
    final durationMs = map['durationMs'];
    final recordGeneration = map['recordGeneration'];
    final lastSeq = map['lastSeq'];
    final rawWriter = map['writerSessionId'];
    final updatedAtMs = map['updatedAtMs'];
    final clearEpoch = map['clearEpoch'];
    final explicitReplayOf = map['explicitReplayOf'];
    if (viewerId is! String || viewerId.isEmpty) return null;
    if (target == null) return null;
    if (positionMs is! int || durationMs is! int) return null;
    if (recordGeneration is! int || lastSeq is! int) return null;
    if (rawWriter is! String || rawWriter.isEmpty) return null;
    final writerSessionId = resolveSafeId(rawWriter);
    if (updatedAtMs is! int || clearEpoch is! int) return null;
    if (positionMs < 0 || durationMs < 0) return null;
    if (explicitReplayOf != null && explicitReplayOf is! String) return null;
    return ProgressRecord(
      viewerId: ViewerId(viewerId),
      target: target,
      positionMs: positionMs,
      durationMs: durationMs,
      recordGeneration: recordGeneration,
      lastSeq: lastSeq,
      writerSessionId: writerSessionId,
      updatedAtMs: updatedAtMs,
      clearEpoch: clearEpoch,
      explicitReplayOf: explicitReplayOf is String ? explicitReplayOf : null,
    );
  }

  @override
  String toString() =>
      'ProgressRecord(${viewerId.value}, ${target.key}, pos=$positionMs, gen=$recordGeneration, seq=$lastSeq, writer=$writerSessionId, clear=$clearEpoch)';
}

class RecordTombstone {
  const RecordTombstone({
    required this.targetKey,
    required this.recordGeneration,
    required this.deletedAtMs,
    required this.deletedBySessionId,
    required this.clearEpoch,
    this.deletionToken,
  });

  final String targetKey;
  final int recordGeneration;
  final int deletedAtMs;
  final String deletedBySessionId;
  final int clearEpoch;

  /// 删除消息的可比较因果 token；同一墓碑重复包/跨进程序列化保持稳定。
  final String? deletionToken;

  String get token {
    final explicit = deletionToken;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final digest = sha256.convert(
      utf8.encode(
        jsonEncode([
          'tomb',
          targetKey,
          recordGeneration,
          deletedAtMs,
          deletedBySessionId,
          clearEpoch,
        ]),
      ),
    );
    return 'tomb-${digest.toString().substring(0, 24)}';
  }

  Map<String, dynamic> toJson() => {
    'targetKey': targetKey,
    'recordGeneration': recordGeneration,
    'deletedAtMs': deletedAtMs,
    'deletedBySessionId': registerSafeId('ses', deletedBySessionId),
    'clearEpoch': clearEpoch,
    'deletionToken': token,
  };

  static RecordTombstone? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final targetKey = map['targetKey'];
    final recordGeneration = map['recordGeneration'];
    final deletedAtMs = map['deletedAtMs'];
    final rawDeletedBy = map['deletedBySessionId'];
    final clearEpoch = map['clearEpoch'];
    final token = map['deletionToken'];
    if (targetKey is! String || targetKey.isEmpty) return null;
    if (recordGeneration is! int || deletedAtMs is! int || clearEpoch is! int) {
      return null;
    }
    if (rawDeletedBy is! String) return null;
    if (token != null && token is! String) return null;
    return RecordTombstone(
      targetKey: targetKey,
      recordGeneration: recordGeneration,
      deletedAtMs: deletedAtMs,
      deletedBySessionId: resolveSafeId(rawDeletedBy),
      clearEpoch: clearEpoch,
      deletionToken: token is String && token.isNotEmpty ? token : null,
    );
  }
}

/// 单个成员的可持久化进度状态（含墓碑、清空代次、写入权、去重账本）。
class ViewerProgressState {
  const ViewerProgressState({
    required this.viewerId,
    this.clearEpoch = 0,
    this.lastClearedAtMs,
    this.records = const {},
    this.tombstones = const {},
    this.writerSessions = const {},
    this.sessionLastSeq = const {},
    this.appliedEventIds = const {},
  });

  factory ViewerProgressState.initial(ViewerId viewerId) =>
      ViewerProgressState(viewerId: viewerId);

  final ViewerId viewerId;
  final int clearEpoch;
  final int? lastClearedAtMs;

  /// 目标键 → 当前记录。
  final Map<String, ProgressRecord> records;

  /// 目标键 → 删除墓碑（保留历史，不因重建而删除）。
  final Map<String, RecordTombstone> tombstones;

  /// 目标键 → 当前拥有写入权的会话；新会话打开即接管，旧会话晚到被拒。
  final Map<String, String> writerSessions;

  /// 会话 → 最后已应用序号。
  final Map<String, int> sessionLastSeq;

  /// 已应用事件的幂等 ID（重放不重复生效）。
  final Set<String> appliedEventIds;

  /// 目标的当前代次（记录与墓碑取较大者）。
  int generationOf(MediaTarget target) {
    final key = target.key;
    final record = records[key];
    final tombstone = tombstones[key];
    var generation = 0;
    if (record != null && record.recordGeneration > generation) {
      generation = record.recordGeneration;
    }
    if (tombstone != null && tombstone.recordGeneration > generation) {
      generation = tombstone.recordGeneration;
    }
    return generation;
  }

  ViewerProgressState copyWith({
    int? clearEpoch,
    int? lastClearedAtMs,
    Map<String, ProgressRecord>? records,
    Map<String, RecordTombstone>? tombstones,
    Map<String, String>? writerSessions,
    Map<String, int>? sessionLastSeq,
    Set<String>? appliedEventIds,
  }) => ViewerProgressState(
    viewerId: viewerId,
    clearEpoch: clearEpoch ?? this.clearEpoch,
    lastClearedAtMs: lastClearedAtMs ?? this.lastClearedAtMs,
    records: records ?? this.records,
    tombstones: tombstones ?? this.tombstones,
    writerSessions: writerSessions ?? this.writerSessions,
    sessionLastSeq: sessionLastSeq ?? this.sessionLastSeq,
    appliedEventIds: appliedEventIds ?? this.appliedEventIds,
  );
}

class ProgressMergeResult {
  const ProgressMergeResult({required this.state, required this.decision});

  final ViewerProgressState state;
  final EventDecision decision;
}

EventDecision _decision(
  PendingProgressEvent event,
  ProgressOutcome outcome,
  MergeReason reason, {
  int? positionMs,
  String? message,
}) => EventDecision(
  idempotencyId: event.idempotencyId,
  sessionId: event.sessionId,
  outcome: outcome,
  reason: reason,
  positionMs: positionMs,
  message: message,
);

/// 打开会话时登记目标写入权（纯函数）。
///
/// 只修改该会话所属成员的状态；新会话接管同一目标的写入权；目标已删除且
/// 不是明确重新播放时不授予写入权（后续事件返回 replayRequired）。
ViewerProgressState openSessionState({
  required ViewerProgressState state,
  required PlaybackSession session,
}) {
  if (state.viewerId != session.viewerId) return state;
  if (session.mode.isEphemeral) return state;
  final targetKey = session.target.key;
  final currentGeneration = state.generationOf(session.target);
  if (session.recordGeneration != currentGeneration) return state;
  final hasTombstone = state.tombstones.containsKey(targetKey);
  final hasRecord = state.records.containsKey(targetKey);
  if (!hasRecord && hasTombstone && !session.explicitReplay) {
    // 删除后未明确重新播放：不授予写入权，旧数据也不会复活。
    final writers = Map<String, String>.from(state.writerSessions)
      ..remove(targetKey);
    return state.copyWith(writerSessions: writers);
  }
  final writers = Map<String, String>.from(state.writerSessions);
  writers[targetKey] = session.sessionId;
  return state.copyWith(writerSessions: writers);
}

/// 纯函数：把一条进度事件合并进成员状态。
ProgressMergeResult applyProgressEvent({
  required ViewerProgressState state,
  required PlaybackSession session,
  required PendingProgressEvent event,
  required AuthorizationRegistry auth,
}) {
  final invalid = validateProgressEvent(event);
  if (invalid != null) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.invalidPayload,
        message: '字段非法：$invalid',
      ),
    );
  }
  if (event.sessionId != session.sessionId) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.sessionBindingMismatch,
        message: '事件会话与打开时会话不一致',
      ),
    );
  }
  if (event.viewerId != session.viewerId ||
      state.viewerId != session.viewerId) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.wrongViewer,
        message: '事件/会话归属成员与目标状态不一致',
      ),
    );
  }
  if (event.target != session.target) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.sessionBindingMismatch,
        message: '事件目标与打开时目标不一致',
      ),
    );
  }
  if (event.clearEpoch != session.clearEpoch ||
      event.recordGeneration != session.recordGeneration) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.sessionBindingMismatch,
        message: '事件代次与会话打开时绑定不一致',
      ),
    );
  }
  if (session.mode.isEphemeral) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.ephemeralNotPersisted,
      ),
    );
  }
  if (state.appliedEventIds.contains(event.idempotencyId)) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.duplicateIgnored,
      ),
    );
  }
  if (!auth.isAuthorized(session.viewerId)) {
    final reason = auth.epochOf(session.viewerId) != session.grantEpoch
        ? MergeReason.sessionRevoked
        : MergeReason.unauthorized;
    return ProgressMergeResult(
      state: state,
      decision: _decision(event, ProgressOutcome.ignored, reason),
    );
  }
  if (auth.epochOf(session.viewerId) != session.grantEpoch) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.sessionRevoked,
      ),
    );
  }
  if (event.clearEpoch < state.clearEpoch) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.clearedStaleEpoch,
      ),
    );
  }
  if (event.clearEpoch > state.clearEpoch) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.futureClearEpoch,
      ),
    );
  }
  final targetKey = event.target.key;
  final currentGeneration = state.generationOf(event.target);
  if (event.recordGeneration < currentGeneration) {
    final blockedByDelete =
        !state.records.containsKey(targetKey) &&
        state.tombstones.containsKey(targetKey);
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        blockedByDelete
            ? MergeReason.deletedTombstone
            : MergeReason.staleGeneration,
      ),
    );
  }
  if (event.recordGeneration > currentGeneration) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.futureGeneration,
      ),
    );
  }
  final tombstone = state.tombstones[targetKey];
  final existingRecord = state.records[targetKey];
  if (existingRecord == null &&
      tombstone != null &&
      tombstone.recordGeneration == currentGeneration &&
      !session.explicitReplay) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.replayRequired,
        message: '目标已删除，需要明确重新播放才能创建新记录',
      ),
    );
  }
  final writer = state.writerSessions[targetKey];
  if (writer == null) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.sessionBindingMismatch,
        message: '该会话未取得目标写入权',
      ),
    );
  }
  if (writer != session.sessionId) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.ignored,
        MergeReason.sessionSuperseded,
      ),
    );
  }
  final lastSeq = state.sessionLastSeq[session.sessionId] ?? 0;
  if (event.seq <= lastSeq) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(event, ProgressOutcome.ignored, MergeReason.staleSeq),
    );
  }
  if (event.seq > lastSeq + 1) {
    return ProgressMergeResult(
      state: state,
      decision: _decision(
        event,
        ProgressOutcome.conflict,
        MergeReason.seqGap,
        message: '缺少序号 ${lastSeq + 1}',
      ),
    );
  }
  final explicitReplayOf =
      existingRecord?.explicitReplayOf ??
      (session.explicitReplay &&
              tombstone != null &&
              tombstone.recordGeneration == event.recordGeneration
          ? tombstone.token
          : null);
  final record = ProgressRecord(
    viewerId: session.viewerId,
    target: event.target,
    positionMs: event.positionMs,
    durationMs: event.durationMs,
    recordGeneration: event.recordGeneration,
    lastSeq: event.seq,
    writerSessionId: session.sessionId,
    updatedAtMs: event.sentAtMs,
    clearEpoch: state.clearEpoch,
    explicitReplayOf: explicitReplayOf,
  );
  final records = Map<String, ProgressRecord>.from(state.records)
    ..[targetKey] = record;
  final sessionLastSeq = Map<String, int>.from(state.sessionLastSeq)
    ..[session.sessionId] = event.seq;
  final applied = Set<String>.from(state.appliedEventIds)
    ..add(event.idempotencyId);
  return ProgressMergeResult(
    state: state.copyWith(
      records: records,
      sessionLastSeq: sessionLastSeq,
      appliedEventIds: applied,
    ),
    decision: _decision(
      event,
      ProgressOutcome.accepted,
      MergeReason.accepted,
      positionMs: event.positionMs,
    ),
  );
}

/// 批量合并：按同一会话内序号升序应用（乱序到达也能得到确定结果）。
List<ProgressMergeResult> applyProgressBatch({
  required ViewerProgressState state,
  required PlaybackSession session,
  required Iterable<PendingProgressEvent> events,
  required AuthorizationRegistry auth,
}) {
  final ordered = events.toList()
    ..sort((a, b) {
      if (a.sessionId != b.sessionId) {
        return a.sessionId.compareTo(b.sessionId);
      }
      return a.seq.compareTo(b.seq);
    });
  final results = <ProgressMergeResult>[];
  var current = state;
  for (final event in ordered) {
    final result = applyProgressEvent(
      state: current,
      session: session,
      event: event,
      auth: auth,
    );
    current = result.state;
    results.add(result);
  }
  return results;
}

/// 删除单条：提升目标代次并保留墓碑；旧会话/旧代次事件随即失效。
ViewerProgressState deleteProgressRecordState({
  required ViewerProgressState state,
  required MediaTarget target,
  required String deletedBySessionId,
  int? deletedAtMs,
}) {
  final targetKey = target.key;
  final nextGeneration = state.generationOf(target) + 1;
  final records = Map<String, ProgressRecord>.from(state.records)
    ..remove(targetKey);
  final tombstones = Map<String, RecordTombstone>.from(state.tombstones)
    ..[targetKey] = RecordTombstone(
      targetKey: targetKey,
      recordGeneration: nextGeneration,
      deletedAtMs: deletedAtMs ?? 0,
      deletedBySessionId: deletedBySessionId,
      clearEpoch: state.clearEpoch,
    );
  final writers = Map<String, String>.from(state.writerSessions)
    ..remove(targetKey);
  return state.copyWith(
    records: records,
    tombstones: tombstones,
    writerSessions: writers,
  );
}

/// 清空成员记录：提升清空代次，移除当前记录/墓碑/写入权。
ViewerProgressState clearViewerState({
  required ViewerProgressState state,
  int? clearedAtMs,
}) => state.copyWith(
  clearEpoch: state.clearEpoch + 1,
  lastClearedAtMs: clearedAtMs ?? state.lastClearedAtMs,
  records: const {},
  tombstones: const {},
  writerSessions: const {},
  sessionLastSeq: const {},
);

/// 成员进度同步包（与旧端 v2 SyncBundle 分开的资源；按成员显式配对传输）。
class ViewerSyncBundle {
  const ViewerSyncBundle({
    required this.viewerId,
    required this.clearEpoch,
    this.exportedAtMs = 0,
    this.lastClearedAtMs,
    this.records = const [],
    this.tombstones = const [],
  });

  final ViewerId viewerId;
  final int clearEpoch;
  final int exportedAtMs;
  final int? lastClearedAtMs;
  final List<ProgressRecord> records;
  final List<RecordTombstone> tombstones;

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'viewerId': viewerId.value,
    'clearEpoch': clearEpoch,
    'exportedAtMs': exportedAtMs,
    if (lastClearedAtMs != null) 'lastClearedAtMs': lastClearedAtMs,
    'records': records.map((e) => e.toJson()).toList(),
    'tombstones': tombstones.map((e) => e.toJson()).toList(),
  };

  static ViewerSyncBundle? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final viewerId = map['viewerId'];
    final clearEpoch = map['clearEpoch'];
    final exportedAtMs = map['exportedAtMs'];
    final lastClearedAtMs = map['lastClearedAtMs'];
    if (viewerId is! String || viewerId.isEmpty) return null;
    if (clearEpoch is! int || exportedAtMs is! int) return null;
    if (lastClearedAtMs != null && lastClearedAtMs is! int) return null;
    final records = <ProgressRecord>[];
    final rawRecords = map['records'];
    if (rawRecords is List) {
      for (final rawRecord in rawRecords) {
        final record = ProgressRecord.tryFromJson(rawRecord);
        if (record != null) records.add(record);
      }
    }
    final tombstones = <RecordTombstone>[];
    final rawTombstones = map['tombstones'];
    if (rawTombstones is List) {
      for (final rawTombstone in rawTombstones) {
        final tombstone = RecordTombstone.tryFromJson(rawTombstone);
        if (tombstone != null) tombstones.add(tombstone);
      }
    }
    return ViewerSyncBundle(
      viewerId: ViewerId(viewerId),
      clearEpoch: clearEpoch,
      exportedAtMs: exportedAtMs,
      lastClearedAtMs: lastClearedAtMs is int ? lastClearedAtMs : null,
      records: records,
      tombstones: tombstones,
    );
  }
}

ViewerSyncBundle exportViewerBundle(
  ViewerProgressState state, {
  int exportedAtMs = 0,
}) => ViewerSyncBundle(
  viewerId: state.viewerId,
  clearEpoch: state.clearEpoch,
  exportedAtMs: exportedAtMs,
  lastClearedAtMs: state.lastClearedAtMs,
  records: state.records.values.toList(),
  tombstones: state.tombstones.values.toList(),
);

class BundleImportResult {
  const BundleImportResult({
    required this.state,
    required this.appliedRecords,
    required this.rejectedRecords,
    required this.reasons,
    this.appliedTombstones = 0,
  });

  final ViewerProgressState state;
  final int appliedRecords;
  final int rejectedRecords;
  final List<MergeReason> reasons;
  final int appliedTombstones;
}

/// 导入成员同步包：严格按成员身份、清空代次、目标代次校验，旧快照不复活。
BundleImportResult importViewerSyncBundle({
  required ViewerProgressState state,
  required ViewerSyncBundle bundle,
}) {
  if (bundle.viewerId != state.viewerId) {
    return BundleImportResult(
      state: state,
      appliedRecords: 0,
      rejectedRecords: bundle.records.length,
      reasons: const [MergeReason.bundleViewerMismatch],
    );
  }
  if (bundle.clearEpoch < state.clearEpoch) {
    return BundleImportResult(
      state: state,
      appliedRecords: 0,
      rejectedRecords: bundle.records.length,
      reasons: const [MergeReason.staleBundleClearEpoch],
    );
  }
  if (bundle.clearEpoch > state.clearEpoch) {
    return BundleImportResult(
      state: state,
      appliedRecords: 0,
      rejectedRecords: bundle.records.length,
      reasons: const [MergeReason.futureBundleClearEpoch],
    );
  }
  final records = Map<String, ProgressRecord>.from(state.records);
  final tombstones = Map<String, RecordTombstone>.from(state.tombstones);
  final writers = Map<String, String>.from(state.writerSessions);
  final sessionLastSeq = Map<String, int>.from(state.sessionLastSeq);
  final reasons = <MergeReason>[];
  var applied = 0;
  var rejected = 0;
  var appliedTombstones = 0;

  // 先应用远端删除标记：较新的删除标记要同时移除本地旧记录，
  // 不能只在导入记录时逐条拒绝而把本地旧正文留在状态里。
  for (final tombstone in bundle.tombstones) {
    if (tombstone.targetKey.trim().isEmpty) {
      rejected++;
      reasons.add(MergeReason.invalidTombstone);
      continue;
    }
    // 墓碑 clearEpoch 必须与包头和本地一致，不能跨清空代次误删。
    if (tombstone.clearEpoch != bundle.clearEpoch ||
        tombstone.clearEpoch != state.clearEpoch) {
      rejected++;
      reasons.add(MergeReason.invalidClearEpoch);
      continue;
    }
    final existing = tombstones[tombstone.targetKey];
    final isNewer =
        existing == null ||
        tombstone.recordGeneration > existing.recordGeneration;
    if (existing == null) {
      tombstones[tombstone.targetKey] = tombstone;
      appliedTombstones++;
    } else if (isNewer) {
      tombstones[tombstone.targetKey] = tombstone;
      appliedTombstones++;
    } else if (tombstone.recordGeneration == existing.recordGeneration &&
        tombstone.clearEpoch == existing.clearEpoch &&
        tombstone.deletedAtMs == existing.deletedAtMs) {
      // 重复墓碑，忽略；但下面仍不能清掉有因果凭据的明确重播记录。
    }
    final effective = tombstones[tombstone.targetKey];
    if (effective == null) continue;
    final local = records[tombstone.targetKey];
    if (local == null) continue;
    final olderGeneration = local.recordGeneration < effective.recordGeneration;
    final sameGenerationWithoutReplayProof =
        local.recordGeneration == effective.recordGeneration &&
        local.explicitReplayOf != effective.token;
    if (olderGeneration || sameGenerationWithoutReplayProof) {
      records.remove(tombstone.targetKey);
      writers.remove(tombstone.targetKey);
    }
  }
  for (final record in bundle.records) {
    if (record.viewerId != state.viewerId) {
      rejected++;
      reasons.add(MergeReason.wrongViewer);
      continue;
    }
    // 每条记录 clearEpoch 必须与包头和本地一致，否则拒绝且不改写入权。
    if (record.clearEpoch != bundle.clearEpoch ||
        record.clearEpoch != state.clearEpoch) {
      rejected++;
      reasons.add(MergeReason.invalidClearEpoch);
      continue;
    }
    // 拒绝空目标，避免污染记录表或写入权。
    if (record.target.source.siteKey.trim().isEmpty &&
        record.target.source.vodId.trim().isEmpty &&
        record.target.source.opaqueRef == null) {
      rejected++;
      reasons.add(MergeReason.invalidTarget);
      continue;
    }
    final targetKey = record.target.key;
    final currentGeneration = _generationFromMaps(
      records,
      tombstones,
      targetKey,
    );
    if (record.recordGeneration < currentGeneration) {
      rejected++;
      reasons.add(
        tombstones.containsKey(targetKey) && !records.containsKey(targetKey)
            ? MergeReason.deletedTombstone
            : MergeReason.staleGeneration,
      );
      continue;
    }
    if (record.recordGeneration > currentGeneration) {
      rejected++;
      reasons.add(MergeReason.futureGeneration);
      continue;
    }
    final tombstone = tombstones[targetKey];
    final existing = records[targetKey];
    if (tombstone != null && existing == null) {
      // 同代墓碑 + 同代新记录：必须有指向该墓碑 token 的明确重播因果凭据；
      // 不同会话 ID 本身不证明用户主动重播。
      final explicitReplay =
          tombstone.recordGeneration == record.recordGeneration &&
          record.explicitReplayOf != null &&
          record.explicitReplayOf == tombstone.token;
      if (!explicitReplay) {
        rejected++;
        reasons.add(MergeReason.deletedTombstone);
        continue;
      }
    }
    if (existing != null) {
      if (existing.recordGeneration == record.recordGeneration &&
          existing.writerSessionId == record.writerSessionId) {
        if (record.lastSeq > existing.lastSeq) {
          // 同写入会话更高序号：接受（允许用户回拖到更小位置），不按最大值拒绝。
          records[targetKey] = record;
          final last = sessionLastSeq[record.writerSessionId] ?? 0;
          if (record.lastSeq > last) {
            sessionLastSeq[record.writerSessionId] = record.lastSeq;
          }
          applied++;
        } else if (record.lastSeq == existing.lastSeq &&
            record.positionMs == existing.positionMs) {
          rejected++;
          reasons.add(MergeReason.duplicateIgnored);
        } else {
          rejected++;
          reasons.add(MergeReason.staleSeq);
        }
      } else if (existing.recordGeneration != record.recordGeneration) {
        rejected++;
        reasons.add(
          record.recordGeneration > existing.recordGeneration
              ? MergeReason.futureGeneration
              : MergeReason.staleGeneration,
        );
      } else if (existing.writerSessionId == record.writerSessionId &&
          existing.lastSeq == record.lastSeq &&
          existing.positionMs == record.positionMs) {
        rejected++;
        reasons.add(MergeReason.duplicateIgnored);
      } else {
        // 跨会话冲突：不按位置/序号猜测胜者，拒绝并保留本地。
        rejected++;
        reasons.add(MergeReason.concurrentWriterConflict);
      }
      continue;
    }
    records[targetKey] = record;
    writers[targetKey] = record.writerSessionId;
    final last = sessionLastSeq[record.writerSessionId] ?? 0;
    if (record.lastSeq > last) {
      sessionLastSeq[record.writerSessionId] = record.lastSeq;
    }
    applied++;
  }
  final next = state.copyWith(
    records: records,
    tombstones: tombstones,
    writerSessions: writers,
    sessionLastSeq: sessionLastSeq,
  );
  return BundleImportResult(
    state: next,
    appliedRecords: applied,
    rejectedRecords: rejected,
    reasons: reasons,
    appliedTombstones: appliedTombstones,
  );
}

int _generationFromMaps(
  Map<String, ProgressRecord> records,
  Map<String, RecordTombstone> tombstones,
  String targetKey,
) {
  var generation = 0;
  final record = records[targetKey];
  if (record != null && record.recordGeneration > generation) {
    generation = record.recordGeneration;
  }
  final tombstone = tombstones[targetKey];
  if (tombstone != null && tombstone.recordGeneration > generation) {
    generation = tombstone.recordGeneration;
  }
  return generation;
}
