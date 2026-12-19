// 01C-1 成员进度内存服务与待处理队列（尚未接入真实存储/窗口通道）。
//
// 模拟边界（报告中必须注明）：
// - 所有存储都是本进程内存对象，不是磁盘 durable 写入，也不代表断电恢复；
// - 子窗口只写独立的按会话待处理队列，正式成员状态只能由主窗口重放写入；
// - 临时/无痕会话不写入任何持久化输出、队列或关联。
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/viewer_identity.dart';
import 'legacy_sync_guard.dart';
import 'progress_merge.dart';

class InMemoryViewerStorage {
  final Map<ViewerId, ViewerProgressState> viewers = {};

  /// 主窗口打开的会话绑定。
  final Map<String, PlaybackSession> sessions = {};

  /// 子窗口会话绑定（独立于正式成员状态；主窗口重放时再次校验）。
  final Map<String, PlaybackSession> childSessions = {};

  /// 合法待确认事件的最小可核验绑定：会话关闭后可复查撤权/删除/清空/接管。
  final Map<String, PlaybackSession> pendingBindings = {};

  /// 冲突/缺号事件的有限重试计数（超过上限后隔离，不无限重排）。
  final Map<String, int> retryAttempts = {};

  static const int maxConflictRetries = 3;

  /// 独立按会话待处理队列（原始 JSON，便于模拟损坏项）；不含地址或令牌。
  final List<Map<String, dynamic>> pendingQueue = [];

  /// 无法解析/结构损坏的事件隔离区，不阻塞其他会话。
  final List<Map<String, dynamic>> quarantined = [];

  /// 已显式配对设备上尚未识别的远端成员同步包，保留待预览映射。
  final List<ViewerSyncBundle> pendingUnknownMemberBundles = [];

  /// 普通流转已明确绑定并落盘的记录（临时/无痕不得出现）。
  final List<Map<String, dynamic>> transferDeliveries = [];

  /// 本机已登记成员。
  final Set<ViewerId> knownViewers = {};
}

/// 同步包导入通道：旧版本地恢复与远端接收分入口，远端接收必须有完整配对上下文。
enum BundleImportChannel { localRestore, remoteReceive }

class ViewerCommandResult {
  const ViewerCommandResult({
    required this.ok,
    required this.reason,
    required this.state,
  });

  final bool ok;
  final MergeReason reason;
  final ViewerProgressState state;
}

class ReplaySummary {
  const ReplaySummary({
    required this.ran,
    required this.accepted,
    required this.ignored,
    required this.conflicts,
    required this.quarantined,
    required this.decisions,
    required this.pendingAfter,
  });

  final bool ran;
  final int accepted;
  final int ignored;
  final int conflicts;
  final int quarantined;
  final List<EventDecision> decisions;
  final int pendingAfter;
}

class TransferOutcome {
  const TransferOutcome({
    required this.delivered,
    required this.persisted,
    required this.reason,
    this.event,
    this.decision,
  });

  final bool delivered;
  final bool persisted;
  final MergeReason reason;
  final PendingProgressEvent? event;
  final EventDecision? decision;
}

class BundleImportOutcome {
  const BundleImportOutcome({
    required this.applied,
    required this.appliedRecords,
    required this.rejectedRecords,
    required this.reasons,
    required this.pendingUnknown,
    required this.state,
    this.appliedTombstones = 0,
    this.pendingConfirmation = false,
  });

  final bool applied;
  final int appliedRecords;
  final int rejectedRecords;
  final List<MergeReason> reasons;
  final bool pendingUnknown;
  final ViewerProgressState state;
  final int appliedTombstones;

  /// 未来清空代次等待成员确认，不自动应用。
  final bool pendingConfirmation;
}

class ViewerProgressService {
  ViewerProgressService({
    InMemoryViewerStorage? storage,
    AuthorizationRegistry? auth,
  }) : storage = storage ?? InMemoryViewerStorage(),
       auth = auth ?? AuthorizationRegistry();

  final InMemoryViewerStorage storage;
  final AuthorizationRegistry auth;

