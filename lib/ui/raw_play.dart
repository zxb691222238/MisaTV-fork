import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../models/site_config.dart';
import '../models/vod.dart';
import '../services/player/media_server_item_identity.dart';
import 'open_player.dart';
import 'pages/player_page.dart';

/// 用内置播放器打开一组「外来直链」（WebDAV 目录里的文件 / 磁力流等）。
///
/// 这些地址不属于任何订阅源，所以造一个最小会话：剧名 = 列表标题，
/// 线路 = 目录（或磁力）名，每一集就是一条直链；播放/换集仍走既有播放器与历史记录。
Future<void> openRawPlayback(
  BuildContext context, {
  required String title,
  required String subtitle,
  required List<Episode> episodes,
  int initialIndex = 0,
  String sourceKey = 'local',
  String flag = '本机',
  Map<String, String> headers = const {},
  int startPositionMs = 0,
  bool forceEmbedded = false,
  PlayerPlaybackSignalCallback? onPlaybackState,
}) async {
  if (episodes.isEmpty) return;
  final index = initialIndex.clamp(0, episodes.length - 1);
  // 需要可观察回执（手机推送）时必须内嵌，独立窗口跨隔离无法回调真实起播。
  final observable = onPlaybackState != null;
  if (observable) {
    onPlaybackState(PlayerPlaybackSignal.received, '已进入播放器');
  }
  // 媒体库服务器（sourceKey = `media:<serverId>`）：历史与进度必须落在
  // 服务器条目的真实 id 上，否则播放结束无法按条目写回进度。条目 id 取自
  // 播放地址 `/Videos/<itemId>/stream`；解析失败时退回旧的直链临时会话。
  final serverItemId = sourceKey.startsWith('media:')
      ? mediaServerItemIdFromUrl(episodes[index].url)
      : '';
  final persistent = serverItemId.isNotEmpty;
  final detail = VodDetail(
    id: persistent ? serverItemId : title,
    name: title,
    flags: [flag],
    episodes: {flag: episodes},
    sourceKey: sourceKey,
  );
  final site = SourceBean(key: sourceKey, name: subtitle, type: 0, api: '');
  final app = AppScope.of(context);
  await openVodPlayer(
    context,
    app,
    PlayerSession(
      detail: detail,
      site: site,
      flag: flag,
      episodeIndex: index,
      episodes: episodes,
      initialPlay: PlayResult(url: episodes[index].url, headers: headers),
      startPositionMs: startPositionMs,
      ephemeral: !persistent,
      onPlaybackState: onPlaybackState,
    ),
    forceEmbedded: forceEmbedded || observable,
  );
}
