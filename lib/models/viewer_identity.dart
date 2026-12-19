// 01C-1 独立成员身份与来源/剧集模型（纯 Dart，尚未接入启动、存储或同步路径）。
//
// 设计边界：
// - 成员 ID 与订阅档案 ID 是不同类型，即使文本相同也不会互相替代；
// - 来源引用必须带订阅上下文；旧记录缺上下文时保持未知，不套用当前订阅；
// - 剧集只接受显式季/集/特别篇/版本字段，不从标题、顺序或播放位置推断。
import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 受控进程内映射：把已脱敏的安全引用还原为当前进程已知的原始来源引用。
///
/// 原始定位信息（站点/vodId/旧 key）只留在内存对象的受控字段里；序列化、
/// 队列、同步包、审计与日志只输出哈希安全引用，不含地址、令牌或本地路径。
final Map<String, SourceRef> _safeSourceRegistry = <String, SourceRef>{};

String _registerSourceRef(SourceRef ref) {
  final id = ref.safeRef;
  if (_safeSourceRegistry.length >= 4096) {
    _safeSourceRegistry.remove(_safeSourceRegistry.keys.first);
  }
  _safeSourceRegistry[id] = ref;
  return id;
}

String _safeDigest(String input, {String prefix = 'ref'}) {
  final digest = sha256.convert(utf8.encode(input)).toString();
  return '$prefix-${digest.substring(0, 32)}';
}

/// 会话/幂等标识安全引用表（仅受控进程内可还原原始值）。
final Map<String, String> _safeIdRegistry = <String, String>{};

bool _isSafeIdRef(String prefix, String value) {
  final pattern = RegExp('^$prefix-[0-9a-f]{32}\$');
  return pattern.hasMatch(value);
}

/// 把会话/幂等标识注册为安全匿名引用，序列化文本不含原始值。
///
/// 已是安全引用的值（包括跨进程解出的不透明引用）原样返回，避免二次摘要漂移。
String registerSafeId(String prefix, String raw) {
  if (raw.isEmpty) return raw;
  if (_isSafeIdRef(prefix, raw)) return raw;
  final ref = _safeDigest(raw, prefix: prefix);
  if (_safeIdRegistry.length >= 8192) {
    _safeIdRegistry.remove(_safeIdRegistry.keys.first);
  }
  _safeIdRegistry[ref] = raw;
  return ref;
}

/// 解析安全引用；跨进程未知引用保持为匿名引用本身，不猜测原始值、不二次摘要。
String resolveSafeId(String value) => _safeIdRegistry[value] ?? value;

/// 仅测试用：清空进程内安全引用还原表，模拟新进程空注册表/表淘汰状态。
void debugResetViewerSafeRefRegistries() {
  _safeSourceRegistry.clear();
  _safeIdRegistry.clear();
}

/// 家庭成员标识。与 [ConfigProfileId] 是不同类型，不能互换。
class ViewerId {
  const ViewerId(this.value);

  final String value;

  /// 首次升级默认显示的「默认成员」标识（旧个人数据归属默认成员）。
  static const ViewerId defaultMember = ViewerId('viewer-default');

  bool get isDefaultMember => value == defaultMember.value;

  @override
  bool operator ==(Object other) => other is ViewerId && other.value == value;

  @override
  int get hashCode => Object.hash(ViewerId, value);

  @override
  String toString() => 'ViewerId($value)';
}

/// 订阅档案标识。旧订阅 ID 可以与成员 ID 同文，但类型不同、语义独立。
class ConfigProfileId {
  const ConfigProfileId(this.value);

  final String value;

  @override
  bool operator ==(Object other) =>
      other is ConfigProfileId && other.value == value;

  @override
  int get hashCode => Object.hash(ConfigProfileId, value);

  @override
  String toString() => 'ConfigProfileId($value)';
}

enum ViewerKind { standard, child }

