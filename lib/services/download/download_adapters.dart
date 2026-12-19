/// 下载模块与 A 的播放器/来源刷新/预取状态之间的适配类型（B 侧定义，A 负责转换）。
///
/// 约定：
/// - 请求只携带稳定身份与受控资源引用（下载任务 id），禁止用路径、标题、
///   临时 URL 或当前活动成员充当身份；
/// - A 把 [OfflinePlaybackRequest] 转成现有持久化播放入口，并把
///   [OfflineSourceRefreshRequest] 转成按原来源刷新合法地址/请求头的适配器；
/// - 刷新结果只回传给下载器/预取器，不写入记录、日志或证据。
library;

import 'package:flutter/widgets.dart';

import '../relay/stream_cache_io.dart';

/// 下载资源播放入口的状态（与 A 的 playbackResult 对齐）。
enum OfflinePlaybackStatus {
  opened('opened'),
  needsPermission('needsPermission'),
  missingMedia('missingMedia'),
  corrupted('corrupted'),
  needsNetwork('needsNetwork'),
  sourceUnavailable('sourceUnavailable'),
  needsChoice('needsChoice'),
  canceled('canceled');

  const OfflinePlaybackStatus(this.wire);

  final String wire;

  static OfflinePlaybackStatus fromWire(String? raw) {
    for (final value in OfflinePlaybackStatus.values) {
      if (value.wire == raw) return value;
    }
    return OfflinePlaybackStatus.sourceUnavailable;
  }
}

class OfflinePlaybackOpenResult {
  const OfflinePlaybackOpenResult({
    required this.status,
    this.message = '',
    this.sessionId = '',
    this.firstStablePositionMs = 0,
  });

  final OfflinePlaybackStatus status;
  final String message;
  final String sessionId;
  final int firstStablePositionMs;

  bool get opened => status == OfflinePlaybackStatus.opened;

  factory OfflinePlaybackOpenResult.fromWire(
    String? status, {
    String message = '',
  }) => OfflinePlaybackOpenResult(
    status: OfflinePlaybackStatus.fromWire(status),
    message: message,
  );
}

/// 传给 A 的离线播放请求（字段与 A0 约定的 playbackRequest 对齐）。
class OfflinePlaybackRequest {
  const OfflinePlaybackRequest({
    required this.requestId,
    required this.memberId,
    required this.scopeKind,
    required this.subscriptionId,
    required this.mediaScopeId,
    required this.workId,
    required this.episodeToken,
    required this.versionId,
    required this.resourceRef,
    required this.startPositionMs,
    required this.allowRecord,
    required this.allowReport,
    required this.launchedAtMs,
    this.expectedDurationMs,
    this.seasonNumber,
    this.episodeNumber,
    this.originalEpisodeOrder,
    this.resumeMode = 'resume',
  });

  final String requestId;
  final String memberId;

  /// `subscription` | `mediaLibrary` | `mediaServer`。
  final String scopeKind;
  final String subscriptionId;
  final String mediaScopeId;
  final String workId;
  final String episodeToken;
  final String? versionId;

  /// 受控资源引用：下载任务 id（不是路径/URL）。
  final String resourceRef;

  /// 固定为 `download`，A 据此走已验证下载的独立播放入口。
  String get sourceKind => 'download';

  final int startPositionMs;
  final bool allowRecord;
  final bool allowReport;
  final int launchedAtMs;
  final int? expectedDurationMs;

  /// 与 A0 interfaces v2 对齐的可选字段：原始季/集号、原始集序、起播模式。
  /// 下载页不自行猜起点，[resumeMode] 默认 `resume` 由 A 按精确身份查询进度。
  final int? seasonNumber;
  final int? episodeNumber;
  final int? originalEpisodeOrder;
  final String resumeMode;

  Map<String, dynamic> toDebugJson() => {
    'requestId': requestId,
    'memberId': memberId,
    'scopeKind': scopeKind,
    'subscriptionId': subscriptionId,
    'mediaScopeId': mediaScopeId,
    'workId': workId,
    'episodeToken': episodeToken,
    'versionId': versionId,
    'sourceKind': sourceKind,
    'resourceRef': resourceRef,
    'startPositionMs': startPositionMs,
    'allowRecord': allowRecord,
    'allowReport': allowReport,
    'launchedAtMs': launchedAtMs,
    if (expectedDurationMs != null) 'expectedDurationMs': expectedDurationMs,
    if (seasonNumber != null) 'seasonNumber': seasonNumber,
    if (episodeNumber != null) 'episodeNumber': episodeNumber,
    if (originalEpisodeOrder != null)
      'originalEpisodeOrder': originalEpisodeOrder,
    'resumeMode': resumeMode,
  };
}

/// A 提供的离线播放入口（内部转调 openPersistentPlayback）。
typedef OfflinePlaybackOpener = Future<OfflinePlaybackOpenResult> Function(
  BuildContext context,
  OfflinePlaybackRequest request,
);

/// 由 A 在内部解析后的本地受控资源（只交给播放器，不落盘、不进日志）。
class OfflineLocalResource {
  const OfflineLocalResource({
    required this.recordId,
    required this.filePath,
    required this.sizeBytes,
    required this.sha256,
    required this.verified,
    required this.title,
    required this.hls,
  });

  final String recordId;
  final String filePath;
  final int sizeBytes;
  final String sha256;
  final bool verified;
  final String title;
  final bool hls;
}

