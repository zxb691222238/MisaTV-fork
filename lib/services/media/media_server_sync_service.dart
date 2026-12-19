// 05C 媒体服务器同步：可运行客户端之上的绑定、开关、持久队列与双向进度判断。
//
// 规则：
// - 默认关闭；只有当前成员与服务器用户绑定匹配、用户显式开启且非无痕时才入队；
// - 队列按 bindingId + memberId + serverId + serverUserId 四元组隔离，解绑即撤销；
// - 失败保留待重试，本地记录不受影响；服务器拒绝只记状态，不假装成功；
// - 从服务器拉取的数据标记 origin=pull，永不回发，避免同步回环；
// - 只发送条目稳定 id、位置与已看；令牌、地址和请求头不进入队列或状态。

import 'dart:convert';

import '../../models/media_server.dart';
import '../local_store.dart';
import 'media_server_service.dart';
import 'media_server_sync.dart';

class MediaServerSyncStatus {
  const MediaServerSyncStatus({
    required this.bindingId,
    this.lastError = '',
    this.lastAttemptMs = 0,
    this.lastSent = 0,
    this.lastFailed = 0,
    this.lastSkippedReason = '',
  });

  final String bindingId;
  final String lastError;
  final int lastAttemptMs;
  final int lastSent;
  final int lastFailed;
  final String lastSkippedReason;

  MediaServerSyncStatus copyWith({
    String? lastError,
    int? lastAttemptMs,
    int? lastSent,
    int? lastFailed,
    String? lastSkippedReason,
  }) => MediaServerSyncStatus(
    bindingId: bindingId,
    lastError: lastError ?? this.lastError,
    lastAttemptMs: lastAttemptMs ?? this.lastAttemptMs,
    lastSent: lastSent ?? this.lastSent,
    lastFailed: lastFailed ?? this.lastFailed,
    lastSkippedReason: lastSkippedReason ?? this.lastSkippedReason,
  );

  Map<String, dynamic> toJson() => {
    'bindingId': bindingId,
    'lastError': lastError,
    'lastAttemptMs': lastAttemptMs,
    'lastSent': lastSent,
    'lastFailed': lastFailed,
    'lastSkippedReason': lastSkippedReason,
  };

  static MediaServerSyncStatus? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final bindingId = (map['bindingId'] ?? '').toString();
    if (bindingId.isEmpty) return null;
    return MediaServerSyncStatus(
      bindingId: bindingId,
      lastError: (map['lastError'] ?? '').toString(),
      lastAttemptMs: (map['lastAttemptMs'] as num?)?.toInt() ?? 0,
      lastSent: (map['lastSent'] as num?)?.toInt() ?? 0,
      lastFailed: (map['lastFailed'] as num?)?.toInt() ?? 0,
      lastSkippedReason: (map['lastSkippedReason'] ?? '').toString(),
    );
  }
}

class MediaServerPulledProgress {
  const MediaServerPulledProgress({
    required this.bindingId,
    required this.itemId,
    required this.positionMs,
    required this.played,
    required this.updatedAtMs,
    required this.pulledAtMs,
  });

  final String bindingId;
  final String itemId;
  final int positionMs;
  final bool played;
  final int updatedAtMs;
  final int pulledAtMs;

  String get key => '$bindingId|$itemId';

  Map<String, dynamic> toJson() => {
    'bindingId': bindingId,
    'itemId': itemId,
    'positionMs': positionMs,
    'played': played,
    'updatedAtMs': updatedAtMs,
    'pulledAtMs': pulledAtMs,
  };