/// 家长限制（设备级为最低要求，成员只能在此基础上收紧）。
class ParentalRestriction {
  const ParentalRestriction({
    this.maxRating = 18,
    this.allowDownloads = true,
    this.allowSearch = true,
  });

  /// 允许的最高分级；数值越小越严格，18 表示不限。
  final int maxRating;
  final bool allowDownloads;
  final bool allowSearch;

  /// 两条限制取更严格的一方（可收紧，不能放宽）。
  ParentalRestriction tighterWith(ParentalRestriction other) =>
      ParentalRestriction(
        maxRating: maxRating < other.maxRating ? maxRating : other.maxRating,
        allowDownloads: allowDownloads && other.allowDownloads,
        allowSearch: allowSearch && other.allowSearch,
      );

  Map<String, dynamic> toJson() => {
    'maxRating': maxRating,
    'allowDownloads': allowDownloads,
    'allowSearch': allowSearch,
  };

  @override
  bool operator ==(Object other) =>
      other is ParentalRestriction &&
      other.maxRating == maxRating &&
      other.allowDownloads == allowDownloads &&
      other.allowSearch == allowSearch;

  @override
  int get hashCode => Object.hash(maxRating, allowDownloads, allowSearch);
}

/// 成员档案。默认成员可改名但不可删除；儿童档案退出或放宽过滤需要家长验证。
class ViewerProfile {
  const ViewerProfile({
    required this.id,
    required this.displayName,
    this.kind = ViewerKind.standard,
    this.memberRestriction = const ParentalRestriction(),
    this.avatarAssetKey = 'avatar_builtin_default',
    this.createdAtMs = 0,
  });

  final ViewerId id;
  final String displayName;
  final ViewerKind kind;

  /// 成员自己选择的限制；与设备最低要求取更严的一方后生效。
  final ParentalRestriction memberRestriction;

  /// 内置头像资源键（首次升级默认成员即带内置头像）。
  final String avatarAssetKey;
  final int createdAtMs;

  bool get isDefaultMember => id.isDefaultMember;

  /// 默认成员不可删除；其他成员可由管理者删除。
  bool get canDelete => !isDefaultMember;

  /// 儿童档案退出或放宽过滤时需要家长验证。
  bool requiresParentalVerification({
    required bool leavingChildProfile,
    required bool relaxingFilter,
  }) => kind == ViewerKind.child && (leavingChildProfile || relaxingFilter);

  /// 设备家长限制是最低要求，成员设置只能在基础上收紧。
  ParentalRestriction effectiveRestriction(ParentalRestriction deviceMinimum) =>
      deviceMinimum.tighterWith(memberRestriction);

  /// 改名保留身份（[id] 不变）。
  ViewerProfile rename(String newName) => ViewerProfile(
    id: id,
    displayName: newName,
    kind: kind,
    memberRestriction: memberRestriction,
    avatarAssetKey: avatarAssetKey,
    createdAtMs: createdAtMs,
  );
}

/// 原始来源类型。未知类型保留为 [unknown]，不猜测。
enum SourceType { cms, drive, local, live, direct, unknown }

/// 原始来源引用：订阅上下文 + 站点 + 原始影片 ID + 来源类型。
///
/// 旧记录可能只带一个 `sourceKey|vodId` 文本 key：转换时 [profileId] 保持
/// `null`（未知），不套用当前订阅；原始文本保留在 [legacyRawKey] 中，
/// 保证含分隔符的旧 key 无损往返。
class SourceRef {
  const SourceRef({
    this.profileId,
    required this.siteKey,
    required this.vodId,
    this.sourceType = SourceType.unknown,
    this.legacyRawKey,
    this.opaqueRef,
  });

  /// 订阅上下文；`null` 表示旧数据未知上下文。
  final ConfigProfileId? profileId;
  final String siteKey;
  final String vodId;
  final SourceType sourceType;

