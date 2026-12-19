/// 手动下载的记录：把「下载视频」任务持久化，供下载管理页暂停 / 继续 / 删除。
///
/// 记录只保存下载所需的最小信息；文件本身仍放在边播缓存目录的 `downloads/`。
/// MISA-05-01 起记录携带稳定身份（成员、来源范围、作品/集/版本）、资源类别、
/// 完成与校验状态，并区分「有成员归属」与「无可靠归属的旧任务」。
library;

import 'video_download.dart';

enum VideoDownloadStatus {
  downloading,
  paused,
  completed,
  failed,
  cancelled,
  queued,
}

VideoDownloadStatus videoDownloadStatusFromName(String name) {
  for (final value in VideoDownloadStatus.values) {
    if (value.name == name) return value;
  }
  return VideoDownloadStatus.paused;
}

/// 任务归属：成员任务或无法确认归属的旧任务。
enum DownloadOwnership {
  member('member'),
  legacyUnowned('legacyUnowned');

  const DownloadOwnership(this.wire);

  final String wire;

  static DownloadOwnership fromWire(String? raw) {
    for (final value in DownloadOwnership.values) {
      if (value.wire == raw) return value;
    }
    return DownloadOwnership.legacyUnowned;
  }
}

class VideoDownloadRecord {
  VideoDownloadRecord({
    required this.id,
    required this.title,
    required this.url,
    required this.sourceUrl,
    Map<String, String> headers = const {},
    this.provider = '',
    this.hls = false,
    this.directory = '',
    this.filePath = '',
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.completedSegments = 0,
    this.totalSegments = 0,
    this.stage = '准备中…',
    this.status = VideoDownloadStatus.downloading,
    this.error = '',
    this.createdAt = 0,
    this.updatedAt = 0,
    this.schemaVersion = 2,
    this.ownership = DownloadOwnership.legacyUnowned,
    this.memberId = '',
    this.scopeKind = '',
    this.subscriptionId = '',
    this.mediaScopeId = '',
    this.workId = '',
    this.episodeToken = '',
    this.versionId,
    this.sourceKey = '',
    this.vodId = '',
    this.resourceKind = DownloadResourceKind.legacyUnknown,
    this.retained = false,
    this.verification = DownloadVerification.unverified,
    this.contentSha256 = '',
    this.verifiedAt = 0,
    this.verifiedBytes = 0,
    this.failureCode = DownloadFailureCode.none,
    this.pausedByUser = false,
    this.interrupted = false,
    this.etag = '',
    this.lastModified = '',
    this.hlsFingerprint = '',
    this.persistSource = true,
  }) : headers = Map<String, String>.from(headers);

  final String id;
  final String title;

  /// 实际下载地址（通常是本地中继的 `/play` 地址）。只在内存里用于当前任务；
  /// 新记录不把它写入持久化 JSON（重启后经来源适配器重新解析）。
  String url;

  /// 原始线路地址，换设备 / 重启后排查用；新记录同样不持久化。
  final String sourceUrl;
  final Map<String, String> headers;

  /// 网盘 provider（quark / uc / baidu…），重启后续传时重新包中继要用。
  final String provider;
  final bool hls;
  String directory;

  /// 目标文件路径；直链在开始下载时就确定，`.part` 就放在它旁边。
  String filePath;
  int receivedBytes;
  int totalBytes;
  int completedSegments;
  int totalSegments;
  String stage;
  VideoDownloadStatus status;
  String error;
  final int createdAt;
  int updatedAt;

  // ---- MISA-05-01: 稳定身份 / 归属 / 资源类别 / 校验 ----

  /// 记录格式版本：0/1 = 旧记录；2 = 本轮格式。
  int schemaVersion;

  /// 成员归属；[DownloadOwnership.legacyUnowned] 的旧任务不分配给任何成员，
  /// 尤其不能直接归到当前儿童档案。
  DownloadOwnership ownership;

  /// 发起成员（[ownership] 为 member 时非空）。
  String memberId;

  /// 来源范围：subscription / mediaLibrary / mediaServer。
  String scopeKind;
  String subscriptionId;
  String mediaScopeId;

  /// 稳定作品身份（订阅作品 `sourceKey|vodId`；媒体库/服务器为各自稳定 id）。
  String workId;

  /// 可信剧集 token（如 `S-E17`）；禁止用下标或标题充当身份。
  String episodeToken;

  /// 剪辑/版本；未知用 null。
  String? versionId;