  static MediaServerPulledProgress? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final bindingId = (map['bindingId'] ?? '').toString();
    final itemId = (map['itemId'] ?? '').toString();
    if (bindingId.isEmpty || itemId.isEmpty) return null;
    return MediaServerPulledProgress(
      bindingId: bindingId,
      itemId: itemId,
      positionMs: (map['positionMs'] as num?)?.toInt() ?? 0,
      played: map['played'] == true,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      pulledAtMs: (map['pulledAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class MediaServerSyncDocument {
  MediaServerSyncDocument({
    List<MediaServerSyncQueue>? queues,
    Map<String, MediaServerSyncStatus>? statuses,
    Map<String, MediaServerPulledProgress>? pulled,
  }) : queues = queues ?? <MediaServerSyncQueue>[],
       statuses = statuses ?? <String, MediaServerSyncStatus>{},
       pulled = pulled ?? <String, MediaServerPulledProgress>{};

  final List<MediaServerSyncQueue> queues;
  final Map<String, MediaServerSyncStatus> statuses;
  final Map<String, MediaServerPulledProgress> pulled;

  MediaServerSyncQueue? queueOf(String bindingId) {
    for (final queue in queues) {
      if (queue.binding.bindingId == bindingId) return queue;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'queues': [for (final queue in queues) queue.toJson()],
    'statuses': [for (final status in statuses.values) status.toJson()],
    'pulled': [for (final item in pulled.values) item.toJson()],
  };

  static MediaServerSyncDocument tryFromJson(Object? raw) {
    final doc = MediaServerSyncDocument();
    if (raw is! Map || raw['schemaVersion'] != 1) return doc;
    final rawQueues = raw['queues'];
    if (rawQueues is List) {
      for (final item in rawQueues) {
        final queue = MediaServerSyncQueue.tryFromJson(item);
        if (queue != null) doc.queues.add(queue);
      }
    }
    final rawStatuses = raw['statuses'];
    if (rawStatuses is List) {
      for (final item in rawStatuses) {
        final status = MediaServerSyncStatus.tryFromJson(item);
        if (status != null) doc.statuses[status.bindingId] = status;
      }
    }
    final rawPulled = raw['pulled'];
    if (rawPulled is List) {
      for (final item in rawPulled) {
        final progress = MediaServerPulledProgress.tryFromJson(item);
        if (progress != null) doc.pulled[progress.key] = progress;
      }
    }
    return doc;
  }
}

enum MediaServerSyncAction { none, push, pull, choose }

class MediaServerSyncDecision {
  const MediaServerSyncDecision({
    required this.action,
    this.remote,
    this.reason = '',
  });

  final MediaServerSyncAction action;
  final MediaServerRemoteProgress? remote;
  final String reason;
}

class MediaServerSyncService {
  MediaServerSyncService(this.store, this.client, {int Function()? nowMs})
    : _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _doc = _load();
  }

  static const String documentKey = 'kniephos.mediaServer.sync.document';

  /// A 接入点：无痕模式由 A 的播放器/应用状态决定；返回 true 时绝不入队。
  static bool Function()? incognitoProbe;

  static bool get incognito => incognitoProbe?.call() ?? false;

  final LocalStore store;
  final MediaServerService client;
  final int Function() _now;
  late MediaServerSyncDocument _doc;

  MediaServerSyncDocument get document => _doc;

  List<MediaServerBinding> get bindings => [
    for (final queue in _doc.queues) queue.binding,
  ];

  MediaServerBinding? bindingFor({
    required String memberId,
    required String serverId,
  }) {
    for (final queue in _doc.queues) {
      final binding = queue.binding;
      if (binding.memberId == memberId && binding.serverId == serverId) {
        return binding;
      }
    }
    return null;
  }

  MediaServerSyncQueue? queueFor(String bindingId) => _doc.queueOf(bindingId);

  bool isEnabled(String bindingId) => _doc.queueOf(bindingId)?.enabled ?? false;

  MediaServerSyncStatus statusOf(String bindingId) =>
      _doc.statuses[bindingId] ?? MediaServerSyncStatus(bindingId: bindingId);

  int pendingCount(String bindingId) =>
      _doc.queueOf(bindingId)?.pendingCount ?? 0;

  MediaServerPulledProgress? pulledFor(String bindingId, String itemId) =>
      _doc.pulled['$bindingId|$itemId'];

  Future<MediaServerBinding> bind({
    required String memberId,
    required MediaServer server,
    required String serverUserId,
    String serverUserName = '',
  }) async {
    final uid = serverUserId.trim();
    if (memberId.trim().isEmpty || server.id.trim().isEmpty || uid.isEmpty) {
      throw MediaServerException('绑定需要成员、服务器和服务器用户');
    }
    final existing = bindingFor(memberId: memberId, serverId: server.id);
    if (existing != null && existing.serverUserId == uid) return existing;
    final bindingId = existing != null && existing.serverUserId == uid
        ? existing.bindingId
        : _bindingId(server.id, memberId, uid);
    final enabled = false;
    final binding = MediaServerBinding(
      bindingId: bindingId,
      memberId: memberId,
      serverId: server.id,
      serverUserId: uid,
      serverUserName: serverUserName.trim(),
    );
    _doc.queues.removeWhere(
      (queue) =>
          queue.binding.memberId == memberId &&
          queue.binding.serverId == server.id,
    );
    _doc.queues.add(MediaServerSyncQueue(binding: binding, enabled: enabled));
    _doc.statuses[bindingId] = MediaServerSyncStatus(bindingId: bindingId);
    await _save();
    return binding;
  }

  Future<void> unbind(String bindingId) async {
    _doc.queues.removeWhere((queue) => queue.binding.bindingId == bindingId);
    _doc.statuses.remove(bindingId);
    _doc.pulled.removeWhere((key, value) => value.bindingId == bindingId);
    await _save();
  }

  Future<void> setEnabled(String bindingId, bool enabled) async {
    final queue = _doc.queueOf(bindingId);
    if (queue == null) return;
    queue.enabled = enabled;
    await _save();
  }

  /// 本机播放产生的进度。返回是否入队。
  bool reportLocal({
    required String memberId,
    required MediaServerBinding binding,
    required String itemId,
    required int positionMs,
    required bool played,
    required String eventId,
    bool allowReport = true,
  }) {
    if (!allowReport || incognito) return false;
    if (binding.memberId != memberId) return false;
    final queue = _doc.queueOf(binding.bindingId);
    if (queue == null) return false;
    return queue.enqueue(
      MediaServerPlaybackReport(
        eventId: eventId,
        bindingId: binding.bindingId,
        memberId: memberId,
        serverId: binding.serverId,
        serverUserId: binding.serverUserId,
        itemId: itemId,
        positionMs: positionMs < 0 ? 0 : positionMs,
        played: played,
        reportedAtMs: _now(),
        origin: 'local',
      ),
    );
  }

  /// 发送队列。失败保留待重试并记录状态；关闭/不匹配时不产生请求。
  ///
  /// [expectedMemberId] / [stillAuthorized] 在每项发送前与异步完成后复核：
  /// 切档、撤权、解绑或换服务器用户时立即停止，剩余项保持待发。
  Future<MediaServerSyncOutcome> flush({
    required MediaServer server,
    required String bindingId,
    String? expectedMemberId,
    bool Function()? stillAuthorized,
    bool allowReport = true,
  }) async {
    final queue = _doc.queueOf(bindingId);
    final status = statusOf(bindingId);
    if (queue == null) {
      return const MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: 0,
        skipped: true,
        reason: '绑定已撤销',
      );
    }
    if (queue.binding.serverId != server.id) {
      _doc.statuses[bindingId] = status.copyWith(
        lastSkippedReason: '服务器身份已变化，拒绝发送旧队列',
        lastAttemptMs: _now(),
      );
      await _save();
      return MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: queue.pendingCount,
        skipped: true,
        reason: '服务器身份已变化',
      );
    }
    String blockReason = '';
    bool canContinue() {
      if (!allowReport || incognito) {
        blockReason = '无痕模式或未允许上报';
        return false;
      }
      final current = _doc.queueOf(bindingId);
      if (current == null ||
          current.binding.serverId != queue.binding.serverId ||
          current.binding.serverUserId != queue.binding.serverUserId ||
          current.binding.memberId != queue.binding.memberId) {
        blockReason = '绑定已撤销或账号已切换';
        return false;
      }
      if (expectedMemberId != null &&
          current.binding.memberId != expectedMemberId) {
        blockReason = '当前成员已切换';
        return false;
      }
      if (stillAuthorized != null && !stillAuthorized()) {
        blockReason = '当前档案已失去媒体库授权';
        return false;
      }
      return true;
    }

    if (!canContinue()) {
      _doc.statuses[bindingId] = status.copyWith(
        lastSkippedReason: blockReason,
        lastAttemptMs: _now(),
      );
      await _save();
      return MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: queue.pendingCount,
        skipped: true,
        reason: blockReason,
      );
    }
    final outcome = await queue.drain((report) async {
      try {
        return await client.pushProgress(
          server,
          queue.binding.serverUserId,
          report,
        );
      } catch (_) {
        return false;
      }
    }, shouldContinue: canContinue);
    final skippedReason = outcome.skipped ? '同步已关闭' : blockReason;
    _doc.statuses[bindingId] = MediaServerSyncStatus(
      bindingId: bindingId,
      lastError: outcome.failed > 0 ? '部分进度未发送，已保留待重试' : '',
      lastAttemptMs: _now(),
      lastSent: outcome.sent,
      lastFailed: outcome.failed,
      lastSkippedReason: skippedReason,
    );
    await _save();
    return MediaServerSyncOutcome(
      sent: outcome.sent,
      failed: outcome.failed,
      remaining: outcome.remaining,
      skipped: outcome.skipped,
      reason: skippedReason,
    );
  }