  /// 仅模拟界面“当前活动成员”。会话归属永远来自打开时的绑定，不读这里。
  ViewerId? activeViewerId;

  ViewerProgressState stateOf(ViewerId viewerId) =>
      storage.viewers[viewerId] ?? ViewerProgressState.initial(viewerId);

  void _saveState(ViewerProgressState state) {
    storage.viewers[state.viewerId] = state;
  }

  /// 主窗口打开会话：绑定成员/目标/代次，并在授权有效时取得目标写入权。
  PlaybackSession openSession({
    required String sessionId,
    required ViewerId viewerId,
    required MediaTarget target,
    SessionMode mode = SessionMode.normal,
    bool explicitReplay = false,
    String authorizationRef = '',
  }) {
    final state = stateOf(viewerId);
    final session = PlaybackSession(
      sessionId: sessionId,
      viewerId: viewerId,
      target: target,
      mode: mode,
      clearEpoch: state.clearEpoch,
      recordGeneration: state.generationOf(target),
      grantEpoch: auth.epochOf(viewerId),
      explicitReplay: explicitReplay,
      authorizationRef: authorizationRef,
    );
    if (session.isEphemeral) {
      // 临时/无痕会话不进入任何持久化登记。
      return session;
    }
    storage.sessions[sessionId] = session;
    if (auth.isSessionValid(session)) {
      _saveState(openSessionState(state: state, session: session));
    }
    return session;
  }

  /// 子窗口登记会话：只记录绑定元数据，不写正式成员状态。
  PlaybackSession registerChildSession({
    required String sessionId,
    required ViewerId viewerId,
    required MediaTarget target,
    SessionMode mode = SessionMode.normal,
    bool explicitReplay = false,
    String authorizationRef = '',
  }) {
    final state = stateOf(viewerId);
    final session = PlaybackSession(
      sessionId: sessionId,
      viewerId: viewerId,
      target: target,
      mode: mode,
      clearEpoch: state.clearEpoch,
      recordGeneration: state.generationOf(target),
      grantEpoch: auth.epochOf(viewerId),
      explicitReplay: explicitReplay,
      authorizationRef: authorizationRef,
    );
    if (session.isEphemeral) return session;
    storage.childSessions[sessionId] = session;
    return session;
  }