  /// 订阅来源键与站点作品 id（方便来源适配器按原来源刷新地址）。
  String sourceKey;
  String vodId;

  /// 资源类别：离线副本 / 流式缓存 / 外部原片 / 旧任务未知。
  DownloadResourceKind resourceKind;

  /// 用户保留项：保留项不会被自动清理，也不会成为清缓存目标。
  bool retained;

  /// 完整性校验状态；只有 [DownloadVerification.verified] 才允许离线打开。
  DownloadVerification verification;
  String contentSha256;
  int verifiedAt;
  int verifiedBytes;

  /// 结构化失败原因；[error] 为面向用户的说明。
  DownloadFailureCode failureCode;

  /// 用户手动暂停：重启后保持暂停，不会被自动恢复。
  bool pausedByUser;

  /// 上次进程退出时未完成，恢复后标记为暂停并记录可继续。
  bool interrupted;

  /// 源站版本校验器（续传时核对是否同一份资源）。
  String etag;
  String lastModified;

  /// HLS 媒体清单指纹（防止源变更后混拼分片）。
  String hlsFingerprint;

  /// 是否把 url / sourceUrl / headers 写入持久化 JSON。
  /// 新任务为 false（凭据与临时地址不落盘）；旧任务保持 true 以兼容续传。
  bool persistSource;

  bool get active => status == VideoDownloadStatus.downloading;

  bool get queued => status == VideoDownloadStatus.queued;

  /// 可以再次点「继续下载」（失败 / 暂停 / 被取消的任务）。
  bool get canResume =>
      status == VideoDownloadStatus.paused ||
      status == VideoDownloadStatus.failed ||
      status == VideoDownloadStatus.cancelled;

  bool get legacyUnowned => ownership == DownloadOwnership.legacyUnowned;

  /// 校验通过且文件已发布，可作为离线资源打开。
  bool get offlinePlayable =>
      status == VideoDownloadStatus.completed &&
      verification == DownloadVerification.verified &&
      filePath.trim().isNotEmpty;

  bool get isManagedOfflineCopy =>
      resourceKind == DownloadResourceKind.offlineCopy;

