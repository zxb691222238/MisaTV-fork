// MISA-05-02 A4：边播缓存转离线副本时，页面需要的稳定下载身份。
//
// 缓存条目的 key 是 URL 摘要，没有订阅上下文；这里用 `cache|<key>` 作为
// 稳定作品身份、`kMovieEpisodeToken` 作为单集身份，保证转换结果只归属
// 当前成员且能被后续离线播放/校验复用。
import '../download/download_identity.dart';
import '../relay/stream_cache_io.dart';

DownloadRequestIdentity cacheEntryDownloadIdentity({
  required String memberId,
  required String subscriptionId,
  required String cacheKey,
}) {
  final key = cacheKey.trim();
  final profile = subscriptionId.trim().isEmpty
      ? 'default'
      : subscriptionId.trim();
  return DownloadRequestIdentity(
    memberId: memberId,
    scopeKind: 'subscription',
    subscriptionId: profile,
    workId: 'cache|$key',
    episodeToken: kMovieEpisodeToken,
    sourceKey: 'cache',
    vodId: key,
    provider: 'cache',
  );
}

String cacheEntryDownloadTitle(StreamCacheEntryInfo entry) {
  final key = entry.key;
  final short = key.length >= 8 ? key.substring(0, 8) : key;
  return '缓存-$short';
}
