/// 下载任务的稳定身份、旧记录迁移与可见性规则（纯 Dart，可单测）。
///
/// 规则：
/// - 影片身份不能用文件路径、标题、临时 URL 或显示顺序充当；
/// - 订阅作品身份为 `sourceKey|vodId`，剧集用可信 token（`S-E17` / `S2-E1` /
///   `SP1:-` / `D20261218`），禁止 `IDX` 下标；
/// - 旧记录可读、重复迁移不复制任务、不删文件；
/// - 无可靠归属的旧任务单独归类，绝不直接分配给当前成员（尤其是儿童）。
library;

import '../../models/video_download.dart';
import '../../models/video_download_record.dart';
import '../follow_center/follow_catalog.dart' show parseFollowEpisodeToken;

/// 旧版本 B 侧记录的季号带横线形式（如 `S2-E1`）；新格式统一为 `S2E1`，
/// 无季号统一为 `S-E17`，迁移时幂等改写。
final RegExp _legacySeasonHyphenToken = RegExp(r'^S(\d+)-E(\d+)$');

/// 是否是可信剧集 token（复用追剧与 02 的统一解析；拒绝数组下标/未知身份）。
///
/// 覆盖：`S1E17` / `S-E17`（无季号）/ 旧记录 `S2-E1` / `SP1:2` / `SP1:-` /
/// `D20261218`。单部电影由宿主映射为单集可信 token（如 `S-E1`），不使用
/// `IDX` 下标或标题。
bool isTrustedEpisodeToken(String token) {
  final value = token.trim();
  if (value.isEmpty || value.startsWith('IDX')) return false;
  if (parseFollowEpisodeToken(value).trusted) return true;
  return _legacySeasonHyphenToken.hasMatch(value);
}

/// 规范化可信剧集 token；无法识别时原样返回。
String canonicalEpisodeToken(String raw) {
  final value = raw.trim();
  final legacy = _legacySeasonHyphenToken.firstMatch(value);
  if (legacy != null) {
    return 'S${legacy.group(1)}E${legacy.group(2)}';
  }
  final parsed = parseFollowEpisodeToken(value);
  if (!parsed.trusted) return value;
  if (parsed.isSpecial) {
    final season = parsed.season;
    final episode = parsed.episode ?? 0;
    return season == null ? 'SP$episode:-' : 'SP$episode:$season';
  }
  if (parsed.dateOrdinal != null) return 'D${parsed.dateOrdinal}';
  final episode = parsed.episode;
  if (episode == null) return value;
  final season = parsed.season;
  return season == null ? 'S-E$episode' : 'S${season}E$episode';
}

/// 单部电影/单片作品使用的规范可信 token（宿主在无集号时使用）。
const String kMovieEpisodeToken = 'S-E1';

/// 新下载任务必须携带的稳定身份。
class DownloadRequestIdentity {
  const DownloadRequestIdentity({
    required this.memberId,
    required this.scopeKind,
    required this.workId,
    required this.episodeToken,
    this.subscriptionId = '',
    this.mediaScopeId = '',
    this.versionId,
    this.sourceKey = '',
    this.vodId = '',
    this.provider = '',
  });

  /// 发起成员（不能由当前活动成员隐式替代）。
  final String memberId;

  /// `subscription` | `mediaLibrary` | `mediaServer`。
  final String scopeKind;
  final String subscriptionId;
  final String mediaScopeId;

  /// 稳定作品身份：订阅 `sourceKey|vodId`；媒体库/服务器为各自稳定 id。
  final String workId;

  /// 可信剧集 token。
  final String episodeToken;

  /// 剪辑/版本；未知为 null。
  final String? versionId;
  final String sourceKey;
  final String vodId;
  final String provider;

  /// 校验身份完整性；返回 null 表示合法，否则返回中文原因。
  String? validate() {
    if (memberId.trim().isEmpty) return '缺少发起成员';
    if (scopeKind != 'subscription' &&
        scopeKind != 'mediaLibrary' &&
        scopeKind != 'mediaServer') {
      return '来源范围不合法';
    }
    if (scopeKind == 'subscription' && subscriptionId.trim().isEmpty) {
      return '订阅任务缺少订阅标识';
    }
    if ((scopeKind == 'mediaLibrary' || scopeKind == 'mediaServer') &&
        mediaScopeId.trim().isEmpty) {
      return '媒体库/服务器任务缺少范围标识';
    }
    final work = workId.trim();
    if (work.isEmpty) return '缺少稳定作品身份';
    if (scopeKind == 'subscription' && !work.contains('|')) {
      return '订阅作品身份应为 sourceKey|vodId';
    }
    if (!isTrustedEpisodeToken(episodeToken)) {
      return '剧集身份不可信（不能使用下标或标题）';
    }
    return null;
  }
}

