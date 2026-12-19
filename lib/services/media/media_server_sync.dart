// 05C 私人媒体服务器：成员/服务器/服务器用户分离绑定与受控进度同步。
//
// 边界：
// - 默认不发送观看数据；只有用户显式开启且绑定匹配才入队；
// - 队列按 bindingId + memberId + serverId + serverUserId 四元组隔离；
//   切换用户、撤销授权或换服务器后，旧队列不会被新身份发送；
// - 重复回执按 eventId 幂等；发送失败保留待重试，不静默丢弃；
// - 不保存或发送 apiKey、请求头、临时 URL；报告只含条目稳定 id、位置、
//   是否已看与事件 id。
// - WebDAV 仍为只读浏览；本文件不改变其权限。

import 'dart:convert';

class MediaServerBinding {
  const MediaServerBinding({
    required this.bindingId,
    required this.memberId,
    required this.serverId,
    required this.serverUserId,
    this.serverUserName = '',
  });

  final String bindingId;
  final String memberId;
  final String serverId;
  final String serverUserId;
  final String serverUserName;

  bool matches({
    required String memberId,
    required String serverId,
    required String serverUserId,
  }) =>
      this.memberId == memberId &&
      this.serverId == serverId &&
      this.serverUserId == serverUserId;

  Map<String, dynamic> toJson() => {
    'bindingId': bindingId,
    'memberId': memberId,
    'serverId': serverId,
    'serverUserId': serverUserId,
    'serverUserName': serverUserName,
  };

  static MediaServerBinding? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final bindingId = (map['bindingId'] ?? '').toString();
    final memberId = (map['memberId'] ?? '').toString();
    final serverId = (map['serverId'] ?? '').toString();
    final serverUserId = (map['serverUserId'] ?? '').toString();
    if (bindingId.isEmpty ||
        memberId.isEmpty ||
        serverId.isEmpty ||
        serverUserId.isEmpty) {
      return null;
    }
    return MediaServerBinding(
      bindingId: bindingId,
      memberId: memberId,
      serverId: serverId,
      serverUserId: serverUserId,
      serverUserName: (map['serverUserName'] ?? '').toString(),
    );
  }
}

enum MediaServerCapability {
  chapters,
  trickplay,
  introSegments,
  nativeProgress,
  nativeWatched,
}

class MediaServerCapabilities {
  const MediaServerCapabilities(this.supported);

  const MediaServerCapabilities.none() : supported = const {};

  final Set<MediaServerCapability> supported;

  bool has(MediaServerCapability capability) => supported.contains(capability);

  /// 能力缺失时的回退：播放与本地记录不依赖服务器能力。
  MediaServerFeaturePlan plan({required bool userEnabledSync}) =>
      MediaServerFeaturePlan(
        chapters: has(MediaServerCapability.chapters),
        trickplay: has(MediaServerCapability.trickplay),
        introSegments: has(MediaServerCapability.introSegments),
        serverProgress:
            userEnabledSync && has(MediaServerCapability.nativeProgress),
        serverWatched:
            userEnabledSync && has(MediaServerCapability.nativeWatched),
      );
}

class MediaServerFeaturePlan {
  const MediaServerFeaturePlan({
    required this.chapters,
    required this.trickplay,
    required this.introSegments,
    required this.serverProgress,
    required this.serverWatched,
  });

  final bool chapters;
  final bool trickplay;
  final bool introSegments;
  final bool serverProgress;
  final bool serverWatched;

  bool get canUseServerVisuals => chapters || trickplay || introSegments;
  bool get canWriteServerProgress => serverProgress || serverWatched;
}

class MediaServerPlaybackReport {
  const MediaServerPlaybackReport({
    required this.eventId,
    required this.bindingId,
    required this.memberId,
    required this.serverId,
    required this.serverUserId,
    required this.itemId,
    required this.positionMs,
    required this.played,
    required this.reportedAtMs,
    this.origin = 'local',
  });

  final String eventId;
  final String bindingId;
  final String memberId;
  final String serverId;
  final String serverUserId;
  final String itemId;
  final int positionMs;
  final bool played;
  final int reportedAtMs;

  /// local = 本机播放产生；pull = 从服务器拉取后写回本地，绝不再发回服务器。
  final String origin;

  Map<String, dynamic> toJson() => {
    'eventId': eventId,
    'bindingId': bindingId,
    'memberId': memberId,
    'serverId': serverId,
    'serverUserId': serverUserId,
    'itemId': itemId,
    'positionMs': positionMs,
    'played': played,
    'reportedAtMs': reportedAtMs,
    'origin': origin,
  };

  static MediaServerPlaybackReport? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final eventId = (map['eventId'] ?? '').toString();
    final bindingId = (map['bindingId'] ?? '').toString();
    final memberId = (map['memberId'] ?? '').toString();
    final serverId = (map['serverId'] ?? '').toString();
    final serverUserId = (map['serverUserId'] ?? '').toString();
    final itemId = (map['itemId'] ?? '').toString();
    if (eventId.isEmpty ||
        bindingId.isEmpty ||
        memberId.isEmpty ||
        serverId.isEmpty ||
        serverUserId.isEmpty ||
        itemId.isEmpty) {
      return null;
    }
    return MediaServerPlaybackReport(
      eventId: eventId,
      bindingId: bindingId,
      memberId: memberId,
      serverId: serverId,
      serverUserId: serverUserId,
      itemId: itemId,
      positionMs: (map['positionMs'] as num?)?.toInt() ?? 0,
      played: map['played'] == true,
      reportedAtMs: (map['reportedAtMs'] as num?)?.toInt() ?? 0,
      origin: (map['origin'] ?? 'local').toString(),
    );
  }
}