  /// 仅由旧记录转换时保留的原始 key 文本；新记录为 `null`。
  final String? legacyRawKey;

  /// 跨进程只读到的安全引用（原始定位信息不可得）；保持稳定身份但不泄露/猜测原始值。
  final String? opaqueRef;

  bool get hasKnownProfile => profileId != null;

  /// 只拿到不透明安全引用、缺少原始定位映射：界面应提示重新定位，不生成新身份。
  bool get needsRelocation => opaqueRef != null;

  /// 由旧 `sourceKey|vodId` 文本转换。旧应用以第一个 `|` 分隔，
  /// 因此后半段（可能含 `|`、`=`、`%` 等）完整保留在 [vodId]；
  /// 原始文本另外保存在 [legacyRawKey] 中，往返不丢。
  factory SourceRef.fromLegacyKey(
    String rawKey, {
    SourceType sourceType = SourceType.unknown,
  }) {
    final sep = rawKey.indexOf('|');
    final site = sep < 0 ? rawKey : rawKey.substring(0, sep);
    final vod = sep < 0 ? '' : rawKey.substring(sep + 1);
    return SourceRef(
      profileId: null,
      siteKey: site,
      vodId: vod,
      sourceType: sourceType,
      legacyRawKey: rawKey,
    );
  }

  /// 安全匿名引用：只由原始字段的 SHA-256 派生；不透明引用沿用原 ref，绝不二次摘要。
  String get safeRef =>
      opaqueRef ??
      _safeDigest(
        jsonEncode([
          profileId?.value,
          siteKey,
          vodId,
          sourceType.name,
          legacyRawKey,
        ]),
        prefix: 'src',
      );

  /// 结构化安全键：只输出哈希安全引用，绝不输出原始站点/影片 ID/旧 key。
  String encodeKey() {
    if (opaqueRef != null) return 'sref:$opaqueRef';
    return 'sref:${_registerSourceRef(this)}';
  }

  static SourceRef? tryDecodeKey(String raw) {
    if (!raw.startsWith('sref:')) return null;
    final ref = raw.substring(5);
    final known = _safeSourceRegistry[ref];
    if (known != null) return known;
    // 跨进程/未知安全引用：保持原安全引用为不透明来源（needsRelocation=true），
    // 不猜测原始订阅或地址，也不再派生新身份。
    return SourceRef(
      profileId: null,
      siteKey: '',
      vodId: '',
      sourceType: SourceType.unknown,
      opaqueRef: ref,
    );
  }

  /// 安全序列化：只写安全引用与类型；原始定位信息不进入 JSON。
  Map<String, dynamic> toJson() => {
    'ref': opaqueRef ?? _registerSourceRef(this),
    'sourceType': sourceType.name,
  };

  /// 受控本地解析层专用：保留原始定位信息，禁止写入队列/同步包/审计/日志。
  Map<String, dynamic> toControlledLocalJson() => {
    'profileId': profileId?.value,
    'siteKey': siteKey,
    'vodId': vodId,
    'sourceType': sourceType.name,
    if (legacyRawKey != null) 'legacyRawKey': legacyRawKey,
  };

