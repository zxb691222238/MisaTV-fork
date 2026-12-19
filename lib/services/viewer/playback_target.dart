// 播放目标的稳定身份推导：由播放器/历史实际参数生成成员进度目标，
// 供主窗口与子窗口、真实播放器与存储共用同一套校验键。
import '../../models/site_config.dart';
import '../../models/vod.dart';
import '../../models/viewer_identity.dart';
import '../matching/episode_normalizer.dart';

MediaTarget buildPlaybackTarget({
  required VodDetail detail,
  SourceBean? site,
  required String flag,
  required int episodeIndex,
  required String episodeName,
  String? profileId,
  int totalEpisodes = 0,
}) {
  final info = normalizeEpisodeInfo(episodeName);
  EpisodeIdentity episode;
  if (info.isSpecial) {
    episode = EpisodeIdentity.special(
      number: info.episode ?? 0,
      season: info.season,
    );
  } else if (info.dateOrdinal != null) {
    episode = EpisodeIdentity.date(
      dateOrdinal: info.dateOrdinal!,
      season: info.season,
    );
  } else if (info.episode != null) {
    episode = EpisodeIdentity.regular(
      season: info.season,
      episode: info.episode!,
    );
  } else if (totalEpisodes <= 1) {
    episode = const EpisodeIdentity.movie();
  } else {
    episode = EpisodeIdentity.regular(season: null, episode: episodeIndex + 1);
  }
  final sourceKey = site?.key ?? detail.sourceKey;
  return MediaTarget(
    source: SourceRef(
      profileId: profileId == null || profileId.isEmpty
          ? null
          : ConfigProfileId(profileId),
      siteKey: sourceKey,
      vodId: detail.id,
      sourceType: site != null && site.isCms
          ? SourceType.cms
          : SourceType.unknown,
    ),
    episode: episode,
  );
}