  /// 进度（0–1）；未知时返回 null。
  double? get fraction {
    if (totalBytes > 0) {
      return (receivedBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalSegments > 0) {
      return (completedSegments / totalSegments).clamp(0.0, 1.0);
    }
    return null;
  }

  /// 面向用户的失败说明：优先结构化文案，其次旧记录里的 error。
  /// 校验失败时显示具体原因（缺失/截断/替换/篡改），便于选择修复或重新下载。
  String get failureMessage {
    if (failureCode != DownloadFailureCode.none) {
      if (failureCode == DownloadFailureCode.verificationFailed &&
          error.trim().isNotEmpty) {
        return error.trim();
      }
      return failureCode.message;
    }
    return error;
  }

  /// 校验失败且需要显示「修复 / 重新下载」入口。
  bool get needsRepair =>
      verification == DownloadVerification.failed ||
      failureCode == DownloadFailureCode.verificationFailed;

  /// 身份去重键：同一成员 + 同一作品/集/版本视为同一任务。
  String get identityKey {
    if (workId.isEmpty || episodeToken.isEmpty) return '';
    return '$memberId|$scopeKind|$subscriptionId|$mediaScopeId|$workId|'
        '$episodeToken|${versionId ?? ''}';
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': 2,
    'id': id,
    'title': title,
    if (persistSource) ...{
      'url': url,
      'sourceUrl': sourceUrl,
      'headers': headers,
    },
    'provider': provider,
    'hls': hls,
    'directory': directory,
    'filePath': filePath,
    'receivedBytes': receivedBytes,
    'totalBytes': totalBytes,
    'completedSegments': completedSegments,
    'totalSegments': totalSegments,
    'stage': stage,
    'status': status.name,
    'error': error,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'persistSource': persistSource,
    'ownership': ownership.wire,
    'memberId': memberId,
    'scopeKind': scopeKind,
    'subscriptionId': subscriptionId,
    'mediaScopeId': mediaScopeId,
    'workId': workId,
    'episodeToken': episodeToken,
    if (versionId != null) 'versionId': versionId,
    'sourceKey': sourceKey,
    'vodId': vodId,
    'resourceKind': resourceKind.wire,
    'retained': retained,
    'verification': verification.wire,
    'contentSha256': contentSha256,
    'verifiedAt': verifiedAt,
    'verifiedBytes': verifiedBytes,
    'failureCode': failureCode.wire,
    'pausedByUser': pausedByUser,
    'interrupted': interrupted,
    'etag': etag,
    'lastModified': lastModified,
    'hlsFingerprint': hlsFingerprint,
  };

  static VideoDownloadRecord? fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim();
    final url = (json['url'] ?? '').toString().trim();
    final sourceUrl = (json['sourceUrl'] ?? '').toString().trim();
    final workId = (json['workId'] ?? '').toString().trim();
    if (id.isEmpty) return null;
    // 旧记录必须有 url；新记录 url 不落盘，但有稳定身份即可恢复。
    if (url.isEmpty && sourceUrl.isEmpty && workId.isEmpty) return null;
    final rawHeaders = json['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        final key = entry.key.toString();
        final value = entry.value?.toString() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) headers[key] = value;
      }
    }
    int asInt(Object? value) =>
        value is int ? value : int.tryParse(value?.toString() ?? '') ?? 0;
    final schemaVersion = asInt(json['schemaVersion']);
    final memberId = (json['memberId'] ?? '').toString().trim();
    final rawOwnership = json['ownership']?.toString();
    final ownership = rawOwnership == null
        ? (memberId.isNotEmpty
              ? DownloadOwnership.member
              : DownloadOwnership.legacyUnowned)
        : DownloadOwnership.fromWire(rawOwnership);
    final rawVersion = json['versionId']?.toString();
    final versionId = rawVersion == null || rawVersion.isEmpty
        ? null
        : rawVersion;
    final persistSource = json.containsKey('persistSource')
        ? json['persistSource'] == true
        : schemaVersion < 2;
    return VideoDownloadRecord(
      id: id,
      title: (json['title'] ?? '').toString(),
      url: url,
      sourceUrl: sourceUrl,
      headers: headers,
      provider: (json['provider'] ?? '').toString(),
      hls: json['hls'] == true,
      directory: (json['directory'] ?? '').toString(),
      filePath: (json['filePath'] ?? '').toString(),
      receivedBytes: asInt(json['receivedBytes']),
      totalBytes: asInt(json['totalBytes']),
      completedSegments: asInt(json['completedSegments']),
      totalSegments: asInt(json['totalSegments']),
      stage: (json['stage'] ?? '').toString(),
      status: videoDownloadStatusFromName((json['status'] ?? '').toString()),
      error: (json['error'] ?? '').toString(),
      createdAt: asInt(json['createdAt']),
      updatedAt: asInt(json['updatedAt']),
      schemaVersion: schemaVersion,
      ownership: ownership,
      memberId: memberId,
      scopeKind: (json['scopeKind'] ?? '').toString(),
      subscriptionId: (json['subscriptionId'] ?? '').toString(),
      mediaScopeId: (json['mediaScopeId'] ?? '').toString(),
      workId: workId,
      episodeToken: (json['episodeToken'] ?? '').toString(),
      versionId: versionId,
      sourceKey: (json['sourceKey'] ?? '').toString(),
      vodId: (json['vodId'] ?? '').toString(),
      resourceKind: DownloadResourceKind.fromWire(
        json['resourceKind']?.toString(),
      ),
      retained: json['retained'] == true,
      verification: DownloadVerification.fromWire(
        json['verification']?.toString(),
      ),
      contentSha256: (json['contentSha256'] ?? '').toString(),
      verifiedAt: asInt(json['verifiedAt']),
      verifiedBytes: asInt(json['verifiedBytes']),
      failureCode: DownloadFailureCode.fromWire(
        json['failureCode']?.toString(),
      ),
      pausedByUser: json['pausedByUser'] == true,
      interrupted: json['interrupted'] == true,
      etag: (json['etag'] ?? '').toString(),
      lastModified: (json['lastModified'] ?? '').toString(),
      hlsFingerprint: (json['hlsFingerprint'] ?? '').toString(),
      persistSource: persistSource,
    );
  }
}

/// 下载目录里扫描到的文件（用于管理「只清了记录、文件还在」的情况）。
class LocalDownloadFile {
  const LocalDownloadFile({
    required this.path,
    required this.size,
    required this.modified,
    this.partial = false,
  });

  final String path;
  final int size;
  final DateTime modified;

  /// 未完成的 `.part` 临时文件。
  final bool partial;

  String get name {
    final index = path.lastIndexOf(RegExp(r'[\\/]'));
    return index >= 0 ? path.substring(index + 1) : path;
  }
}