  /// 主窗口直接串行写入一条事件。
  EventDecision submitEvent(
    PlaybackSession session,
    PendingProgressEvent event,
  ) {
    if (session.isEphemeral) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.ignored,
        reason: MergeReason.ephemeralNotPersisted,
      );
    }
    // 先核对传入会话与事件本身的绑定：A 会话参数 + 字段自洽的 B 事件
    // 绝不能借 event.sessionId 查到 B 并把进度写到 B。
    if (event.sessionId != session.sessionId) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.sessionBindingMismatch,
      );
    }
    if (event.viewerId != session.viewerId) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.ignored,
        reason: MergeReason.wrongViewer,
      );
    }
    if (event.target != session.target ||
        event.clearEpoch != session.clearEpoch ||
        event.recordGeneration != session.recordGeneration) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.sessionBindingMismatch,
      );
    }
    final bound = storage.sessions[session.sessionId];
    if (bound == null) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.unknownSession,
      );
    }
    if (bound.viewerId != session.viewerId ||
        bound.target != session.target ||
        bound.clearEpoch != session.clearEpoch ||
        bound.recordGeneration != session.recordGeneration ||
        bound.grantEpoch != session.grantEpoch) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.sessionBindingMismatch,
      );
    }
    // 注意：这里只用打开时绑定的 bound.viewerId，绝不使用 activeViewerId。
    final state = stateOf(bound.viewerId);
    final result = applyProgressEvent(
      state: state,
      session: bound,
      event: event,
      auth: auth,
    );
    if (!identical(result.state, state)) {
      _saveState(result.state);
    }
    return result.decision;
  }

  /// 子窗口只发送增量到独立按会话待处理队列；不修改正式成员状态。
  EventDecision enqueueChildIncrement(
    PlaybackSession session,
    PendingProgressEvent event,
  ) {
    if (session.isEphemeral) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.ignored,
        reason: MergeReason.ephemeralNotPersisted,
      );
    }
    final invalid = validateProgressEvent(event);
    if (invalid != null) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.ignored,
        reason: MergeReason.invalidPayload,
        message: invalid,
      );
    }
    if (event.sessionId != session.sessionId ||
        event.viewerId != session.viewerId ||
        event.target != session.target ||
        event.clearEpoch != session.clearEpoch ||
        event.recordGeneration != session.recordGeneration) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.sessionBindingMismatch,
      );
    }
    if (!storage.childSessions.containsKey(session.sessionId) &&
        !storage.sessions.containsKey(session.sessionId)) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.unknownSession,
      );
    }
    // 撤权后禁止新入队。
    if (!auth.isSessionValid(session)) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.ignored,
        reason: auth.isAuthorized(session.viewerId)
            ? MergeReason.sessionRevoked
            : MergeReason.unauthorized,
      );
    }
    // 保留最小可核验绑定（不含授权引用原文），供会话关闭/重启后重放复查。
    storage.pendingBindings[session.sessionId] = PlaybackSession(
      sessionId: session.sessionId,
      viewerId: session.viewerId,
      target: session.target,
      mode: session.mode,
      clearEpoch: session.clearEpoch,
      recordGeneration: session.recordGeneration,
      grantEpoch: session.grantEpoch,
      explicitReplay: session.explicitReplay,
    );
    storage.pendingQueue.add(event.toJson());
    return EventDecision(
      idempotencyId: event.idempotencyId,
      sessionId: event.sessionId,
      outcome: ProgressOutcome.accepted,
      reason: MergeReason.accepted,
      positionMs: event.positionMs,
      message: 'queuedForMainWindow',
    );
  }

  Map<String, dynamic> _sanitizedQuarantine(
    Map<String, dynamic> raw,
    String reason,
  ) {
    final id = raw['idempotencyId'];
    final sid = raw['sessionId'];
    String hashOf(Object? value) => value is String && value.isNotEmpty
        ? sha256.convert(utf8.encode(value)).toString().substring(0, 16)
        : '';
    return {
      'quarantined': true,
      'reason': reason,
      'idRef': hashOf(id),
      'sessionRef': hashOf(sid),
      'fieldCount': raw.length,
    };
  }

  /// 主窗口重放待处理队列。
  ///
  /// - [mainWindowAvailable]=false 时不做任何重放；
  /// - [acknowledge]=false 模拟“已应用但未确认即崩溃”，队列保留，重启再次重放；
  /// - 会话关闭后仍保留最小可核验绑定；重放时复查撤权、删除、清空、新会话接管；
  /// - 损坏/永久无效项进入脱敏隔离区，不阻塞其他会话；冲突缺号重试有界。
  ReplaySummary replayPendingQueue({
    bool mainWindowAvailable = true,
    bool acknowledge = true,
  }) {
    if (!mainWindowAvailable) {
      return ReplaySummary(
        ran: false,
        accepted: 0,
        ignored: 0,
        conflicts: 0,
        quarantined: 0,
        decisions: const [],
        pendingAfter: storage.pendingQueue.length,
      );
    }
    final snapshot = List<Map<String, dynamic>>.from(storage.pendingQueue);
    storage.pendingQueue.clear();
    final decisions = <EventDecision>[];
    var accepted = 0;
    var ignored = 0;
    var conflicts = 0;
    var quarantined = 0;

    bool retryOrExhaust(
      Map<String, dynamic> raw,
      String idempotencyId,
      String reason,
    ) {
      final attempts = (storage.retryAttempts[idempotencyId] ?? 0) + 1;
      if (attempts < InMemoryViewerStorage.maxConflictRetries) {
        storage.retryAttempts[idempotencyId] = attempts;
        return true;
      }
      storage.retryAttempts.remove(idempotencyId);
      quarantined++;
      storage.quarantined.add(_sanitizedQuarantine(raw, reason));
      return false;
    }

    for (final raw in snapshot) {
      final event = PendingProgressEvent.tryFromJson(raw);
      if (event == null) {
        quarantined++;
        // 损坏项不得原样复制敏感值，只隔离脱敏摘要。
        storage.quarantined.add(_sanitizedQuarantine(raw, 'invalidPayload'));
        decisions.add(
          EventDecision(
            idempotencyId: '',
            sessionId: '',
            outcome: ProgressOutcome.ignored,
            reason: MergeReason.invalidPayload,
            message: '损坏事件已隔离',
          ),
        );
        continue;
      }
      final activeBound =
          storage.sessions[event.sessionId] ??
          storage.childSessions[event.sessionId];
      final bound = activeBound ?? storage.pendingBindings[event.sessionId];
      if (bound == null) {
        conflicts++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.conflict,
            reason: MergeReason.unknownSession,
          ),
        );
        if (retryOrExhaust(raw, event.idempotencyId, 'unknownSession')) {
          storage.pendingQueue.add(raw);
        }
        continue;
      }
      // 最小绑定必须与事件逐字段一致，否则永久无效（不猜、不重排）。
      if (event.viewerId != bound.viewerId ||
          event.target != bound.target ||
          event.clearEpoch != bound.clearEpoch ||
          event.recordGeneration != bound.recordGeneration) {
        conflicts++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.conflict,
            reason: MergeReason.sessionBindingMismatch,
          ),
        );
        quarantined++;
        storage.quarantined.add(
          _sanitizedQuarantine(raw, 'eventBindingMismatch'),
        );
        continue;
      }
      if (bound.isEphemeral) {
        ignored++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.ignored,
            reason: MergeReason.ephemeralNotPersisted,
          ),
        );
        continue;
      }
      // 撤销授权 / 授权代次变化：永久失效，丢弃不重排。
      if (!auth.isSessionValid(bound)) {
        ignored++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.ignored,
            reason: auth.isAuthorized(bound.viewerId)
                ? MergeReason.sessionRevoked
                : MergeReason.unauthorized,
          ),
        );
        continue;
      }
      var state = stateOf(bound.viewerId);
      // 清空代次：旧事件永久失效；未来代次待确认（有界重试）。
      if (event.clearEpoch < state.clearEpoch) {
        ignored++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.ignored,
            reason: MergeReason.clearedStaleEpoch,
          ),
        );
        continue;
      }
      if (event.clearEpoch > state.clearEpoch) {
        conflicts++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.conflict,
            reason: MergeReason.futureClearEpoch,
          ),
        );
        if (retryOrExhaust(raw, event.idempotencyId, 'futureClearEpoch')) {
          storage.pendingQueue.add(raw);
        }
        continue;
      }
      // 删除标记提高目标代次：旧代次事件永久失效。
      final currentGeneration = state.generationOf(event.target);
      if (event.recordGeneration < currentGeneration) {
        ignored++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.ignored,
            reason:
                !state.records.containsKey(event.target.key) &&
                    state.tombstones.containsKey(event.target.key)
                ? MergeReason.deletedTombstone
                : MergeReason.staleGeneration,
          ),
        );
        continue;
      }
      if (event.recordGeneration > currentGeneration) {
        conflicts++;
        decisions.add(
          EventDecision(
            idempotencyId: event.idempotencyId,
            sessionId: event.sessionId,
            outcome: ProgressOutcome.conflict,
            reason: MergeReason.futureGeneration,
          ),
        );
        if (retryOrExhaust(raw, event.idempotencyId, 'futureGeneration')) {
          storage.pendingQueue.add(raw);
        }
        continue;
      }
      EventDecision decision;
      final writer = state.writerSessions[event.target.key];
      if (writer != null && writer != bound.sessionId) {
        // 新会话已接管该目标：旧会话待确认事件直接作废。
        decision = EventDecision(
          idempotencyId: event.idempotencyId,
          sessionId: event.sessionId,
          outcome: ProgressOutcome.ignored,
          reason: MergeReason.sessionSuperseded,
        );
      } else {
        if (writer == null) {
          state = openSessionState(state: state, session: bound);
        }
        final result = applyProgressEvent(
          state: state,
          session: bound,
          event: event,
          auth: auth,
        );
        decision = result.decision;
        if (!identical(result.state, state)) {
          _saveState(result.state);
        } else if (!identical(state, stateOf(bound.viewerId))) {
          _saveState(state);
        }
      }
      decisions.add(decision);
      switch (decision.outcome) {
        case ProgressOutcome.accepted:
          accepted++;
          storage.retryAttempts.remove(event.idempotencyId);
        case ProgressOutcome.ignored:
          ignored++;
        case ProgressOutcome.conflict:
          conflicts++;
      }
      if (decision.outcome == ProgressOutcome.conflict) {
        // 缺号等冲突有界重试，超过上限隔离，不无限重排阻塞后续事件。
        if (retryOrExhaust(
          raw,
          event.idempotencyId,
          'conflictRetryExhausted',
        )) {
          storage.pendingQueue.add(raw);
        }
      } else if (!acknowledge) {
        storage.pendingQueue.add(raw);
      }
    }
    // 清掉已无待确认事件的最小绑定。
    final pendingSessionIds = <String>{
      for (final raw in storage.pendingQueue)
        if (raw['sessionId'] is String)
          resolveSafeId(raw['sessionId'] as String),
    };
    storage.pendingBindings.removeWhere(
      (sessionId, _) => !pendingSessionIds.contains(sessionId),
    );
    return ReplaySummary(
      ran: true,
      accepted: accepted,
      ignored: ignored,
      conflicts: conflicts,
      quarantined: quarantined,
      decisions: decisions,
      pendingAfter: storage.pendingQueue.length,
    );
  }

  /// 关闭/断开会话；对临时/无痕会话不做任何持久化。
  ///
  /// 若该会话仍有待确认事件，保留最小可核验绑定供重启后重放复查；
  /// 没有待确认事件时一并清理绑定。
  void closeSession(PlaybackSession session) {
    if (session.isEphemeral) return;
    storage.sessions.remove(session.sessionId);
    storage.childSessions.remove(session.sessionId);
    final hasPending = storage.pendingQueue.any(
      (raw) =>
          raw['sessionId'] is String &&
          resolveSafeId(raw['sessionId'] as String) == session.sessionId,
    );
    if (!hasPending) {
      storage.pendingBindings.remove(session.sessionId);
    }
  }

  /// 删除单条记录（需成员本人且授权有效）。
  ViewerCommandResult deleteRecord({
    required ViewerId viewerId,
    required MediaTarget target,
    required ViewerId actor,
    int? atMs,
  }) {
    final state = stateOf(viewerId);
    if (actor != viewerId || !auth.isAuthorized(actor)) {
      return ViewerCommandResult(
        ok: false,
        reason: MergeReason.unauthorized,
        state: state,
      );
    }
    final next = deleteProgressRecordState(
      state: state,
      target: target,
      deletedBySessionId: 'delete:${actor.value}',
      deletedAtMs: atMs,
    );
    _saveState(next);
    return ViewerCommandResult(
      ok: true,
      reason: MergeReason.accepted,
      state: next,
    );
  }

  /// 清空成员全部记录（需成员本人且授权有效）。
  ViewerCommandResult clearRecords({
    required ViewerId viewerId,
    required ViewerId actor,
    int? atMs,
  }) {
    final state = stateOf(viewerId);
    if (actor != viewerId || !auth.isAuthorized(actor)) {
      return ViewerCommandResult(
        ok: false,
        reason: MergeReason.unauthorized,
        state: state,
      );
    }
    final next = clearViewerState(state: state, clearedAtMs: atMs);
    _saveState(next);
    return ViewerCommandResult(
      ok: true,
      reason: MergeReason.accepted,
      state: next,
    );
  }

  /// 普通流转：只有普通会话、显式绑定且授权有效时才回给发起成员。
  /// 临时/无痕、未绑定、无权限或归属不明时不产生任何落盘输出。
  TransferOutcome transferSession({
    required PlaybackSession session,
    required ViewerId recipient,
    required bool explicitlyBound,
    PendingProgressEvent? event,
  }) {
    if (session.isEphemeral) {
      return const TransferOutcome(
        delivered: false,
        persisted: false,
        reason: MergeReason.ephemeralNotPersisted,
      );
    }
    if (!explicitlyBound || recipient != session.viewerId) {
      return const TransferOutcome(
        delivered: false,
        persisted: false,
        reason: MergeReason.notPaired,
      );
    }
    if (!auth.isSessionValid(session)) {
      return TransferOutcome(
        delivered: false,
        persisted: false,
        reason: auth.isAuthorized(session.viewerId)
            ? MergeReason.sessionRevoked
            : MergeReason.unauthorized,
      );
    }
    if (event == null) {
      return const TransferOutcome(
        delivered: false,
        persisted: false,
        reason: MergeReason.invalidPayload,
      );
    }
    final decision = submitEvent(session, event);
    if (!decision.accepted) {
      return TransferOutcome(
        delivered: false,
        persisted: false,
        reason: decision.reason,
        event: event,
        decision: decision,
      );
    }
    storage.transferDeliveries.add({
      'sessionId': session.sessionId,
      'viewerId': session.viewerId.value,
      'recipient': recipient.value,
      'idempotencyId': event.idempotencyId,
      'positionMs': event.positionMs,
    });
    return TransferOutcome(
      delivered: true,
      persisted: true,
      reason: MergeReason.accepted,
      event: event,
      decision: decision,
    );
  }

  void registerLocalViewer(ViewerId viewerId) {
    storage.knownViewers.add(viewerId);
  }

  ViewerSyncBundle exportBundle(ViewerId viewerId, {int exportedAtMs = 0}) =>
      exportViewerBundle(stateOf(viewerId), exportedAtMs: exportedAtMs);

  /// 成员同步包导入：无实际配对不合并；未识别成员/未知配对保留待处理；
  /// 未来清空代次等待确认；逐条验证归属、清空代次与删除标记。
  BundleImportOutcome importBundle({
    required ViewerSyncBundle bundle,
    required ViewerId localViewerId,
    required bool pairedExplicitly,
    ViewerPairingRegistry? pairings,
    String? localDeviceId,
    String? remoteDeviceId,
    BundleImportChannel channel = BundleImportChannel.localRestore,
  }) {
    var paired = pairedExplicitly;
    var destination = localViewerId;
    if (channel == BundleImportChannel.remoteReceive) {
      // 远端接收必须同时具备配对表、本地设备 ID、远端设备 ID 与实际成员映射；
      // 缺任一项都不得退回普通布尔合并。
      final hasContext =
          pairings != null &&
          localDeviceId != null &&
          localDeviceId.trim().isNotEmpty &&
          remoteDeviceId != null &&
          remoteDeviceId.trim().isNotEmpty;
      if (!hasContext) {
        storage.pendingUnknownMemberBundles.add(bundle);
        return BundleImportOutcome(
          applied: false,
          appliedRecords: 0,
          rejectedRecords: bundle.records.length,
          reasons: const [MergeReason.notPaired],
          pendingUnknown: true,
          state: stateOf(localViewerId),
        );
      }
      final resolution = pairings.resolveIncoming(
        localDeviceId: localDeviceId,
        remoteDeviceId: remoteDeviceId,
        remoteViewerId: bundle.viewerId,
      );
      if (!resolution.paired || resolution.localViewerId == null) {
        storage.pendingUnknownMemberBundles.add(bundle);
        return BundleImportOutcome(
          applied: false,
          appliedRecords: 0,
          rejectedRecords: bundle.records.length,
          reasons: const [MergeReason.notPaired],
          pendingUnknown: true,
          state: stateOf(localViewerId),
        );
      }
      destination = resolution.localViewerId!;
      paired = true;
    } else if (pairings != null ||
        localDeviceId != null ||
        remoteDeviceId != null) {
      // 本地恢复通道若显式提供配对上下文，则仍要求设备/成员完整匹配，
      // 不能以 pairedExplicitly 跳过缺失的设备或成员映射。
      final hasContext =
          pairings != null &&
          localDeviceId != null &&
          localDeviceId.trim().isNotEmpty &&
          remoteDeviceId != null &&
          remoteDeviceId.trim().isNotEmpty;
      if (!hasContext) {
        return BundleImportOutcome(
          applied: false,
          appliedRecords: 0,
          rejectedRecords: bundle.records.length,
          reasons: const [MergeReason.notPaired],
          pendingUnknown: true,
          state: stateOf(localViewerId),
        );
      }
      final resolution = pairings.resolveIncoming(
        localDeviceId: localDeviceId,
        remoteDeviceId: remoteDeviceId,
        remoteViewerId: bundle.viewerId,
      );
      if (!resolution.paired || resolution.localViewerId == null) {
        return BundleImportOutcome(
          applied: false,
          appliedRecords: 0,
          rejectedRecords: bundle.records.length,
          reasons: const [MergeReason.notPaired],
          pendingUnknown: resolution.pendingUnknown,
          state: stateOf(localViewerId),
        );
      }
      destination = resolution.localViewerId!;
      paired = true;
    }
    final localState = stateOf(destination);
    if (!paired) {
      return BundleImportOutcome(
        applied: false,
        appliedRecords: 0,
        rejectedRecords: bundle.records.length,
        reasons: const [MergeReason.notPaired],
        pendingUnknown: false,
        state: localState,
      );
    }
    // 旧路径：远端成员身份需本地已登记；配对路径：目的本地成员需已登记。
    final identityKnown = pairings == null
        ? storage.knownViewers.contains(bundle.viewerId)
        : storage.knownViewers.contains(destination);
    if (!identityKnown) {
      storage.pendingUnknownMemberBundles.add(bundle);
      return BundleImportOutcome(
        applied: false,
        appliedRecords: 0,
        rejectedRecords: bundle.records.length,
        reasons: const [MergeReason.unknownViewer],
        pendingUnknown: true,
        state: localState,
      );
    }
    // 未来清空代次：不自动应用，等待成员确认。
    if (bundle.clearEpoch > localState.clearEpoch) {
      return BundleImportOutcome(
        applied: false,
        appliedRecords: 0,
        rejectedRecords: bundle.records.length,
        reasons: const [MergeReason.futureBundleClearEpoch],
        pendingUnknown: false,
        state: localState,
        pendingConfirmation: true,
      );
    }
    // 逐条归属验证（先验证远端归属，再映射到本地成员）：
    // 不属于远端包成员（remoteViewerId）的记录一律拒绝，绝不原样透传给
    // 本地校验；即使它恰好带着本地目标成员 ID 或能压过本地进度也不生效。
    final mappedRecords = <ProgressRecord>[];
    final preReasons = <MergeReason>[];
    var preRejected = 0;
    for (final record in bundle.records) {
      if (record.viewerId != bundle.viewerId) {
        preRejected++;
        preReasons.add(MergeReason.wrongViewer);
        continue;
      }
      mappedRecords.add(
        ProgressRecord(
          viewerId: destination,
          target: record.target,
          positionMs: record.positionMs,
          durationMs: record.durationMs,
          recordGeneration: record.recordGeneration,
          lastSeq: record.lastSeq,
          writerSessionId: record.writerSessionId,
          updatedAtMs: record.updatedAtMs,
          clearEpoch: record.clearEpoch,
          explicitReplayOf: record.explicitReplayOf,
        ),
      );
    }
    final mappedBundle = ViewerSyncBundle(
      viewerId: destination,
      clearEpoch: bundle.clearEpoch,
      exportedAtMs: bundle.exportedAtMs,
      lastClearedAtMs: bundle.lastClearedAtMs,
      records: mappedRecords,
      tombstones: bundle.tombstones,
    );
    final result = importViewerSyncBundle(
      state: localState,
      bundle: mappedBundle,
    );
    if (!identical(result.state, localState)) {
      _saveState(result.state);
    }
    return BundleImportOutcome(
      applied: result.appliedRecords > 0 || result.appliedTombstones > 0,
      appliedRecords: result.appliedRecords,
      rejectedRecords: result.rejectedRecords + preRejected,
      reasons: [...preReasons, ...result.reasons],
      pendingUnknown: false,
      state: result.state,
      appliedTombstones: result.appliedTombstones,
    );
  }
}
