// MISA-05-01 A4：把下载/媒体库/服务器的稳定请求转换为现有播放器会话。
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../models/site_config.dart';
import '../models/viewer_identity.dart';
import '../models/vod.dart';
import '../services/playback/persistent_playback.dart';
import '../services/playback/playback_progress.dart';
import '../state/app_state.dart';
import 'open_player.dart';
import 'pages/player_page.dart';

/// 统一持久化播放入口：权限在打开前和异步解析后各复核一次。
Future<PersistentPlaybackResult> openPersistentPlayback(
  BuildContext context,
  AppState app,
  PersistentPlaybackRequest request, {
  PersistentResourceResolver? resolveResource,
  bool Function(
    String scopeKind,
    String mediaScopeId,
    String workId,
    String resourceRef,
  )?
  allowsScope,
}) async {
  bool Function(
    String scopeKind,
    String mediaScopeId,
    String workId,
    String resourceRef,
  )
  scopeCheck =
      allowsScope ??
      (scopeKind, mediaScopeId, workId, resourceRef) =>
          app.allowsPersistentScope(
            scopeKind: scopeKind,
            mediaScopeId: mediaScopeId,
            workId: workId,
            resourceRef: resourceRef,
          );
  bool allowed([String? title, bool requireTitle = false]) {
    if (requireTitle &&
        (app.familyRestrictedActive || app.contentFilter.enabled) &&
        (title ?? '').trim().isEmpty) {
      // 儿童档案或启用内容过滤时，不能靠空标题绕过关键词检查。
      return false;
    }
    return allowsPersistentPlayback(
      request,
      activeMemberId: app.activeViewerId.value,
      activeProfileId: app.activeProfileId ?? '',
      allowsVod: (item) => app.familyAllowsVod(item, surface: 'history'),
      workTitle: title,
      allowsScope: scopeCheck,
    );
  }

  if (!context.mounted) {
    return PersistentPlaybackResult(
      status: PersistentPlaybackStatus.canceled,
      requestId: request.requestId,
    );
  }
  if (!allowed()) {
    return PersistentPlaybackResult(
      status: PersistentPlaybackStatus.needsPermission,
      requestId: request.requestId,
      message: '当前档案无权播放该内容',
    );
  }
  PersistentPlaybackResource? resource;
  if (resolveResource != null) {
    try {
      resource = await resolveResource(request);
    } catch (_) {
      resource = null;
    }
    if (!context.mounted) {
      return PersistentPlaybackResult(
        status: PersistentPlaybackStatus.canceled,
        requestId: request.requestId,
      );
    }
    // 异步期间切换成员/撤回许可：丢弃已解析结果，不播放。
    if (!allowed(resource?.workTitle, true)) {
      return PersistentPlaybackResult(
        status: PersistentPlaybackStatus.needsPermission,
        requestId: request.requestId,
        message: '成员或权限已变化，已取消播放',
      );
    }
  }
  if (resource == null) {
    final offline = request.sourceKind != PersistentPlaybackSource.online;
    return PersistentPlaybackResult(
      status: offline
          ? PersistentPlaybackStatus.missingMedia
          : PersistentPlaybackStatus.sourceUnavailable,
      requestId: request.requestId,
      message: offline ? '本地副本不可用' : '来源暂不可用',
    );
  }
  final localPath = resource.localPath;
  if (localPath != null &&
      localPath.isNotEmpty &&
      !File(localPath).existsSync()) {
    return PersistentPlaybackResult(
      status: PersistentPlaybackStatus.missingMedia,
      requestId: request.requestId,
      message: '本地文件缺失或已移动',
    );
  }
  final url = (localPath != null && localPath.isNotEmpty)
      ? localPath
      : (resource.url ?? '');
  if (url.isEmpty) {
    return PersistentPlaybackResult(
      status: PersistentPlaybackStatus.missingMedia,
      requestId: request.requestId,
      message: '没有可播放的本地资源或地址',
    );
  }

  final query = PlaybackProgressQuery(
    memberId: request.memberId,
    scopeKind: request.scopeKind,
    subscriptionId: request.subscriptionId,
    mediaScopeId: request.mediaScopeId,
    workId: request.workId,
    episodeToken: request.episodeToken,
    versionId: resource.versionId ?? request.versionId,
    expectedDurationMs: resource.durationMs ?? request.expectedDurationMs,
    allowRecord: request.allowRecord,
  );
  final progress = lookupPlaybackProgress(app.store, query);
  final progressIdentity = playbackProgressKey(query: query);
  var resolvedStart = request.startPositionMs;
  if (request.resumeMode == PlaybackResumeMode.fromStart) {
    resolvedStart = 0;
  } else if (request.resumeMode == PlaybackResumeMode.resume &&
      request.startPositionMs <= 0) {
    if (!progress.allowed) {
      return PersistentPlaybackResult(
        status: PersistentPlaybackStatus.needsChoice,
        requestId: request.requestId,
        message: '无法确认该资源的保存进度',
      );
    }
    if (progress.needsChoice) {
      return PersistentPlaybackResult(
        status: PersistentPlaybackStatus.needsChoice,
        requestId: request.requestId,
        message: '已保存进度与当前版本时长不一致，请选择从头或继续',
      );
    }
    resolvedStart = progress.positionMs;
  }
  if (resolvedStart < 0) resolvedStart = 0;

  String sourceKey;
  String vodId;
  final parts = request.workId.split('|');
  if (request.scopeKind == 'subscription' && parts.length >= 2) {
    sourceKey = resource.sourceKey ?? parts[parts.length - 2];
    vodId = resource.vodId ?? parts.last;
  } else {
    sourceKey = resource.sourceKey ?? request.sourceKind.name;
    vodId = resource.vodId ?? request.workId;
  }
  final flag = localPath != null ? '本地' : '媒体库';
  final episodeLabel = resource.episodeLabel.trim().isEmpty
      ? request.episodeToken
      : resource.episodeLabel.trim();
  final detail = VodDetail(
    id: vodId,
    name: resource.workTitle.trim().isEmpty ? episodeLabel : resource.workTitle,
    flags: [flag],
    episodes: {
      flag: [Episode(name: episodeLabel, url: url)],
    },
    sourceKey: sourceKey,
  );
  final site = SourceBean(
    key: sourceKey,
    name: request.sourceKind == PersistentPlaybackSource.mediaLibrary
        ? '私人媒体库'
        : '离线播放',
    type: 0,
    api: '',
  );
  final session = PlayerSession(
    detail: detail,
    site: site,
    flag: flag,
    episodeIndex: 0,
    episodes: detail.episodeList(flag),
    initialPlay: PlayResult(url: url, headers: resource.headers),
    startPositionMs: resolvedStart,
    ephemeral: !request.allowRecord,
    versionId: resource.versionId ?? request.versionId,
    progressWorkKey: progressIdentity.workKey,
    progressEpisodeToken: progressIdentity.token,
    progressVersionId: resource.versionId ?? request.versionId,
    viewerId: request.memberId.isEmpty ? null : ViewerId(request.memberId),
  );
  try {
    await openVodPlayer(context, app, session);
  } catch (_) {
    return PersistentPlaybackResult(
      status: PersistentPlaybackStatus.sourceUnavailable,
      requestId: request.requestId,
      message: '播放器打开失败',
    );
  }
  return PersistentPlaybackResult(
    status: PersistentPlaybackStatus.opened,
    requestId: request.requestId,
    workId: request.workId,
    episodeToken: progressIdentity.token,
    versionId: resource.versionId ?? request.versionId,
    resolvedStartPositionMs: resolvedStart,
  );
}