  static SourceRef? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    if (map.containsKey('ref')) {
      final ref = map['ref'];
      if (ref is! String || ref.trim().isEmpty) return null;
      final known = _safeSourceRegistry[ref];
      if (known != null) return known;
      final typeName = map['sourceType'];
      final parsedType = SourceType.values.firstWhere(
        (e) => e.name == typeName,
        orElse: () => SourceType.unknown,
      );
      return SourceRef(
        profileId: null,
        siteKey: '',
        vodId: '',
        sourceType: parsedType,
        opaqueRef: ref,
      );
    }
    return tryFromControlledLocalJson(raw);
  }

  /// 受控本地解析层读取原始格式（旧本地数据兼容）；生产队列/同步路径不调用。
  static SourceRef? tryFromControlledLocalJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final site = map['siteKey'];
    final vod = map['vodId'];
    if (site is! String || vod is! String) return null;
    final profile = map['profileId'];
    final type = map['sourceType'];
    final legacy = map['legacyRawKey'];
    if (profile != null && profile is! String) return null;
    if (legacy != null && legacy is! String) return null;
    final parsedType = SourceType.values.firstWhere(
      (e) => e.name == type,
      orElse: () => SourceType.unknown,
    );
    return SourceRef(
      profileId: profile is String ? ConfigProfileId(profile) : null,
      siteKey: site,
      vodId: vod,
      sourceType: parsedType,
      legacyRawKey: legacy is String ? legacy : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SourceRef &&
      other.profileId == profileId &&
      other.siteKey == siteKey &&
      other.vodId == vodId &&
      other.sourceType == sourceType &&
      other.legacyRawKey == legacyRawKey &&
      other.opaqueRef == opaqueRef;

  @override
  int get hashCode => Object.hash(
    profileId,
    siteKey,
    vodId,
    sourceType,
    legacyRawKey,
    opaqueRef,
  );

  @override
  String toString() => 'SourceRef($safeRef, type=${sourceType.name})';
}

enum EpisodeKind { regular, special, movie, date }

/// 剧集与版本身份。
///
/// 只由显式字段构造：季 S（可为未知 null，绝不默认补齐为第 1 季）、集 E、
/// 特别篇编号（可选显式季）、日期集、版本 ID（如 standard / director-cut）。
/// 标题、列表顺序、播放位置都不会参与推断已看集数或时长。
class EpisodeIdentity {
  const EpisodeIdentity._({
    required this.kind,
    this.seasonNumber,
    this.episodeNumber,
    this.specialNumber,
    this.dateOrdinal,
    this.versionId = 'standard',
  });

  const EpisodeIdentity.regular({
    required int? season,
    required int episode,
    String versionId = 'standard',
  }) : this._(
         kind: EpisodeKind.regular,
         seasonNumber: season,
         episodeNumber: episode,
         versionId: versionId,
       );

  const EpisodeIdentity.special({
    required int number,
    int? season,
    String versionId = 'standard',
  }) : this._(
         kind: EpisodeKind.special,
         seasonNumber: season,
         specialNumber: number,
         versionId: versionId,
       );

  const EpisodeIdentity.movie({String versionId = 'standard'})
    : this._(kind: EpisodeKind.movie, versionId: versionId);

  const EpisodeIdentity.date({
    required String dateOrdinal,
    int? season,
    String versionId = 'standard',
  }) : this._(
         kind: EpisodeKind.date,
         seasonNumber: season,
         dateOrdinal: dateOrdinal,
         versionId: versionId,
       );

  final EpisodeKind kind;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? specialNumber;

  /// 日期集标识（`20240510`）；只用于 [EpisodeKind.date]。
  final String? dateOrdinal;

  /// 剪辑版/版本标识；不同剪辑版即使季集相同也各自独立。
  final String versionId;

  String encodeKey() => jsonEncode([
    'ep',
    kind.name,
    seasonNumber,
    episodeNumber,
    specialNumber,
    versionId,
    dateOrdinal,
  ]);