/// 旧记录迁移结果。
class DownloadMigrationResult {
  const DownloadMigrationResult({
    required this.records,
    required this.migratedCount,
    required this.unownedCount,
    required this.changed,
    this.tokenMigratedCount = 0,
  });

  final List<VideoDownloadRecord> records;

  /// 本次被补齐为 schemaVersion 2 的记录数（重复迁移为 0）。
  final int migratedCount;

  /// 本次被规范化剧集 token 的记录数（重复迁移为 0）。
  final int tokenMigratedCount;

  /// 无可靠归属的旧任务数。
  final int unownedCount;

  final bool changed;
}

/// 把旧格式下载记录补齐到当前格式。
///
/// 幂等：已经是 schemaVersion >= 2 的记录不再改动；不修改 id、不新增/删除
/// 记录、不触碰任何文件；旧任务的 url/sourceUrl/headers 原样保留
/// （[VideoDownloadRecord.persistSource] = true），保证旧任务仍可续传。
DownloadMigrationResult migrateLegacyDownloadRecords(
  List<VideoDownloadRecord> input,
) {
  var migrated = 0;
  var tokenMigrated = 0;
  final out = <VideoDownloadRecord>[];
  for (final record in input) {
    final rawToken = record.episodeToken.trim();
    if (rawToken.isNotEmpty && isTrustedEpisodeToken(rawToken)) {
      final canonical = canonicalEpisodeToken(rawToken);
      if (canonical.isNotEmpty && canonical != record.episodeToken) {
        record.episodeToken = canonical;
        tokenMigrated++;
      }
    }
    if (record.schemaVersion >= 2) {
      out.add(record);
      continue;
    }
    record.schemaVersion = 2;
    if (record.memberId.trim().isEmpty) {
      record.ownership = DownloadOwnership.legacyUnowned;
    } else if (record.ownership == DownloadOwnership.legacyUnowned) {
      record.ownership = DownloadOwnership.member;
    }
    if (record.resourceKind == DownloadResourceKind.legacyUnknown) {
      // 旧任务类别未知：保持保守，不参与自动清理或配额淘汰。
      record.retained = false;
    }
    record.persistSource = true;
    migrated++;
    out.add(record);
  }
  final unowned = out
      .where((r) => r.ownership == DownloadOwnership.legacyUnowned)
      .length;
  return DownloadMigrationResult(
    records: out,
    migratedCount: migrated,
    unownedCount: unowned,
    tokenMigratedCount: tokenMigrated,
    changed: migrated > 0 || tokenMigrated > 0,
  );
}

/// 当前成员可见的下载记录：
/// - 只显示归属当前成员的记录；
/// - 无归属旧任务单独返回，只有非儿童且明确允许认领时才可见；
/// - 儿童永远看不到未归属旧任务或其他成员的任务。
class DownloadVisibility {
  const DownloadVisibility({required this.owned, required this.legacyUnowned});

  final List<VideoDownloadRecord> owned;
  final List<VideoDownloadRecord> legacyUnowned;
}

DownloadVisibility visibleDownloadRecords(
  List<VideoDownloadRecord> records, {
  required String memberId,
  required bool isChild,
  bool allowUnowned = false,
}) {
  final owned = <VideoDownloadRecord>[];
  final unowned = <VideoDownloadRecord>[];
  for (final record in records) {
    if (record.ownership == DownloadOwnership.member &&
        record.memberId == memberId) {
      owned.add(record);
    } else if (record.ownership == DownloadOwnership.legacyUnowned) {
      if (!isChild && allowUnowned) unowned.add(record);
    }
  }
  return DownloadVisibility(owned: owned, legacyUnowned: unowned);
}

/// 校验「当前活动成员是否仍是任务发起成员」。异步完成时也必须复核。
bool recordVisibleToMember(
  VideoDownloadRecord record, {
  required String activeMemberId,
  required bool isChild,
  bool allowUnowned = false,
}) {
  if (record.ownership == DownloadOwnership.member) {
    return record.memberId == activeMemberId;
  }
  return !isChild && allowUnowned;
}
