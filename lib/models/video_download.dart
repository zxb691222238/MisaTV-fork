/// 播放器「下载视频」的进度、失败分类与命名辅助。
///
/// MISA-05-01: 下载任务需要区分临时缓存 / 用户保留的离线副本 / 外部原片，
/// 并且把失败原因、完整性校验和续传校验信息随进度一起上报给管理器持久化。
class VideoDownloadProgress {
  const VideoDownloadProgress({
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.completedSegments = 0,
    this.totalSegments = 0,
    this.stage = '准备中…',
    this.done = false,
    this.cancelled = false,
    this.paused = false,
    this.path = '',
    this.error = '',
    this.failureCode = DownloadFailureCode.none,
    this.verified = false,
    this.sha256 = '',
    this.etag = '',
    this.lastModified = '',
    this.hlsFingerprint = '',
    this.targetPath = '',
  });

  final int receivedBytes;

  /// 总字节数；0 = 未知（HLS 分段下载时通常只能按段数估算）。
  final int totalBytes;
  final int completedSegments;
  final int totalSegments;

  /// 面向用户的一行状态（「下载中…」「合并分片…」）。
  final String stage;
  final bool done;
  final bool cancelled;

  /// 用户主动暂停：保留 `.part`，可以再次继续。
  final bool paused;

  /// 完成后的文件绝对路径。
  final String path;

  /// 失败原因（空 = 没有失败）。
  final String error;

  /// 结构化失败原因；[error] 是给用户看的中文说明。
  final DownloadFailureCode failureCode;

  /// 完整校验是否通过（只有通过校验并原子发布后才为 true）。
  final bool verified;

  /// 最终文件内容的 SHA-256（小写十六进制）。
  final String sha256;

  /// 源站版本校验器：续传时用来确认还是同一份资源。
  final String etag;
  final String lastModified;

  /// HLS 媒体清单指纹：清单变化后不能把旧分片和新分片拼在一起。
  final String hlsFingerprint;

  /// 任务的目标文件路径（HLS 在开始后确定，用于重启后续传同一目标）。
  final String targetPath;

  bool get failed =>
      error.isNotEmpty || failureCode != DownloadFailureCode.none;
  bool get active => !done && !cancelled && !failed && !paused;

  /// 进度（0–1）；未知时返回 null（界面用不确定进度条）。
  double? get fraction {
    if (totalBytes > 0) {
      return (receivedBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalSegments > 0) {
      return (completedSegments / totalSegments).clamp(0.0, 1.0);
    }
    return null;
  }

  VideoDownloadProgress copyWith({
    int? receivedBytes,
    int? totalBytes,
    int? completedSegments,
    int? totalSegments,
    String? stage,
    bool? done,
    bool? cancelled,
    bool? paused,
    String? path,
    String? error,
    DownloadFailureCode? failureCode,
    bool? verified,
    String? sha256,
    String? etag,
    String? lastModified,
    String? hlsFingerprint,
    String? targetPath,
  }) => VideoDownloadProgress(
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    completedSegments: completedSegments ?? this.completedSegments,
    totalSegments: totalSegments ?? this.totalSegments,
    stage: stage ?? this.stage,
    done: done ?? this.done,
    cancelled: cancelled ?? this.cancelled,
    paused: paused ?? this.paused,
    path: path ?? this.path,
    error: error ?? this.error,
    failureCode: failureCode ?? this.failureCode,
    verified: verified ?? this.verified,
    sha256: sha256 ?? this.sha256,
    etag: etag ?? this.etag,
    lastModified: lastModified ?? this.lastModified,
    hlsFingerprint: hlsFingerprint ?? this.hlsFingerprint,
    targetPath: targetPath ?? this.targetPath,
  );
}

/// 下载资源类别：三种资源分开管理，清理策略互不影响。
enum DownloadResourceKind {
  /// 用户保留的离线副本（手动下载 / 缓存转离线），受托管但不会被自动清理。
  offlineCopy('offlineCopy', '离线副本'),

  /// 播放过程中顺带写入的流式临时缓存，可被配额淘汰或清缓存回收。
  streamCache('streamCache', '流式缓存'),

  /// 外部原片（私人媒体库等），只读展示来源，任何清理操作都不能删除。
  externalOriginal('externalOriginal', '外部原片'),

