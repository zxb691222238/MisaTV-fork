/// 下载作用域清理的预览 / 执行结果模型（纯数据，可单测与写证据）。
///
/// 规则：
/// - 作用域以发起成员为准；其他成员、未归属旧任务、外部原片不在可清理范围；
/// - 预览给出数量、范围、预计字节与逐项跳过原因；
/// - 执行时重新校验成员/权限/文件快照/占用与共享，失效请求拒绝或跳过；
/// - 回收字节只计实际删除成功的文件；失败保留可重试记录。
library;

import '../../models/video_download_record.dart';
import 'download_storage_guard.dart';

/// 清理作用域：当前档案成员 + 可选来源范围过滤。
class DownloadScope {
  const DownloadScope({
    required this.memberId,
    this.isChild = false,
    this.scopeKind = '',
    this.subscriptionId = '',
    this.mediaScopeId = '',
  });

  final String memberId;
  final bool isChild;

  /// 为空表示该成员的全部来源范围；非空时精确匹配。
  final String scopeKind;
  final String subscriptionId;
  final String mediaScopeId;

  bool matchesRecord(VideoDownloadRecord record) {
    if (record.ownership != DownloadOwnership.member) return false;
    if (record.memberId != memberId) return false;
    if (scopeKind.trim().isNotEmpty && record.scopeKind != scopeKind.trim()) {
      return false;
    }
    if (subscriptionId.trim().isNotEmpty &&
        record.subscriptionId != subscriptionId.trim()) {
      return false;
    }
    if (mediaScopeId.trim().isNotEmpty &&
        record.mediaScopeId != mediaScopeId.trim()) {
      return false;
    }
    return true;
  }

  String get label {
    if (scopeKind.trim().isEmpty) return '本档案全部下载';
    final parts = <String>[scopeKind.trim()];
    if (subscriptionId.trim().isNotEmpty) parts.add(subscriptionId.trim());
    if (mediaScopeId.trim().isNotEmpty) parts.add(mediaScopeId.trim());
    return parts.join(' / ');
  }

  Map<String, dynamic> toJson() => {
    'memberId': memberId,
    'isChild': isChild,
    'scopeKind': scopeKind,
    'subscriptionId': subscriptionId,
    'mediaScopeId': mediaScopeId,
  };
}

/// 预览中的一个条目（含不可清理项及其原因）。
class DownloadScopePlanItem {
  const DownloadScopePlanItem({
    required this.recordId,
    required this.title,
    required this.filePath,
    required this.estimatedBytes,
    required this.skipReason,
    required this.skipMessage,
    required this.willDeleteFile,
    this.snapshot,
    this.expectedSha256 = '',
    this.activeTask = false,
  });

  final String recordId;
  final String title;
  final String filePath;
  final int estimatedBytes;
  final DownloadDeleteBlockReason skipReason;
  final String skipMessage;
  final bool willDeleteFile;

  /// 预览时文件快照；执行时比对，变化则拒绝删除该文件。
  final DownloadPathSnapshot? snapshot;
  final String expectedSha256;
  final bool activeTask;

  bool get actionable => skipReason == DownloadDeleteBlockReason.none;
  String get skipReasonWire => skipReason.name;

  Map<String, dynamic> toJson() => {
    'recordId': recordId,
    'title': title,
    'filePath': filePath,
    'estimatedBytes': estimatedBytes,
    'skipReason': skipReason.name,
    if (skipMessage.isNotEmpty) 'skipMessage': skipMessage,
    'willDeleteFile': willDeleteFile,
    'actionable': actionable,
    'activeTask': activeTask,
    if (expectedSha256.isNotEmpty) 'expectedSha256': expectedSha256,
    if (snapshot != null)
      'snapshot': {
        'normalizedPath': snapshot!.normalizedPath,
        'exists': snapshot!.exists,
        'size': snapshot!.size,
        'modifiedMs': snapshot!.modifiedMs,
        'isLink': snapshot!.isLink,
        'isDirectory': snapshot!.isDirectory,
        'realPath': snapshot!.realPath,
      },
  };
}

/// 作用域清理预览：确认框显示数量、范围、预计字节和跳过原因。
class DownloadScopePlan {
  const DownloadScopePlan({
    required this.scope,
    required this.deleteFiles,
    required this.items,
    required this.createdAtMs,
    this.otherMemberCount = 0,
    this.unownedCount = 0,
    this.rejected = false,
    this.rejectReason = DownloadDeleteBlockReason.none,
    this.rejectMessage = '',
  });

  final DownloadScope scope;
  final bool deleteFiles;
  final List<DownloadScopePlanItem> items;
  final int createdAtMs;

  /// 其他成员的任务数（不在本作用域，不显示敏感条目）。
  final int otherMemberCount;

  /// 未归属旧任务数（不在本作用域，不自动清理）。
  final int unownedCount;