  static EpisodeIdentity? tryDecodeKey(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List || (decoded.length != 6 && decoded.length != 7)) {
        return null;
      }
      if (decoded[0] != 'ep') return null;
      final kindName = decoded[1];
      final season = decoded[2];
      final episode = decoded[3];
      final special = decoded[4];
      final version = decoded[5];
      final date = decoded.length == 7 ? decoded[6] : null;
      if (kindName is! String || version is! String) return null;
      if (season != null && season is! int) return null;
      if (episode != null && episode is! int) return null;
      if (special != null && special is! int) return null;
      if (date != null && date is! String) return null;
      switch (kindName) {
        case 'regular':
          if (episode is! int || special != null || date != null) {
            return null;
          }
          return EpisodeIdentity.regular(
            season: season,
            episode: episode,
            versionId: version,
          );
        case 'special':
          if (special is! int || episode != null || date != null) {
            return null;
          }
          return EpisodeIdentity.special(
            number: special,
            season: season,
            versionId: version,
          );
        case 'movie':
          if (season != null ||
              episode != null ||
              special != null ||
              date != null) {
            return null;
          }
          return EpisodeIdentity.movie(versionId: version);
        case 'date':
          if (date is! String ||
              date.isEmpty ||
              episode != null ||
              special != null) {
            return null;
          }
          return EpisodeIdentity.date(
            dateOrdinal: date,
            season: season,
            versionId: version,
          );
        default:
          return null;
      }
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'season': seasonNumber,
    'episode': episodeNumber,
    'special': specialNumber,
    if (dateOrdinal != null) 'date': dateOrdinal,
    'version': versionId,
  };

  static EpisodeIdentity? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final kindName = map['kind'];
    if (kindName is! String) return null;
    return tryDecodeKey(
      jsonEncode([
        'ep',
        kindName,
        map['season'],
        map['episode'],
        map['special'],
        map['version'] ?? 'standard',
        map['date'],
      ]),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is EpisodeIdentity &&
      other.kind == kind &&
      other.seasonNumber == seasonNumber &&
      other.episodeNumber == episodeNumber &&
      other.specialNumber == specialNumber &&
      other.dateOrdinal == dateOrdinal &&
      other.versionId == versionId;

  @override
  int get hashCode => Object.hash(
    kind,
    seasonNumber,
    episodeNumber,
    specialNumber,
    dateOrdinal,
    versionId,
  );

  @override
  String toString() {
    switch (kind) {
      case EpisodeKind.regular:
        return 'S${seasonNumber ?? '?'}E$episodeNumber@$versionId';
      case EpisodeKind.special:
        return '${seasonNumber == null ? '' : 'S$seasonNumber '}SP$specialNumber@$versionId';
      case EpisodeKind.movie:
        return 'MOVIE@$versionId';
      case EpisodeKind.date:
        return 'DATE:$dateOrdinal@$versionId';
    }
  }
}

/// 进度/关联的目标：来源 + 剧集（显式身份）。
class MediaTarget {
  const MediaTarget({required this.source, required this.episode});

  final SourceRef source;
  final EpisodeIdentity episode;

  /// 安全目标键：来源只保留哈希安全引用，不含原始地址/令牌/路径。
  String get key => _safeDigest(
    jsonEncode([source.safeRef, episode.encodeKey()]),
    prefix: 'tgt',
  );

  Map<String, dynamic> toJson() => {
    'source': source.toJson(),
    'episode': episode.toJson(),
  };

  static MediaTarget? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final source = SourceRef.tryFromJson(map['source']);
    final episode = EpisodeIdentity.tryFromJson(map['episode']);
    if (source == null || episode == null) return null;
    return MediaTarget(source: source, episode: episode);
  }

  @override
  bool operator ==(Object other) =>
      other is MediaTarget &&
      other.source == source &&
      other.episode == episode;

  @override
  int get hashCode => Object.hash(source, episode);

  @override
  String toString() => 'MediaTarget($source, $episode)';
}

/// 影片关联状态（按成员保存）。
enum AssociationState { candidate, confirmed, rejected, split }

/// 关联证据来源：人工、可信元数据、弱证据。
enum AssociationEvidence { human, trustedMetadata, weakEvidence }