  /// 旧版本记录：不知道来源类别，按保守策略处理（不自动清理、可认领）。
  legacyUnknown('legacyUnknown', '旧任务');

  const DownloadResourceKind(this.wire, this.label);

  final String wire;
  final String label;

  static DownloadResourceKind fromWire(String? raw) {
    for (final value in DownloadResourceKind.values) {
      if (value.wire == raw) return value;
    }
    return DownloadResourceKind.legacyUnknown;
  }
}

/// 下载文件的完整性校验状态。
enum DownloadVerification {
  /// 尚未校验（旧记录或未完成任务）。
  unverified('unverified', '未校验'),

  /// 已通过长度与摘要校验并原子发布。
  verified('verified', '已校验'),

  /// 校验失败，文件不可作为离线资源打开。
  failed('failed', '校验失败');

  const DownloadVerification(this.wire, this.label);

  final String wire;
  final String label;

  static DownloadVerification fromWire(String? raw) {
    for (final value in DownloadVerification.values) {
      if (value.wire == raw) return value;
    }
    return DownloadVerification.unverified;
  }
}

/// 结构化失败原因；每项带面向用户的中文说明与是否可重试。
enum DownloadFailureCode {
  none('none', '', true),
  network('network', '网络连接中断，可稍后重试续传', true),
  http('http', '服务器返回错误，可稍后重试', true),
  rangeMismatch('rangeMismatch', '服务器返回的分段与本地进度不一致，已安全重下', true),
  versionChanged('versionChanged', '源文件版本已变化，已丢弃旧进度重新下载', true),
  incomplete('incomplete', '下载未完成，可稍后重试续传', true),
  noProgress('noProgress', '下载没有进展，已保留已完成部分，可稍后重试', true),
  unknownLength('unknownLength', '服务器未提供文件长度，无法确认完整性，未标记完成', true),
  overlong('overlong', '响应超出声明长度，已丢弃损坏部分', true),
  http416Incomplete('http416Incomplete', '本地文件不完整（服务器返回 416），已安全重下', true),
  diskFull('diskFull', '磁盘空间不足，已保留可恢复部分', true),
  cancelled('cancelled', '已取消', true),
  paused('paused', '已暂停', true),
  sourceUnavailable('sourceUnavailable', '原来源暂不可用，请重新授权或稍后重试', true),
  sourceChanged('sourceChanged', '来源返回的资源与原任务身份不一致，已拒绝替换', false),
  needsLogin('needsLogin', '该来源需要登录或重新授权，不会自动触发登录', false),
  temporarySession('temporarySession', '临时会话或受限流不支持离线下载', false),
  unsupportedLive('unsupportedLive', '直播或未结束的 HLS 清单不支持下载', false),
  unsupportedEncryption('unsupportedEncryption', '该线路的加密方式暂不支持下载', false),
  unsupportedFormat('unsupportedFormat', '该线路格式暂不支持下载', false),
  permissionDenied('permissionDenied', '当前档案没有下载或访问该内容的许可', false),
  unowned('unowned', '旧任务没有成员归属，请先认领或重新授权', false),
  verificationFailed('verificationFailed', '文件完整性校验失败，请重新下载', true),
  storageUnsafe('storageUnsafe', '文件不在受控下载目录内或正被使用，已拒绝删除', false),
  other('other', '下载失败，可稍后重试', true);

  const DownloadFailureCode(this.wire, this.message, this.retryable);

  final String wire;
  final String message;
  final bool retryable;

  static DownloadFailureCode fromWire(String? raw) {
    for (final value in DownloadFailureCode.values) {
      if (value.wire == raw) return value;
    }
    return DownloadFailureCode.none;
  }
}

/// 是否是 HLS 清单地址（播放前/下载前的快速判断）。
bool looksLikeHlsUrl(String url) {
  final lower = url.toLowerCase();
  return lower.contains('.m3u8') || lower.contains('m3u8');
}

/// 文件名清洗：去掉 Windows 不允许的字符与首尾空白/点号。
String sanitizeDownloadFileName(String raw) {
  var text = raw
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  while (text.endsWith('.') || text.endsWith(' ')) {
    text = text.substring(0, text.length - 1).trimRight();
  }
  if (text.length > 120) text = text.substring(0, 120).trimRight();
  return text.isEmpty ? 'video' : text;
}
