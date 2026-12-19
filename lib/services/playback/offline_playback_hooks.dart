// MISA-05-01 A4：把 B 的离线下载播放/来源刷新接到 A 的统一播放入口。
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/site_config.dart';
import '../../models/video_download_record.dart';
import '../../models/vod.dart';
import '../../services/download/download_adapters.dart';
import '../../services/follow_center/follow_catalog.dart';
import '../../services/matching/episode_normalizer.dart';
import '../../services/player/episode_target.dart';
import '../../state/app_state.dart';
import '../playback/persistent_playback.dart';
import '../../ui/persistent_playback.dart';

void installOfflineDownloadHooks() {
  OfflineDownloadHooks.playbackOpener = _openOffline;
  OfflineDownloadHooks.sourceRefresh = _refreshSource;
}

Future<OfflinePlaybackOpenResult> _openOffline(
  BuildContext context,
  OfflinePlaybackRequest request,
) async {
  if (!context.mounted) {
    return const OfflinePlaybackOpenResult(
      status: OfflinePlaybackStatus.canceled,
    );
  }
  final app = AppScope.of(context);
  VideoDownloadRecord? record;
  for (final item in app.videoDownloads.records) {
    if (item.id == request.resourceRef) {
      record = item;
      break;
    }
  }
  if (record == null) {
    return const OfflinePlaybackOpenResult(
      status: OfflinePlaybackStatus.missingMedia,
      message: '离线副本记录不存在',
    );
  }
  if (record.memberId.isNotEmpty && record.memberId != request.memberId) {
    return const OfflinePlaybackOpenResult(
      status: OfflinePlaybackStatus.needsPermission,
      message: '离线副本不属于当前成员',
    );
  }
  if (record.memberId.isEmpty && app.familyRestrictedActive) {
    return const OfflinePlaybackOpenResult(
      status: OfflinePlaybackStatus.needsPermission,
      message: '未归属旧任务不能由儿童档案打开',
    );
  }
  if (!record.offlinePlayable) {
    return const OfflinePlaybackOpenResult(
      status: OfflinePlaybackStatus.missingMedia,
      message: '离线副本尚未校验完成',
    );
  }
  final result = await openPersistentPlayback(
    context,
    app,
    PersistentPlaybackRequest(
      requestId: request.requestId,
      memberId: request.memberId,
      scopeKind: request.scopeKind,
      subscriptionId: request.subscriptionId,
      mediaScopeId: request.mediaScopeId,
      workId: request.workId,
      episodeToken: request.episodeToken,
      versionId: request.versionId,
      sourceKind: PersistentPlaybackSource.download,
      resourceRef: request.resourceRef,
      startPositionMs: request.startPositionMs,
      resumeMode: PlaybackResumeMode.resume,
      allowRecord: request.allowRecord,
      allowReport: request.allowReport,
      launchedAtMs: request.launchedAtMs,
      expectedDurationMs: request.expectedDurationMs,
    ),
    resolveResource: (req) async => PersistentPlaybackResource(
      localPath: record!.filePath,
      workTitle: record.title,
      episodeLabel: record.episodeToken,
      sourceKey: record.sourceKey,
      vodId: record.vodId,
      versionId: record.versionId,
    ),
  );
  return OfflinePlaybackOpenResult(
    status: OfflinePlaybackStatus.values.firstWhere(
      (value) => value.name == result.status.name,
      orElse: () => OfflinePlaybackStatus.sourceUnavailable,
    ),
    message: result.message,
    sessionId: result.sessionId,
  );
}