  /// 预览阶段即被拒绝（无权限/成员不匹配）。
  final bool rejected;
  final DownloadDeleteBlockReason rejectReason;
  final String rejectMessage;

  List<DownloadScopePlanItem> get actionableItems =>
      items.where((item) => item.actionable).toList(growable: false);

  List<DownloadScopePlanItem> get skippedItems =>
      items.where((item) => !item.actionable).toList(growable: false);

  int get actionableCount => actionableItems.length;

  /// 预计字节：仅删除文件模式下统计可删文件大小。
  int get estimatedBytes => deleteFiles
      ? actionableItems.fold<int>(0, (sum, item) => sum + item.estimatedBytes)
      : 0;

  /// 跳过原因聚合（wire → 数量）。
  Map<String, int> get skipSummary {
    final out = <String, int>{};
    for (final item in skippedItems) {
      final key = item.skipReason.name;
      out[key] = (out[key] ?? 0) + 1;
    }
    return out;
  }

  /// 给确认框/提示使用的中文跳过摘要。
  String get skipSummaryText {
    final parts = <String>[];
    void add(String label, int count) {
      if (count > 0) parts.add('$label $count 个');
    }

    int countOf(DownloadDeleteBlockReason reason) =>
        skippedItems.where((item) => item.skipReason == reason).length;
    add('保留项', countOf(DownloadDeleteBlockReason.protectedRetained));
    add('正在播放/占用', countOf(DownloadDeleteBlockReason.inUse));
    add('共享引用', countOf(DownloadDeleteBlockReason.sharedReference));
    add('外部原片', countOf(DownloadDeleteBlockReason.externalOriginal));
    add('非托管副本', countOf(DownloadDeleteBlockReason.notManagedCopy));
    add('文件缺失', countOf(DownloadDeleteBlockReason.missing));
    add('路径不安全', countOf(DownloadDeleteBlockReason.outsideManagedRoot));
    add('链接/联接', countOf(DownloadDeleteBlockReason.symlinkOrJunction));
    add('文件变化', countOf(DownloadDeleteBlockReason.fileChanged));
    if (unownedCount > 0) parts.add('未归属旧任务 $unownedCount 个');
    if (otherMemberCount > 0) parts.add('其他档案 $otherMemberCount 个');
    return parts.join('、');
  }

  Map<String, dynamic> toJson() => {
    'scope': scope.toJson(),
    'deleteFiles': deleteFiles,
    'createdAtMs': createdAtMs,
    'actionableCount': actionableCount,
    'estimatedBytes': estimatedBytes,
    'otherMemberCount': otherMemberCount,
    'unownedCount': unownedCount,
    'skipSummary': skipSummary,
    'rejected': rejected,
    if (rejected) 'rejectReason': rejectReason.name,
    if (rejectMessage.isNotEmpty) 'rejectMessage': rejectMessage,
    'items': [for (final item in items) item.toJson()],
  };
}

/// 执行结果中的单条结果（跳过/失败/成功）。
class DownloadScopeItemOutcome {
  const DownloadScopeItemOutcome({
    required this.recordId,
    required this.title,
    required this.reason,
    required this.message,
    this.removedRecord = false,
    this.deletedFile = false,
    this.reclaimedBytes = 0,
    this.retryable = false,
  });

  final String recordId;
  final String title;
  final DownloadDeleteBlockReason reason;
  final String message;
  final bool removedRecord;
  final bool deletedFile;
  final int reclaimedBytes;
  final bool retryable;

  bool get skipped => !removedRecord && !deletedFile && !retryable;
  bool get failed => retryable;

  Map<String, dynamic> toJson() => {
    'recordId': recordId,
    'title': title,
    'reason': reason.name,
    'message': message,
    'removedRecord': removedRecord,
    'deletedFile': deletedFile,
    'reclaimedBytes': reclaimedBytes,
    'retryable': retryable,
  };
}

/// 作用域清理执行结果。
class DownloadScopeClearResult {
  const DownloadScopeClearResult({
    required this.scope,
    required this.deleteFiles,
    required this.outcomes,
    required this.reclaimedBytes,
    this.rejected = false,
    this.rejectReason = DownloadDeleteBlockReason.none,
    this.rejectMessage = '',
  });

  final DownloadScope scope;
  final bool deleteFiles;
  final List<DownloadScopeItemOutcome> outcomes;

  /// 实际删除成功文件的字节数（失败/跳过不计）。
  final int reclaimedBytes;
  final bool rejected;
  final DownloadDeleteBlockReason rejectReason;
  final String rejectMessage;

  int get removedRecords => outcomes.where((item) => item.removedRecord).length;
  int get deletedFiles => outcomes.where((item) => item.deletedFile).length;
  List<DownloadScopeItemOutcome> get skipped =>
      outcomes.where((item) => item.skipped).toList(growable: false);
  List<DownloadScopeItemOutcome> get failed =>
      outcomes.where((item) => item.failed).toList(growable: false);

