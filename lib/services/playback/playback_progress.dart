// MISA-05-02 A3：按精确身份查询续播位置。
//
// 只使用成员 + 范围 + 稳定作品/集/版本；歧义、完播、时长不匹配时给出明确
// 结果，绝不把未知起点静默当成 0，也不跨订阅/跨成员借用进度。
import '../../models/viewer_identity.dart';
import '../local_store.dart';
import '../player/episode_target.dart';
import '../player/player_assistant_prefs.dart';

class PlaybackProgressQuery {
  const PlaybackProgressQuery({
    required this.memberId,
    required this.scopeKind,
    required this.workId,
    required this.episodeToken,
    this.subscriptionId = '',
    this.mediaScopeId = '',
    this.versionId,
    this.expectedDurationMs,
    this.allowRecord = true,
  });

  final String memberId;
  final String scopeKind;
  final String subscriptionId;
  final String mediaScopeId;
  final String workId;
  final String episodeToken;
  final String? versionId;
  final int? expectedDurationMs;
  final bool allowRecord;
}

class PlaybackProgressResult {
  const PlaybackProgressResult({
    required this.allowed,
    required this.positionMs,
    this.durationMs = 0,
    this.updatedAtMs = 0,
    this.needsChoice = false,
    this.restartFromStart = false,
    this.reason = '',
    this.workKey = '',
    this.token = '',
  });

  final bool allowed;
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;
  final bool needsChoice;
  final bool restartFromStart;
  final String reason;
  final String workKey;
  final String token;

  bool get hasSavedPosition => positionMs > 0;
}

String playbackProgressWorkKey({
  required String scopeKind,
  required String subscriptionId,
  required String workId,
}) {
  if (scopeKind == 'subscription') {
    final parts = workId.split('|');
    if (parts.length < 2) return '';
    final sourceKey = parts[parts.length - 2];
    final vodId = parts.last;
    final profile = subscriptionId.trim().isEmpty ? 'default' : subscriptionId;
    return playbackWorkKey(
      subscriptionKey: profile,
      sourceKey: sourceKey,
      vodId: vodId,
    );
  }
  return workId.trim();
}

({String key, String workKey, String token, String version})
playbackProgressKey({required PlaybackProgressQuery query}) {
  final workKey = playbackProgressWorkKey(
    scopeKind: query.scopeKind,
    subscriptionId: query.subscriptionId,
    workId: query.workId,
  );
  final token = canonicalEpisodeToken(query.episodeToken);
  final version = normalizedEpisodeVersionId(query.versionId);
  return (
    key: workKey.isEmpty || token.isEmpty ? '' : '$workKey|$token|v$version',
    workKey: workKey,
    token: token,
    version: version,
  );
}

PlaybackProgressResult lookupPlaybackProgress(
  LocalStore store,
  PlaybackProgressQuery query,
) {
  if (!query.allowRecord) {
    return const PlaybackProgressResult(
      allowed: true,
      positionMs: 0,
      reason: 'incognito',
    );
  }
  final member = query.memberId.trim();
  if (member.isEmpty) {
    return const PlaybackProgressResult(
      allowed: false,
      positionMs: 0,
      reason: 'missingMember',
    );
  }
  final identity = playbackProgressKey(query: query);
  if (identity.key.isEmpty) {
    return PlaybackProgressResult(
      allowed: false,
      positionMs: 0,
      reason: 'invalidIdentity',
      workKey: identity.workKey,
      token: identity.token,
    );
  }
  final records = EpisodeWatchStateStore(
    store,
    viewerId: ViewerId(member),
  ).load();
  var record = records[identity.key];
  // 兼容上一版本的电影单集 token `S-E0`：本轮统一为 `S-E1`，旧进度仍可续播。
  if (record == null && identity.token == 'S-E1') {
    record = records['${identity.workKey}|S-E0|v${identity.version}'];
  }
  if (record == null) {
    return PlaybackProgressResult(
      allowed: true,
      positionMs: 0,
      reason: 'noSavedProgress',
      workKey: identity.workKey,
      token: identity.token,
    );
  }
  if (record.status == EpisodeWatchStatus.watched) {
    return PlaybackProgressResult(
      allowed: true,
      positionMs: 0,
      durationMs: record.durationMs,
      updatedAtMs: record.updatedAtMs,
      restartFromStart: true,
      reason: 'watched',
      workKey: identity.workKey,
      token: identity.token,
    );
  }
  final expected = query.expectedDurationMs ?? 0;
  final saved = record.durationMs;
  if (expected > 0 && saved > 0) {
    final diff = (expected - saved).abs();
    final tolerance = expected ~/ 20; // 5%
    if (diff > (tolerance < 5000 ? 5000 : tolerance)) {
      return PlaybackProgressResult(
        allowed: true,
        positionMs: 0,
        durationMs: saved,
        updatedAtMs: record.updatedAtMs,
        needsChoice: true,
        restartFromStart: true,
        reason: 'durationMismatch',
        workKey: identity.workKey,
        token: identity.token,
      );
    }
  }
  final position = record.positionMs;
  if (position <= 0 || (saved > 0 && position >= saved - 3000)) {
    return PlaybackProgressResult(
      allowed: true,
      positionMs: 0,
      durationMs: saved,
      updatedAtMs: record.updatedAtMs,
      restartFromStart: true,
      reason: 'nearEnd',
      workKey: identity.workKey,
      token: identity.token,
    );
  }
  return PlaybackProgressResult(
    allowed: true,
    positionMs: position,
    durationMs: saved,
    updatedAtMs: record.updatedAtMs,
    reason: 'resume',
    workKey: identity.workKey,
    token: identity.token,
  );
}
