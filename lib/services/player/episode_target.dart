// 明确目标集解析：追剧卡片 / 通知点击共用。
//
// 只按「精确名称」或「可信季+集号」定位；特别篇、未知集号、跨季同名不能
// 退回数组下标，避免线路顺序变化或特别篇导致错播。
import '../../models/vod.dart';
import '../download/download_identity.dart' as download_identity;
import '../matching/episode_normalizer.dart';

/// 统一剧集 token：有季号 `S1E17`，无季号 `S-E17`，特别篇 `SP1:2`，
/// 日期 `D20261218`；未知返回空串，绝不用数组下标。
///
/// 归一化规则与下载任务共用 B 的 [download_identity.canonicalEpisodeToken]，
/// 避免续播与下载对同一集算出不同身份；不可信输入仍返回空串。
String canonicalEpisodeToken(String rawToken) {
  final value = rawToken.trim();
  if (!download_identity.isTrustedEpisodeToken(value)) return '';
  return download_identity.canonicalEpisodeToken(value);
}

/// 从剧集显示名生成统一 token；单部电影/正片使用 B 的 `kMovieEpisodeToken`
/// （`S-E1`）作为稳定身份，下载与续播不再各用一套电影 token。
String canonicalEpisodeTokenForName(
  String name,
  int index, {
  bool singleVideo = false,
}) {
  final info = normalizeEpisodeInfo(name);
  if (info.dateOrdinal != null) return 'D${info.dateOrdinal}';
  if (info.isSpecial) {
    return 'SP${info.episode ?? 0}:${info.season ?? '-'}';
  }
  if (info.episode != null) {
    return 'S${info.season?.toString() ?? '-'}E${info.episode}';
  }
  final trimmed = name.trim();
  if (singleVideo || trimmed.isEmpty || trimmed == '正片') {
    return download_identity.kMovieEpisodeToken;
  }
  return '';
}

int? resolveEpisodeIndexForTarget({
  required List<Episode> episodes,
  String? name,
  int? number,
}) {
  final wantedName = (name ?? '').trim();
  if (wantedName.isEmpty && number == null) return null;
  if (wantedName.isNotEmpty) {
    for (var i = 0; i < episodes.length; i++) {
      if (episodes[i].name.trim() == wantedName) return i;
    }
    final wanted = normalizeEpisodeInfo(wantedName);
    if (wanted.episode != null) {
      for (var i = 0; i < episodes.length; i++) {
        final info = normalizeEpisodeInfo(episodes[i].name);
        if (info.episode == wanted.episode && info.season == wanted.season) {
          return i;
        }
      }
    }
  }
  if (number != null) {
    for (var i = 0; i < episodes.length; i++) {
      final info = normalizeEpisodeInfo(episodes[i].name);
      if (info.episode == number) return i;
    }
  }
  return null;
}