/// 单个成员对某来源与规范影片的关联决定。
///
/// 规则：
/// - 可信元数据只能生成候选，不能直接确认；
/// - 弱证据不自动跳转；
/// - 人工拒绝优先，任何自动建议都不会翻转拒绝状态；
/// - 拆分保留原始目标键，原来源进度仍可按该键定位；
/// - 审计只在本地、模型不包含任何地址字段。
class TitleAssociation {
  const TitleAssociation({
    required this.viewerId,
    required this.canonicalTitleId,
    required this.source,
    required this.episode,
    this.state = AssociationState.candidate,
    this.decidedBy = AssociationEvidence.weakEvidence,
    this.updatedAtMs = 0,
    this.originalTargetKey,
  });

  final ViewerId viewerId;
  final String canonicalTitleId;
  final SourceRef source;
  final EpisodeIdentity episode;
  final AssociationState state;
  final AssociationEvidence decidedBy;
  final int updatedAtMs;

  /// 拆分/关联前的原始进度目标键；拆分后按它还能定位来源进度。
  final String? originalTargetKey;

  String get targetKey => MediaTarget(source: source, episode: episode).key;

  /// 人工显式决定（可覆盖旧决定，包括把人工拒绝改为确认）。
  TitleAssociation humanDecision({required AssociationState next, int? atMs}) =>
      TitleAssociation(
        viewerId: viewerId,
        canonicalTitleId: canonicalTitleId,
        source: source,
        episode: episode,
        state: next,
        decidedBy: AssociationEvidence.human,
        updatedAtMs: atMs ?? updatedAtMs,
        originalTargetKey: next == AssociationState.split
            ? (originalTargetKey ?? targetKey)
            : originalTargetKey,
      );

  /// 自动建议：只允许可信元数据把状态推进到候选；
  /// 人工拒绝永远优先，弱证据不产生跳转，也不自动确认/拆分。
  TitleAssociation applyAutomaticSuggestion({
    required AssociationState suggested,
    required AssociationEvidence evidence,
    int? atMs,
  }) {
    if (evidence == AssociationEvidence.human) {
      throw ArgumentError('自动建议不能使用人工证据');
    }
    if (state == AssociationState.rejected) return this;
    if (state == AssociationState.confirmed ||
        state == AssociationState.split) {
      return this;
    }
    if (evidence == AssociationEvidence.weakEvidence) return this;
    if (suggested != AssociationState.candidate) return this;
    if (state == AssociationState.candidate &&
        decidedBy == AssociationEvidence.trustedMetadata) {
      return this;
    }
    return TitleAssociation(
      viewerId: viewerId,
      canonicalTitleId: canonicalTitleId,
      source: source,
      episode: episode,
      state: AssociationState.candidate,
      decidedBy: AssociationEvidence.trustedMetadata,
      updatedAtMs: atMs ?? updatedAtMs,
      originalTargetKey: originalTargetKey,
    );
  }

  Map<String, dynamic> toJson() => {
    'viewerId': viewerId.value,
    'canonicalTitleId': canonicalTitleId,
    'source': source.toJson(),
    'episode': episode.toJson(),
    'state': state.name,
    'decidedBy': decidedBy.name,
    'updatedAtMs': updatedAtMs,
    if (originalTargetKey != null) 'originalTargetKey': originalTargetKey,
    'localOnly': true,
    'containsAddress': false,
  };

  /// 审计条目只保留安全匿名引用与决定，不含原始来源 ID/地址/令牌。
  Map<String, dynamic> toAuditJson() => {
    'viewerId': viewerId.value,
    'decision': state.name,
    'evidence': decidedBy.name,
    'canonicalTitleId': canonicalTitleId,
    'sourceRef': source.safeRef,
    'episodeKey': episode.encodeKey(),
    'targetRef': targetKey,
    'atMs': updatedAtMs,
    'localOnly': true,
    'containsAddress': false,
  };
}

/// 拆分后若原来源与规范影片都出现新进度且不一致，应提示冲突。
bool splitProgressConflicts({
  required int? sourcePositionMs,
  required int? canonicalPositionMs,
}) =>
    sourcePositionMs != null &&
    canonicalPositionMs != null &&
    sourcePositionMs != canonicalPositionMs;