  Map<String, dynamic> toJson() => {
    'scope': scope.toJson(),
    'deleteFiles': deleteFiles,
    'rejected': rejected,
    if (rejected) 'rejectReason': rejectReason.name,
    if (rejectMessage.isNotEmpty) 'rejectMessage': rejectMessage,
    'removedRecords': removedRecords,
    'deletedFiles': deletedFiles,
    'reclaimedBytes': reclaimedBytes,
    'outcomes': [for (final item in outcomes) item.toJson()],
  };
}

/// 完播清理时文件仍被占用（在播/写入）而登记的待复核项。
///
/// 只记录原身份（记录 ID、成员、作品、规范集号、版本），不保存路径或地址；
/// 待播放退出/释放后由 [VideoDownloadManager.retryPendingWatchedCleanups]
/// 按原身份重新核对再清理，只清预期的那一份。
class WatchedCleanupHold {
  const WatchedCleanupHold({
    required this.recordId,
    required this.memberId,
    required this.workId,
    required this.episodeToken,
    required this.versionId,
    required this.title,
    required this.createdAtMs,
    this.reason = 'inUse',
    this.attempts = 0,
  });

  final String recordId;
  final String memberId;
  final String workId;
  final String episodeToken;
  final String versionId;
  final String title;
  final int createdAtMs;
  final String reason;
  final int attempts;

  WatchedCleanupHold copyWith({int? attempts}) => WatchedCleanupHold(
    recordId: recordId,
    memberId: memberId,
    workId: workId,
    episodeToken: episodeToken,
    versionId: versionId,
    title: title,
    createdAtMs: createdAtMs,
    reason: reason,
    attempts: attempts ?? this.attempts,
  );

  /// 从持久化登记恢复（只接受完整身份字段；异常/缺字段返回 null）。
  static WatchedCleanupHold? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    String text(String key) => (raw[key] ?? '').toString().trim();
    final recordId = text('recordId');
    final memberId = text('memberId');
    final workId = text('workId');
    final episodeToken = text('episodeToken');
    if (recordId.isEmpty ||
        memberId.isEmpty ||
        workId.isEmpty ||
        episodeToken.isEmpty) {
      return null;
    }
    final attemptsRaw = raw['attempts'];
    final createdRaw = raw['createdAtMs'];
    final attempts = attemptsRaw is num ? attemptsRaw.toInt() : 0;
    final createdAtMs = createdRaw is num ? createdRaw.toInt() : 0;
    return WatchedCleanupHold(
      recordId: recordId,
      memberId: memberId,
      workId: workId,
      episodeToken: episodeToken,
      versionId: text('versionId'),
      title: (raw['title'] ?? '').toString(),
      createdAtMs: createdAtMs < 0 ? 0 : createdAtMs,
      reason: text('reason').isEmpty ? 'inUse' : text('reason'),
      attempts: attempts < 0 ? 0 : attempts,
    );
  }

  Map<String, dynamic> toJson() => {
    'recordId': recordId,
    'memberId': memberId,
    'workId': workId,
    'episodeToken': episodeToken,
    'versionId': versionId,
    'title': title,
    'createdAtMs': createdAtMs,
    'reason': reason,
    'attempts': attempts,
  };
}

/// 看完清理结果（默认关闭；开启后按成员执行并报告实际回收）。
class WatchedCleanupResult {
  const WatchedCleanupResult({
    required this.memberId,
    required this.enabled,
    this.skippedReason = '',
    this.deletedRecords = 0,
    this.deletedFiles = 0,
    this.reclaimedBytes = 0,
    this.cacheReclaimedBytes = 0,
    this.outcomes = const [],
    this.holds = const [],
  });

  final String memberId;
  final bool enabled;
  final String skippedReason;
  final int deletedRecords;
  final int deletedFiles;
  final int reclaimedBytes;
  final int cacheReclaimedBytes;
  final List<DownloadScopeItemOutcome> outcomes;

  /// 本次登记/仍保留的占用待复核项（释放后可按原身份重试）。
  final List<WatchedCleanupHold> holds;

  bool get ran => enabled && skippedReason.isEmpty;
  int get heldCount => holds.length;

  Map<String, dynamic> toJson() => {
    'memberId': memberId,
    'enabled': enabled,
    if (skippedReason.isNotEmpty) 'skippedReason': skippedReason,
    'ran': ran,
    'deletedRecords': deletedRecords,
    'deletedFiles': deletedFiles,
    'reclaimedBytes': reclaimedBytes,
    'cacheReclaimedBytes': cacheReclaimedBytes,
    'outcomes': [for (final item in outcomes) item.toJson()],
    if (holds.isNotEmpty) 'holds': [for (final hold in holds) hold.toJson()],
  };
}
