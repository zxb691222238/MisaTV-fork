// MISA-05-01 A4：下载/媒体库/私人服务器的统一持久化播放入口。
//
// 身份只使用稳定 ID；路径、标题和临时 URL 不能单独作为影片身份。
// 请求发起时锁定成员与范围，异步解析返回后再次复核权限。
import '../../models/vod.dart';
import '../player/episode_target.dart';

enum PersistentPlaybackSource {
  online,
  download,
  mediaLibrary,
  mediaServer,
  localTemp,
}

enum PersistentPlaybackStatus {
  opened,
  needsPermission,
  missingMedia,
  corrupted,
  needsNetwork,
  sourceUnavailable,
  needsChoice,
  canceled,
}

/// 起播语义：0 不能同时表示“用户选择从头”和“未知起点”。
enum PlaybackResumeMode {
  /// 按成员/范围/作品/集/版本查询已保存位置；无记录时从头。
  resume,

  /// 用户明确选择从头，不读已保存位置。
  fromStart,

  /// 新会话，使用请求里显式给出的 startPositionMs。
  newSession,
}

class PersistentPlaybackRequest {
  const PersistentPlaybackRequest({
    required this.requestId,
    required this.memberId,
    required this.scopeKind,
    required this.workId,
    required this.episodeToken,
    required this.sourceKind,
    required this.resourceRef,
    this.subscriptionId = '',
    this.mediaScopeId = '',
    this.seasonNumber,
    this.episodeNumber,
    this.originalEpisodeOrder,
    this.versionId,
    this.startPositionMs = 0,
    this.resumeMode = PlaybackResumeMode.resume,
    this.allowRecord = true,
    this.allowReport = false,
    this.launchedAtMs = 0,
    this.expectedDurationMs,
  });

  final String requestId;
  final String memberId;

  /// subscription | mediaLibrary | mediaServer
  final String scopeKind;
  final String subscriptionId;
  final String mediaScopeId;

  /// 订阅：`sourceKey|vodId`；媒体库：`library:<id>:<stable>`；服务器：`server:<binding>:<stable>`。
  final String workId;
  final String episodeToken;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? originalEpisodeOrder;
  final String? versionId;
  final PersistentPlaybackSource sourceKind;

  /// 受控资源引用（下载任务 id / 媒体库条目 id / 服务器条目 id），不是路径或 URL。
  final String resourceRef;
  final int startPositionMs;
  final PlaybackResumeMode resumeMode;
  final bool allowRecord;
  final bool allowReport;
  final int launchedAtMs;
  final int? expectedDurationMs;
}

/// 适配器解析出的可播放资源；只在本机内存中传递，不落盘。
class PersistentPlaybackResource {
  const PersistentPlaybackResource({
    this.localPath,
    this.url,
    this.headers = const {},
    this.workTitle = '',
    this.episodeLabel = '',
    this.durationMs,
    this.sourceKey,
    this.vodId,
    this.versionId,
  });

  final String? localPath;
  final String? url;
  final Map<String, String> headers;
  final String workTitle;
  final String episodeLabel;
  final int? durationMs;
  final String? sourceKey;
  final String? vodId;
  final String? versionId;
}

class PersistentPlaybackResult {
  const PersistentPlaybackResult({
    required this.status,
    this.requestId = '',
    this.sessionId = '',
    this.workId = '',
    this.episodeToken = '',
    this.versionId,
    this.message = '',
    this.resolvedStartPositionMs = 0,
  });

  final PersistentPlaybackStatus status;
  final String requestId;
  final String sessionId;
  final String workId;
  final String episodeToken;
  final String? versionId;
  final String message;

  /// 实际采用的起播位置：用于日志/证据区分“保存位置”和“用户从头”。
  final int resolvedStartPositionMs;

  bool get opened => status == PersistentPlaybackStatus.opened;
}

typedef PersistentResourceResolver =
    Future<PersistentPlaybackResource?> Function(
      PersistentPlaybackRequest request,
    );

/// 只读权限判断：成员、范围、稳定身份与订阅作品的家庭权限。
///
/// 不依赖页面先筛选；伪造空范围、缺失作品/集、越界工作 ID 都在这里拒绝。
/// [allowsScope] 由宿主注入（媒体库目录授权/服务器绑定）；不传时只做
/// 身份前缀与成员校验。
bool allowsPersistentPlayback(
  PersistentPlaybackRequest request, {
  required String activeMemberId,
  required bool Function(VodItem item) allowsVod,
  String activeProfileId = '',
  String? workTitle,
  bool Function(
    String scopeKind,
    String mediaScopeId,
    String workId,
    String resourceRef,
  )?
  allowsScope,
}) {
  final member = request.memberId.trim();
  if (member.isEmpty || member != activeMemberId) return false;
  final scope = request.scopeKind;
  if (scope != 'subscription' &&
      scope != 'mediaLibrary' &&
      scope != 'mediaServer') {
    return false;
  }
  if (request.resourceRef.trim().isEmpty) return false;
  if (canonicalEpisodeToken(request.episodeToken).isEmpty) return false;
  if (scope == 'subscription') {
    final requestedProfile = request.subscriptionId.trim();
    final currentProfile = activeProfileId.trim();
    if (requestedProfile.isNotEmpty &&
        requestedProfile != 'default' &&
        currentProfile.isNotEmpty &&
        currentProfile != 'default' &&
        requestedProfile != currentProfile) {
      return false;
    }
    final parts = request.workId.split('|');
    if (parts.length < 2) return false;
    final vodId = parts.last.trim();
    final sourceKey = parts[parts.length - 2].trim();
    if (vodId.isEmpty || sourceKey.isEmpty) return false;
    return allowsVod(
      VodItem(id: vodId, name: workTitle ?? '', sourceKey: sourceKey),
    );
  }
  final scopeId = request.mediaScopeId.trim();
  if (scopeId.isEmpty) return false;
  final prefix = scope == 'mediaLibrary'
      ? 'library:$scopeId:'
      : 'server:$scopeId:';
  if (!request.workId.startsWith(prefix) ||
      request.workId.length <= prefix.length) {
    return false;
  }
  if (allowsScope != null) {
    return allowsScope(scope, scopeId, request.workId, request.resourceRef);
  }
  return true;
}