class MediaServerSyncOutcome {
  const MediaServerSyncOutcome({
    required this.sent,
    required this.failed,
    required this.remaining,
    required this.skipped,
    this.reason = '',
  });

  final int sent;
  final int failed;
  final int remaining;
  final bool skipped;

  /// 跳过或中途停止的原因；只含状态，不含地址/凭据。
  final String reason;
}

/// 受控的服务器进度队列。默认关闭；关闭时 enqueue/drain 都不产生请求。
class MediaServerSyncQueue {
  MediaServerSyncQueue({
    required this.binding,
    this.enabled = false,
    List<MediaServerPlaybackReport> pending = const [],
    Set<String> deliveredEventIds = const {},
  }) : _pending = [...pending],
       _delivered = {...deliveredEventIds};

  final MediaServerBinding binding;
  bool enabled;
  final List<MediaServerPlaybackReport> _pending;
  final Set<String> _delivered;

  List<MediaServerPlaybackReport> get pending =>
      List<MediaServerPlaybackReport>.unmodifiable(_pending);

  int get pendingCount => _pending.length;

  bool _matches(MediaServerPlaybackReport report) {
    return report.bindingId == binding.bindingId &&
        report.memberId == binding.memberId &&
        report.serverId == binding.serverId &&
        report.serverUserId == binding.serverUserId;
  }

  /// 只有显式开启、绑定匹配且未投递过的报告才入队；返回是否入队。
  /// 从服务器拉取的数据（origin=pull）永不回发，避免同步回环。
  bool enqueue(MediaServerPlaybackReport report) {
    if (!enabled) return false;
    if (!_matches(report)) return false;
    if (report.origin == 'pull') return false;
    if (_delivered.contains(report.eventId)) return false;
    if (_pending.any((item) => item.eventId == report.eventId)) return false;
    _pending.add(report);
    return true;
  }

  /// 按当前绑定发送；失败保留待重试，匹配失败返回 skipped=true。
  /// [shouldContinue] 在每项发送前及异步完成后调用；返回 false 时立即停止，
  /// 未发送项保持待发，不会转给新的成员/服务器用户。
  Future<MediaServerSyncOutcome> drain(
    Future<bool> Function(MediaServerPlaybackReport report) send, {
    bool Function()? shouldContinue,
  }) async {
    if (!enabled) {
      return MediaServerSyncOutcome(
        sent: 0,
        failed: 0,
        remaining: _pending.length,
        skipped: true,
      );
    }
    var sent = 0;
    var failed = 0;
    final batch = List<MediaServerPlaybackReport>.of(_pending);
    for (final report in batch) {
      if (shouldContinue != null && !shouldContinue()) break;
      if (!_matches(report)) continue;
      if (_delivered.contains(report.eventId)) {
        _pending.removeWhere((item) => item.eventId == report.eventId);
        continue;
      }
      var ok = false;
      try {
        ok = await send(report);
      } catch (_) {
        ok = false;
      }
      // 先记下本次结果；异步完成后若授权变化则停止后续，但已成功项不回滚。
      if (ok) {
        sent++;
        _delivered.add(report.eventId);
        _pending.removeWhere((item) => item.eventId == report.eventId);
      } else {
        failed++;
      }
      // 发送期间解绑、切档或撤权时不再继续。
      if (shouldContinue != null && !shouldContinue()) break;
    }
    return MediaServerSyncOutcome(
      sent: sent,
      failed: failed,
      remaining: _pending.length,
      skipped: false,
    );
  }

  /// 撤销授权或解绑：丢弃该绑定的待发送项，不发给其他账号。
  void revoke() {
    _pending.removeWhere((report) => report.bindingId == binding.bindingId);
  }

  Map<String, dynamic> toJson() => {
    'binding': binding.toJson(),
    'enabled': enabled,
    'pending': [for (final report in _pending) report.toJson()],
    'delivered': _delivered.toList(growable: false),
  };

  static MediaServerSyncQueue? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final binding = MediaServerBinding.tryFromJson(map['binding']);
    if (binding == null) return null;
    final pending = <MediaServerPlaybackReport>[];
    final rawPending = map['pending'];
    if (rawPending is List) {
      for (final item in rawPending) {
        final report = MediaServerPlaybackReport.tryFromJson(item);
        if (report == null) return null;
        pending.add(report);
      }
    }
    final delivered = <String>{};
    final rawDelivered = map['delivered'];
    if (rawDelivered is List) {
      for (final item in rawDelivered) {
        final value = item.toString();
        if (value.isNotEmpty) delivered.add(value);
      }
    }
    return MediaServerSyncQueue(
      binding: binding,
      enabled: map['enabled'] == true,
      pending: pending,
      deliveredEventIds: delivered,
    );
  }
}

/// 只含稳定条目 id、位置与事件 id 的请求体；不含 token、地址或请求头。
String encodeMediaServerProgressBody(MediaServerPlaybackReport report) =>
    jsonEncode({
      'ItemId': report.itemId,
      'PositionTicks': report.positionMs * 10000,
      'Played': report.played,
    });