  /// A 播放会话结束时按实际 itemId 调用：入队并尝试发送。
  ///
  /// A 负责提供本集真实服务器条目与可验证的结束事件；C 不再用最初选中的
  /// 条目或旧历史代替。切档/撤权/解绑期间返回 skipped，不发送。
  Future<MediaServerSyncOutcome> reportPlaybackEnded({
    required MediaServer server,
    required MediaServerBinding binding,
    required String memberId,
    required String itemId,
    required int positionMs,
    required bool played,
    String? eventId,
    bool allowReport = true,
    bool Function()? stillAuthorized,
  }) async {
    if (!allowReport || incognito) {
      return const MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: 0,
        skipped: true,
        reason: '无痕模式或未允许上报',
      );
    }
    if (binding.memberId != memberId) {
      return const MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: 0,
        skipped: true,
        reason: '当前成员已切换',
      );
    }
    if (stillAuthorized != null && !stillAuthorized()) {
      return const MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: 0,
        skipped: true,
        reason: '当前档案已失去媒体库授权',
      );
    }
    final queue = _doc.queueOf(binding.bindingId);
    if (queue == null) {
      return const MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: 0,
        skipped: true,
        reason: '绑定已撤销',
      );
    }
    if (!shouldReportProgress(
      bindingId: binding.bindingId,
      itemId: itemId,
      positionMs: positionMs,
      played: played,
    )) {
      return const MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: 0,
        skipped: true,
        reason: '进度与刚拉取的一致，不回传',
      );
    }
    final queued = reportLocal(
      memberId: memberId,
      binding: binding,
      itemId: itemId,
      positionMs: positionMs,
      played: played,
      eventId: eventId ?? 'local-${_now()}-$itemId',
      allowReport: allowReport,
    );
    if (!queued) {
      return MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: queue.pendingCount,
        skipped: true,
        reason: '同步已关闭或绑定不匹配',
      );
    }
    return flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: memberId,
      stillAuthorized: stillAuthorized,
      allowReport: allowReport,
    );
  }

  /// 从服务器拉取并记录，供后续判断“本地是否更新”。
  Future<MediaServerRemoteProgress?> pull({
    required MediaServer server,
    required String bindingId,
    required String itemId,
    String? expectedMemberId,
    bool Function()? stillAuthorized,
    bool allowReport = true,
  }) async {
    final queue = _doc.queueOf(bindingId);
    if (queue == null) return null;
    final status = statusOf(bindingId);
    if (queue.binding.serverId != server.id) {
      _doc.statuses[bindingId] = status.copyWith(
        lastAttemptMs: _now(),
        lastError: '服务器身份已变化，拒绝拉取旧绑定',
      );
      await _save();
      return null;
    }
    if (!allowReport || incognito) {
      _doc.statuses[bindingId] = status.copyWith(
        lastAttemptMs: _now(),
        lastError: '无痕模式或未允许上报，不读取远端进度',
      );
      await _save();
      return null;
    }
    if (expectedMemberId != null &&
        queue.binding.memberId != expectedMemberId) {
      _doc.statuses[bindingId] = status.copyWith(
        lastAttemptMs: _now(),
        lastError: '当前成员已切换，拒绝使用旧绑定',
      );
      await _save();
      return null;
    }
    if (stillAuthorized != null && !stillAuthorized()) {
      _doc.statuses[bindingId] = status.copyWith(
        lastAttemptMs: _now(),
        lastError: '当前档案已失去媒体库授权',
      );
      await _save();
      return null;
    }
    try {
      final remote = await client.itemProgress(
        server,
        itemId,
        userId: queue.binding.serverUserId,
      );
      if (remote == null) {
        _doc.statuses[bindingId] = status.copyWith(
          lastAttemptMs: _now(),
          lastError: '服务器没有返回该条目的进度',
        );
        await _save();
        return null;
      }
      _doc.pulled['$bindingId|$itemId'] = MediaServerPulledProgress(
        bindingId: bindingId,
        itemId: itemId,
        positionMs: remote.positionMs,
        played: remote.played,
        updatedAtMs: remote.updatedAtMs,
        pulledAtMs: _now(),
      );
      _doc.statuses[bindingId] = status.copyWith(
        lastAttemptMs: _now(),
        lastError: '',
      );
      _prunePulled();
      await _save();
      return remote;
    } catch (error) {
      // 权限失败/服务器拒绝：保留本地记录，只记录状态。
      _doc.statuses[bindingId] = status.copyWith(
        lastAttemptMs: _now(),
        lastError: '$error',
      );
      await _save();
      return null;
    }
  }

  /// 比较本地与远端，决定拉取、推送或不动作；不重复发送刚拉到的数据。
  MediaServerSyncDecision decide({
    required String bindingId,
    required String itemId,
    required MediaServerRemoteProgress? remote,
    required int localPositionMs,
    required int localUpdatedAtMs,
    required bool localPlayed,
  }) {
    if (remote == null) {
      if (localPositionMs <= 0 && !localPlayed) {
        return const MediaServerSyncDecision(
          action: MediaServerSyncAction.none,
          reason: '没有可同步的进度',
        );
      }
      return const MediaServerSyncDecision(
        action: MediaServerSyncAction.push,
        reason: '远端无进度，使用本地进度',
      );
    }
    final pulled = pulledFor(bindingId, itemId);
    final matchesPulled =
        pulled != null &&
        pulled.positionMs == localPositionMs &&
        pulled.played == localPlayed;
    if (matchesPulled && !localPlayed) {
      return MediaServerSyncDecision(
        action: MediaServerSyncAction.none,
        remote: remote,
        reason: '本地仍是刚拉取的远端进度，不回发',
      );
    }
    if (remote.played && !localPlayed) {
      return MediaServerSyncDecision(
        action: MediaServerSyncAction.choose,
        remote: remote,
        reason: '远端已看完，请选择从头播放还是使用本地进度',
      );
    }
    final remoteAt = remote.updatedAtMs;
    if (remoteAt > 0 && localUpdatedAtMs > 0 && localUpdatedAtMs > remoteAt) {
      return MediaServerSyncDecision(
        action: MediaServerSyncAction.push,
        remote: remote,
        reason: '本地记录更新',
      );
    }
    if (remoteAt > 0 && localUpdatedAtMs > 0 && localUpdatedAtMs < remoteAt) {
      if (remote.positionMs == localPositionMs &&
          remote.played == localPlayed) {
        return MediaServerSyncDecision(
          action: MediaServerSyncAction.none,
          remote: remote,
          reason: '两端进度一致',
        );
      }
      return MediaServerSyncDecision(
        action: MediaServerSyncAction.pull,
        remote: remote,
        reason: '远端记录更新',
      );
    }
    if (remote.positionMs == localPositionMs && remote.played == localPlayed) {
      return MediaServerSyncDecision(
        action: MediaServerSyncAction.none,
        remote: remote,
        reason: '两端进度一致',
      );
    }
    // 时间缺失或相同但进度不同：不静默覆盖，交给用户选择。
    return MediaServerSyncDecision(
      action: MediaServerSyncAction.choose,
      remote: remote,
      reason: '本地与远端都有进度且无法判断新旧，请选择',
    );
  }

  /// 播放结束后是否值得回写：刚拉取的远端值没有实际变化时不回传。
  bool shouldReportProgress({
    required String bindingId,
    required String itemId,
    required int positionMs,
    required bool played,
    int toleranceMs = 3000,
  }) {
    if (positionMs <= 0 && !played) return false;
    final pulled = pulledFor(bindingId, itemId);
    if (pulled == null) return true;
    if (pulled.played != played) return true;
    return (pulled.positionMs - positionMs).abs() > toleranceMs;
  }

  Future<void> _save() =>
      store.writeRawMeta(documentKey, jsonEncode(_doc.toJson()));

  MediaServerSyncDocument _load() {
    final raw = store.readRawMeta(documentKey);
    if (raw == null || raw.isEmpty) return MediaServerSyncDocument();
    try {
      return MediaServerSyncDocument.tryFromJson(jsonDecode(raw));
    } catch (_) {
      return MediaServerSyncDocument();
    }
  }

  void _prunePulled() {
    while (_doc.pulled.length > 200) {
      _doc.pulled.remove(_doc.pulled.keys.first);
    }
  }

  static String _bindingId(String serverId, String memberId, String uid) {
    var hash = 0x811c9dc5;
    for (final unit in '$serverId|$memberId|$uid'.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 'bind-${hash.toRadixString(16).padLeft(8, '0')}';
  }
}