/// 按原来源刷新下载地址/请求头的请求（B 侧定义；A 转换成自己的适配器入参）。
class OfflineSourceRefreshRequest {
  const OfflineSourceRefreshRequest({
    required this.requestId,
    required this.memberId,
    required this.scopeKind,
    required this.subscriptionId,
    required this.mediaScopeId,
    required this.workId,
    required this.episodeToken,
    required this.versionId,
    required this.provider,
    required this.reason,
    required this.requestedAtMs,
    this.sourceUrl = '',
  });

  final String requestId;
  final String memberId;
  final String scopeKind;
  final String subscriptionId;
  final String mediaScopeId;
  final String workId;
  final String episodeToken;
  final String? versionId;
  final String provider;

  /// `resume` | `retry` | `expired` | `batch`。
  final String reason;
  final int requestedAtMs;

  /// 旧任务里保存的原始地址（可能已过期；只用于排查/兜底，不是身份）。
  final String sourceUrl;
}

/// 刷新后的合法来源；只回传给下载器，不写入记录/日志/备份。
class OfflineSourceRefreshResult {
  const OfflineSourceRefreshResult({
    required this.url,
    this.headers = const <String, String>{},
    this.provider = '',
    this.expiresAtMs,
    this.workId = '',
    this.episodeToken = '',
    this.versionId,
    this.failureCode = 'none',
    this.message = '',
  });

  final String url;
  final Map<String, String> headers;
  final String provider;
  final int? expiresAtMs;

  /// 可选：来源返回的身份字段；若提供必须与原任务一致，否则拒绝替换。
  final String workId;
  final String episodeToken;
  final String? versionId;

  /// 非 none 表示刷新失败（如 needsLogin / sourceUnavailable / temporarySession）。
  final String failureCode;
  final String message;

  bool get ok => url.trim().isNotEmpty && failureCode == 'none';
}

/// A 提供的来源刷新适配器（B 在恢复/重试/批量入队时调用）。
typedef OfflineSourceRefresh = Future<OfflineSourceRefreshResult?> Function(
  OfflineSourceRefreshRequest request,
);

/// 全局接线点：A 可在 app_state / 播放器初始化时赋值，B 的页面与预取器
/// 会优先使用构造参数，其次使用这里注册的实现（避免 B 直接依赖 A 的宿主页）。
class OfflineDownloadHooks {
  OfflineDownloadHooks._();

  static OfflinePlaybackOpener? playbackOpener;
  static OfflineSourceRefresh? sourceRefresh;

  /// A 提供的唯一公共流式缓存访问器；下载页、设置页、中继、淘汰与看完清理
  /// 都经它取得同一个 [StreamDiskCache]，避免各自新建导致保留集合不同步。
  static StreamDiskCache? Function()? cacheAccessor;

  static void clear() {
    playbackOpener = null;
    sourceRefresh = null;
    cacheAccessor = null;
  }
}

/// 预取所需的播放/网络/空间状态快照（由 A 在播放器生命周期中采集）。
class PrefetchEnvironment {
  const PrefetchEnvironment({
    required this.isPlaying,
    required this.isStalled,
    required this.memberAllowed,
    required this.platformSupportsPrefetch,
    required this.networkType,
    required this.freeBytes,
    required this.trafficUsedBytes,
    this.activeWorkId,
    this.activeEpisodeToken,
  });

  final bool isPlaying;

  /// 卡顿/缓冲中：立即取消预取，优先当前播放。
  final bool isStalled;
  final bool memberAllowed;

  /// 是否具备 Windows 单码率 HLS 预取能力（其他平台不启动）。
  final bool platformSupportsPrefetch;

  /// `wifi` | `ethernet` | `mobile` | `other` | `unknown`。
  final String networkType;

  /// 可用磁盘空间（字节）；null = 无法判断（保守停止）。
  final int? freeBytes;

  /// 调用时刻宿主已统计的已用流量（字节）；null = 无法判断（保守停止）。
  /// 若宿主按 `PrefetchStats.prefetchTrafficBytes` 统计则已含此前预取；
  /// 本次预取调用内新产生的字节由控制器内部累加，不要求宿主预扣。
  final int? trafficUsedBytes;

  /// 当前正在播放的作品/集（用于换剧/换集取消）。
  final String? activeWorkId;
  final String? activeEpisodeToken;

  PrefetchEnvironment copyWith({
    bool? isPlaying,
    bool? isStalled,
    bool? memberAllowed,
    bool? platformSupportsPrefetch,
    String? networkType,
    int? freeBytes,
    int? trafficUsedBytes,
    String? activeWorkId,
    String? activeEpisodeToken,
  }) => PrefetchEnvironment(
    isPlaying: isPlaying ?? this.isPlaying,
    isStalled: isStalled ?? this.isStalled,
    memberAllowed: memberAllowed ?? this.memberAllowed,
    platformSupportsPrefetch:
        platformSupportsPrefetch ?? this.platformSupportsPrefetch,
    networkType: networkType ?? this.networkType,
    freeBytes: freeBytes ?? this.freeBytes,
    trafficUsedBytes: trafficUsedBytes ?? this.trafficUsedBytes,
    activeWorkId: activeWorkId ?? this.activeWorkId,
    activeEpisodeToken: activeEpisodeToken ?? this.activeEpisodeToken,
  );
}