Future<OfflineSourceRefreshResult?> _refreshSource(
  OfflineSourceRefreshRequest request,
) async {
  // 刷新没有 BuildContext：用最近一次主窗口状态。
  final app = _lastApp;
  if (app == null) return null;
  if (request.memberId.isNotEmpty &&
      request.memberId != app.activeViewerId.value) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'needsPermission',
      message: '成员已变化，拒绝按旧身份刷新',
    );
  }
  if (request.subscriptionId.isNotEmpty &&
      request.subscriptionId != 'default' &&
      request.subscriptionId != (app.activeProfileId ?? '')) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'needsPermission',
      message: '订阅范围已变化，拒绝按旧订阅刷新',
    );
  }
  final parts = request.workId.split('|');
  if (parts.length < 2) return null;
  final sourceKey = parts[parts.length - 2];
  final vodId = parts.last;
  SourceBean? site;
  for (final item in app.config?.sites ?? const <SourceBean>[]) {
    if (item.key == sourceKey) {
      site = item;
      break;
    }
  }
  if (site == null) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'sourceUnavailable',
      message: '找不到原站点',
    );
  }
  final token = canonicalEpisodeToken(request.episodeToken);
  final identity = parseFollowEpisodeToken(token);
  if (token.isEmpty || !identity.trusted) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'unsupportedToken',
      message: '剧集身份不可信，拒绝猜测来源地址',
    );
  }
  final detail = await app.sourceService.detail(site, vodId, name: '');
  if (detail == null) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'needsNetwork',
      message: '来源详情不可用',
    );
  }
  if (!app.familyAllowsVod(
    VodItem(id: vodId, name: detail.name, sourceKey: sourceKey),
    surface: 'download',
  )) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'needsPermission',
      message: '当前档案已无权下载/刷新该作品',
    );
  }

  final wantedVersion = (request.versionId ?? '').trim();
  final versionKnown = wantedVersion.isNotEmpty;
  final candidates = <({String flag, Episode episode})>[];
  final versionTags = <String>{};
  for (final flag
      in detail.flags.isEmpty ? detail.episodes.keys.toList() : detail.flags) {
    final episodes = detail.episodeList(flag);
    for (final episode in episodes) {
      final info = normalizeEpisodeInfo(episode.name);
      final matches = identity.dateOrdinal != null
          ? info.dateOrdinal == identity.dateOrdinal
          : identity.isSpecial
          ? info.isSpecial &&
                info.episode == identity.episode &&
                (identity.season == null || info.season == identity.season)
          : !info.isSpecial &&
                info.episode == identity.episode &&
                (identity.season == null || info.season == identity.season);
      if (!matches) continue;
      final tag = detectFollowVersionTag(episode.name) ?? '';
      if (versionKnown) {
        final ok =
            tag == wantedVersion ||
            (wantedVersion == 'standard' && tag.isEmpty);
        if (!ok) continue;
      } else if (tag.isNotEmpty) {
        versionTags.add(tag);
      }
      candidates.add((flag: flag, episode: episode));
    }
  }
  if (candidates.isEmpty) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'sourceChanged',
      message: versionKnown ? '来源中已找不到指定版本' : '来源中已找不到原剧集',
    );
  }
  if (!versionKnown && versionTags.length > 1) {
    return OfflineSourceRefreshResult(
      url: '',
      failureCode: 'needsChoice',
      message: '来源中存在多个剪辑版本，无法确认原资源',
    );
  }

  for (final candidate in candidates) {
    if (request.memberId.isNotEmpty &&
        app.activeViewerId.value != request.memberId) {
      return OfflineSourceRefreshResult(
        url: '',
        failureCode: 'needsPermission',
        message: '解析期间成员已变化，已取消',
      );
    }
    final play = await app.sourceService.resolvePlay(
      site: site,
      config: app.config ?? const SiteConfig(),
      flag: candidate.flag,
      rawUrl: candidate.episode.url,
    );
    if (!play.playable) continue;
    if (request.memberId.isNotEmpty &&
        app.activeViewerId.value != request.memberId) {
      return OfflineSourceRefreshResult(
        url: '',
        failureCode: 'needsPermission',
        message: '解析期间成员已变化，已取消',
      );
    }
    return OfflineSourceRefreshResult(
      url: play.url,
      headers: play.headers,
      provider: site.key,
      workId: request.workId,
      episodeToken: token,
      versionId: request.versionId,
    );
  }
  return OfflineSourceRefreshResult(
    url: '',
    failureCode: 'sourceChanged',
    message: '来源中已找不到可播放的同一集',
  );
}

AppState? _lastApp;

/// 主窗口启动后登记，供无 context 的来源刷新使用。
void bindOfflineDownloadApp(AppState app) {
  _lastApp = app;
}
