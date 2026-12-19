// 06C Jellyfin 续播：本地历史、远端进度与“本次播放”结束归属的纯逻辑。
//
// 边界：
// - 只读 A 写入的历史键 `media:<serverId>|<itemId>`，不写 A 的历史；
// - 续播冲突、远端已看或时间未知时返回 choose，由界面让用户选择；
// - 播放结束只认本次开始之后写入的条目，绝不把旧历史当作本次观看结束；
// - 切集后按实际 itemId 归属，不沿用最初选中的条目。

import '../../models/user_data.dart';
import 'media_server_service.dart';
import 'media_server_sync_service.dart';

/// 单个服务器条目在本机历史里的进度快照。
class MediaServerLocalProgress {
  const MediaServerLocalProgress({
    required this.itemId,
    required this.positionMs,
    required this.durationMs,
    required this.played,
    required this.updatedAtMs,
  });

  final String itemId;
  final int positionMs;
  final int durationMs;
  final bool played;
  final int updatedAtMs;

  bool get hasProgress => positionMs > 0;
}

String mediaServerHistoryKey(String serverId, String itemId) =>
    'media:$serverId|$itemId';

/// 读取指定服务器条目的本机历史；没有则返回 null。
MediaServerLocalProgress? localProgressOf(
  List<HistoryItem> history, {
  required String serverId,
  required String itemId,
}) {
  final key = mediaServerHistoryKey(serverId, itemId);
  for (final item in history) {
    if (item.key != key) continue;
    if (item.durationMs <= 0) return null;
    return MediaServerLocalProgress(
      itemId: itemId,
      positionMs: item.positionMs,
      durationMs: item.durationMs,
      played: item.positionMs >= item.durationMs * 0.95,
      updatedAtMs: item.updatedAt,
    );
  }
  return null;
}

enum MediaServerResumeAction { useLocal, useRemote, fromStart, choose }

class MediaServerResumePlan {
  const MediaServerResumePlan({
    required this.action,
    required this.positionMs,
    this.local,
    this.remote,
    this.reason = '',
  });

  final MediaServerResumeAction action;
  final int positionMs;
  final MediaServerLocalProgress? local;
  final MediaServerRemoteProgress? remote;
  final String reason;

  bool get needsChoice => action == MediaServerResumeAction.choose;
}

/// 把同步比较结果落实为起播位置；冲突/未知/远端已看都要求用户选择。
MediaServerResumePlan planMediaServerResume({
  required MediaServerSyncDecision decision,
  required MediaServerLocalProgress? local,
}) {
  final remote = decision.remote;
  final localPosition = local?.positionMs ?? 0;
  switch (decision.action) {
    case MediaServerSyncAction.none:
      if (local != null && local.hasProgress && !local.played) {
        return MediaServerResumePlan(
          action: MediaServerResumeAction.useLocal,
          positionMs: localPosition,
          local: local,
          remote: remote,
          reason: decision.reason,
        );
      }
      return MediaServerResumePlan(
        action: MediaServerResumeAction.fromStart,
        positionMs: 0,
        local: local,
        remote: remote,
        reason: decision.reason,
      );
    case MediaServerSyncAction.push:
      if (local != null && local.hasProgress && !local.played) {
        return MediaServerResumePlan(
          action: MediaServerResumeAction.useLocal,
          positionMs: localPosition,
          local: local,
          remote: remote,
          reason: decision.reason,
        );
      }
      return MediaServerResumePlan(
        action: MediaServerResumeAction.fromStart,
        positionMs: 0,
        local: local,
        remote: remote,
        reason: decision.reason,
      );
    case MediaServerSyncAction.pull:
      if (remote == null) {
        return MediaServerResumePlan(
          action: MediaServerResumeAction.fromStart,
          positionMs: 0,
          local: local,
          reason: '远端没有可用进度',
        );
      }
      if (remote.played) {
        return MediaServerResumePlan(
          action: MediaServerResumeAction.choose,
          positionMs: localPosition > 0 ? localPosition : 0,
          local: local,
          remote: remote,
          reason: '远端已看完，请选择从头播放还是使用本地进度',
        );
      }
      if (remote.positionMs <= 0) {
        return MediaServerResumePlan(
          action: MediaServerResumeAction.fromStart,
          positionMs: 0,
          local: local,
          remote: remote,
          reason: '远端进度为 0',
        );
      }
      return MediaServerResumePlan(
        action: MediaServerResumeAction.useRemote,
        positionMs: remote.positionMs,
        local: local,
        remote: remote,
        reason: decision.reason,
      );
    case MediaServerSyncAction.choose:
      return MediaServerResumePlan(
        action: MediaServerResumeAction.choose,
        positionMs: localPosition > 0 ? localPosition : 0,
        local: local,
        remote: remote,
        reason: decision.reason,
      );
  }
}

/// 本次播放结束后的归属结果。
class MediaServerPlaybackOutcome {
  const MediaServerPlaybackOutcome({
    required this.itemId,
    required this.positionMs,
    required this.durationMs,
    required this.played,
    required this.updatedAtMs,
  });

  final String itemId;
  final int positionMs;
  final int durationMs;
  final bool played;
  final int updatedAtMs;
}

/// 找出本次播放开始之后写入、且属于本次可选条目的最新历史。
///
/// 旧历史（开始前写入）返回 null：页面返回不等于用户已经看完。
MediaServerPlaybackOutcome? resolveMediaServerPlaybackOutcome({
  required List<HistoryItem> history,
  required String serverId,
  required Set<String> itemIds,
  required int startedAtMs,
  Map<String, String> episodeLabels = const {},
  String? currentItemId,
}) {
  if (itemIds.isEmpty) return null;
  final prefix = 'media:$serverId|';
  MediaServerPlaybackOutcome? best;
  for (final item in history) {
    if (!item.key.startsWith(prefix)) continue;
    final itemId = item.key.substring(prefix.length);
    if (!itemIds.contains(itemId)) continue;
    // 播放器已切到明确的当前集时，只回写这一集；避免快速 16→17→18 时
    // 旧集刚写入的历史被当成当前观看结果。
    if (currentItemId != null &&
        currentItemId.isNotEmpty &&
        itemId != currentItemId) {
      continue;
    }
    if (item.updatedAt <= startedAtMs) continue;
    if (item.durationMs <= 0) continue;
    // 播放器切集后若历史键仍是旧条目，本集名称会与条目不符；宁可不回写，
    // 也不把另一集的进度记到最初选中的条目上。
    final expectedLabel = episodeLabels[itemId];
    if (expectedLabel != null &&
        expectedLabel.isNotEmpty &&
        item.episodeName.isNotEmpty &&
        item.episodeName != expectedLabel) {
      continue;
    }
    if (best != null && item.updatedAt < best.updatedAtMs) continue;
    best = MediaServerPlaybackOutcome(
      itemId: itemId,
      positionMs: item.positionMs,
      durationMs: item.durationMs,
      played: item.positionMs >= item.durationMs * 0.95,
      updatedAtMs: item.updatedAt,
    );
  }
  return best;
}
