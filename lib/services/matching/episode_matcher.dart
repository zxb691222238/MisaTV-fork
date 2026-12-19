// 02B 同片同集识别与续播建议（独立纯匹配器；不接管生产自动换源 / 历史写入）。
//
// 设计边界：
// - 复用 episode_normalizer / title_matching / viewer_identity 的既有模型；
// - 站内 vodId 不是跨站全局 ID；缺外部 ID 时保留未知，同名同年才允许可信；
// - 年份、类型、明确季号、正片/特典、不同日期冲突一律不自动选择；
// - 弱证据、同分歧义、未知版本只交给用户确认；
// - 区间合集、上下篇、累计集号无可靠映射时不自动带入进度；
// - 「可信同集」与「允许带入进度」分开判定，不能用长度比例默认换算；
// - 人工拒绝 / 拆分 / 成员隔离优先；无痕不产生关联建议写入。
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/vod.dart';
import '../../models/viewer_identity.dart';
import 'episode_normalizer.dart';
import 'text_key.dart';
import 'title_matching.dart';

enum MatchDecision { autoSelect, needsConfirmation, noCandidate }

enum MatchReason {
  trustedExternalId,
  trustedNameAndYear,

  /// 同站同作品记录（同一详情条目换线路/集）：作品身份由同一记录保证。
  trustedSameWork,
  weakTitleOnly,
  weakYearMissing,
  titleMismatch,
  yearConflict,
  workIdConflict,
  typeConflict,
  seasonConflict,
  seasonUnknown,
  seasonMappingMissing,
  specialVsRegular,
  episodeNumberMismatch,
  episodeRangeUnsupported,
  episodePartUnsupported,
  episodeMetaMissing,
  dateMismatch,
  dateFormatConflict,
  versionConflict,
  durationMismatch,
  durationShorterThanPosition,
  ambiguousCandidates,
  humanRejected,
  splitAssociation,
  subscriptionContextUnknown,
  siteLocalIdIgnored,
  legacyEpisodeUnknown,
  uniqueEpisode,
  positionCarried,
  restartSuggested,
  incognitoNoPersist,
  workIdentityAmbiguous,
  runtimeTimelineCheckRequired,
  versionUnknown,
  durationUnknown,
  negativePosition,
}

/// 作品级输入（外部 ID 为命名空间 + 值，例如 `tmdb:123`）。
class WorkRef {
  const WorkRef({
    required this.name,
    this.year = '',
    this.type = '',
    this.profileId,
    this.siteKey = '',
    this.vodId = '',
    this.externalIds = const {},
    this.versionId,
    this.sameWork = false,
  });

  final String name;
  final String year;
  final String type;

  /// 订阅档案上下文；null/空表示旧订阅未知，不套用当前订阅。
  final String? profileId;
  final String siteKey;

  /// 站内 ID：只用于同站定位，绝不当作跨站全局 ID。
  final String vodId;
  final Map<String, String> externalIds;
  final String? versionId;

  /// 仅同站同一详情记录内部换线/定位时置真：作品身份确定，但集/季/版本
  /// 仍需独立证据，不消除季号与版本疑点。
  final bool sameWork;
}

/// 单集输入。
class EpisodeRef {
  const EpisodeRef({
    required this.name,
    this.durationMs,
    this.versionId,
    this.formatToken = '',
  });

  final String name;
  final int? durationMs;
  final String? versionId;

  /// 综艺/同日期格式标记（正片、纯享版、加更版等），空表示未标注。
  final String formatToken;
}

class WorkCandidate {
  const WorkCandidate({
    required this.work,
    required this.episodes,
    this.workKey = '',
  });

  final WorkRef work;
  final List<EpisodeRef> episodes;
  final String workKey;
}

/// 成员关联状态账本（只读查询；匹配器不会写入）。
class AssociationBook {
  final Map<String, Map<String, AssociationState>> _states = {};

  void record({
    required String memberKey,
    required String pairKey,
    required AssociationState state,
  }) {
    final bucket = _states.putIfAbsent(memberKey, () => {});
    // 人工拒绝已写入账本后，匹配器只读查询；自动建议不得把拒绝翻成别的状态。
    if (bucket[pairKey] == AssociationState.rejected &&
        state != AssociationState.rejected) {
      return;
    }
    bucket[pairKey] = state;
  }

  AssociationState? stateOf(String memberKey, String pairKey) =>
      _states[memberKey]?[pairKey];

  void clearMember(String memberKey) => _states.remove(memberKey);
}

class EpisodeMatchQuery {
  const EpisodeMatchQuery({
    required this.sourceWork,
    required this.sourceEpisode,
    required this.candidates,
    required this.positionMs,
    this.memberKey = 'default',
    this.incognito = false,
    this.associations,
    this.sourceKey = '',
  });

  final WorkRef sourceWork;
  final EpisodeRef sourceEpisode;
  final List<WorkCandidate> candidates;
  final int positionMs;
  final String memberKey;
  final bool incognito;
  final AssociationBook? associations;
  final String sourceKey;
}

class CandidateMatch {
  const CandidateMatch({
    required this.workIndex,
    required this.episodeIndex,
    this.partialClue = false,
  });

  final int workIndex;
  final int episodeIndex;
  final bool partialClue;

  Map<String, dynamic> toJson() => {
    'workIndex': workIndex,
    'episodeIndex': episodeIndex,
    'partialClue': partialClue,
  };
}

/// 每个候选作品独立保存的判定与拒绝原因（不与其他候选共享信任）。
class CandidateWorkReport {
  const CandidateWorkReport({
    required this.workIndex,
    required this.workTrusted,
    required this.weak,
    required this.rejected,
    required this.humanRejected,
    required this.splitAssociation,
    required this.matchedEpisodeIndices,
    required this.partialClue,
    required this.reasons,
    this.workKey,
    this.lineRefs = const [],
  });

  final int workIndex;
  final bool workTrusted;
  final bool weak;
  final bool rejected;
  final bool humanRejected;
  final bool splitAssociation;
  final List<int> matchedEpisodeIndices;
  final bool partialClue;
  final List<MatchReason> reasons;
  final String? workKey;
  final List<String?> lineRefs;

  Map<String, dynamic> toJson() => {
    'workIndex': workIndex,
    'workTrusted': workTrusted,
    'weak': weak,
    'rejected': rejected,
    'humanRejected': humanRejected,
    'splitAssociation': splitAssociation,
    'matchedEpisodeIndices': matchedEpisodeIndices,
    'partialClue': partialClue,
    'reasons': reasons.map((e) => e.name).toList(),
    if (workKey != null) 'workKey': workKey,
  };
}

class EpisodeMatchResult {
  const EpisodeMatchResult({
    required this.decision,
    required this.workTrusted,
    required this.episodeUnique,
    required this.timelineCompatible,
    required this.trustedSameEpisode,
    required this.allowCarryProgress,
    required this.candidateIndices,
    required this.matches,
    required this.reasons,
    required this.suggestedStartMs,
    required this.restartRecommended,
    this.candidateWorkIndex,
    this.candidateEpisodeIndex,
    this.targetEpisode,
    this.candidateEpisode,
    this.associationProposal,
    this.persistAssociation = false,
    this.candidateReports = const [],
    this.requiresRuntimeTimelineCheck = false,
  });

  final MatchDecision decision;

  /// 作品是否可信（同作品证据充分且无冲突）。
  final bool workTrusted;

  /// 具体集是否唯一（可信作品内唯一命中且无歧义）。
  final bool episodeUnique;

  /// 版本时间轴是否相容（版本标识一致、片长无明显差异）。
  final bool timelineCompatible;

  /// 可信同集：作品可信 + 具体集唯一 + 版本时间轴相容。
  final bool trustedSameEpisode;

  /// 允许带入进度：可信同集 + 目标时长足够容纳当前进度。
  final bool allowCarryProgress;

  /// 候选集下标（去重排序；来自候选作品内的集下标）。
  final List<int> candidateIndices;
  final List<CandidateMatch> matches;
  final List<MatchReason> reasons;
  final int? suggestedStartMs;
  final bool restartRecommended;
  final int? candidateWorkIndex;
  final int? candidateEpisodeIndex;
  final EpisodeIdentity? targetEpisode;
  final EpisodeIdentity? candidateEpisode;

  /// 关联建议（只在非无痕、可信/非拒绝时产出；调用方决定是否落库）。
  final TitleAssociation? associationProposal;
  final bool persistAssociation;

  /// 每个候选作品独立判定结果（含被拒候选自己的原因）。
  final List<CandidateWorkReport> candidateReports;

  /// 自动选择/建议位置后，仍需在选中控制器初始化后校验真实版本/时长再 seek。
  final bool requiresRuntimeTimelineCheck;

  bool get isAuto => decision == MatchDecision.autoSelect;
}

/// 从作品类型文本判断大类；未知保留 unknown，不按单集数量猜。
enum _WorkKind { movie, series, variety, unknown }

_WorkKind _kindOfType(String type) {
  final t = type.toLowerCase();
  if (t.contains('电影') || t.contains('movie') || t.contains('片')) {
    return _WorkKind.movie;
  }
  if (t.contains('综艺') || t.contains('variety') || t.contains('show')) {
    return _WorkKind.variety;
  }
  if (t.contains('剧') ||
      t.contains('series') ||
      t.contains('动漫') ||
      t.contains('动画') ||
      t.contains('番')) {
    return _WorkKind.series;
  }
  return _WorkKind.unknown;
}

String _normalizeTitleKey(String raw) {
  final cleaned = movieSearchTitle(raw);
  final seasonStripped = cleaned
      .replaceAll(RegExp(r'第\s*[0-9零〇一二三四五六七八九十百两兩]+\s*[季部]'), ' ')
      .replaceAll(
        RegExp(
          r'(?:^|[^a-z0-9])s(?:eason)?\s*0*\d{1,2}(?![0-9])',
          caseSensitive: false,
        ),
        ' ',
      );
  return compactTitle(seasonStripped);
}

int? _seasonOfTitle(String title) {
  final cn = RegExp(r'第\s*([0-9零〇一二三四五六七八九十百两兩]+)\s*[季部]').firstMatch(title);
  if (cn != null) return parseChineseNumber(cn.group(1)!);
  final en = RegExp(
    r'(?:^|[^a-z0-9])s(?:eason)?\s*0*(\d{1,2})(?![0-9])',
    caseSensitive: false,
  ).firstMatch(title);
  if (en != null) return int.tryParse(en.group(1)!);
  return null;
}

String _versionOfText(String text) {
  final t = text.toLowerCase();
  if (RegExp(r'导演剪辑|导演版|director[\s._-]*cut|director').hasMatch(t)) {
    return 'director-cut';
  }
  if (RegExp(r'加长版|extended').hasMatch(t)) return 'extended';
  if (RegExp(r'未删减|无删减|uncut').hasMatch(t)) return 'uncut';
  if (RegExp(r'重制|remaster').hasMatch(t)) return 'remaster';
  if (RegExp(r'正片|标准版|standard').hasMatch(t)) return 'standard';
  // 没有剪辑版/标准版证据时保留未知，绝不默认归为 standard。
  return 'unknown';
}

String _formatTokenOf(String name) {
  for (final token in const [
    '纯享版',
    '纯享',
    '加更版',
    '加更',
    '抢先看',
    '会员版',
    '精编版',
    '完整版',
    '正片',
    '花絮',
  ]) {
    if (name.contains(token)) return token;
  }
  return '';
}

final RegExp _partMarker = RegExp(
  r'(?:上篇|下篇|上部|下部|前篇|后篇|[（(【\[][上下][）)】\]]|(?:^|[\s._-])[上下]集|part\s*[12一二]|前編|後編|前编|后编)',
  caseSensitive: false,
);

final RegExp _rangeMarker = RegExp(
  r'(?:合集|连播|合辑|全\s*\d+\s*[集话期]|\d+\s*[-~～至到]\s*\d+\s*[集话期])',
);

Map<String, String> parseExternalIds(String text) {
  final out = <String, String>{};
  final pattern = RegExp(
    r'(tmdb|imdb|douban|tvdb|anilist|bangumi)\s*[:=]\s*([A-Za-z0-9_-]+)',
    caseSensitive: false,
  );
  for (final m in pattern.allMatches(text)) {
    final ns = m.group(1)!.toLowerCase();
    out.putIfAbsent(ns, () => m.group(2)!);
  }
  return out;
}

String _hashIdentity(String prefix, List<Object?> parts) {
  final digest = sha256.convert(utf8.encode(jsonEncode(parts))).toString();
  return '$prefix-${digest.substring(0, 20)}';
}

/// 来源/候选作品的稳定结构化键（含订阅上下文与来源，哈希避免分隔符冲突）。
String workSourceKey(WorkRef work) => _hashIdentity('work', [
  work.profileId,
  work.siteKey,
  work.vodId,
  _normalizeTitleKey(work.name),
  work.year.trim(),
  work.type.trim(),
]);

/// 人工拒绝/拆分按成员、订阅、来源成对生效的结构化键（含分隔符安全）。
String associationPairKey(WorkRef source, WorkRef candidate) =>
    _hashIdentity('assoc', [workSourceKey(source), workSourceKey(candidate)]);

class _EpisodeParsed {
  _EpisodeParsed({
    required this.raw,
    required this.info,
    required this.season,
    required this.episode,
    required this.range,
    required this.part,
    required this.version,
    required this.format,
    required this.titleKey,
  });

  final String raw;
  final EpisodeInfo info;
  final int? season;
  final int? episode;
  final bool range;
  final bool part;
  final String version;
  final String format;
  final String titleKey;

  bool get isSpecial => info.isSpecial;
  bool get isDate => info.dateOrdinal != null;
  bool get hasEpisode => episode != null;
  bool get isMovieLike => !isSpecial && !isDate && episode == null;
}

_EpisodeParsed _parseEpisode(EpisodeRef ref) {
  final info = normalizeEpisodeInfo(ref.name);
  final season = info.season ?? _seasonOfTitle(ref.name);
  final episode = info.episode;
  final range =
      info.episodeEnd != null && (info.episodeEnd! > (info.episode ?? 0));
  final part = _partMarker.hasMatch(ref.name);
  final version = (ref.versionId == null || ref.versionId!.trim().isEmpty)
      ? _versionOfText(ref.name)
      : ref.versionId!.trim();
  final format = ref.formatToken.isNotEmpty
      ? ref.formatToken
      : _formatTokenOf(ref.name);
  return _EpisodeParsed(
    raw: ref.name,
    info: info,
    season: season,
    episode: episode,
    range: range || _rangeMarker.hasMatch(ref.name),
    part: part,
    version: version,
    format: format,
    titleKey: compactTitle(info.cleanTitle),
  );
}

class _WorkEval {
  _WorkEval({
    required this.trusted,
    required this.weak,
    required this.rejected,
    required this.reasons,
  });

  final bool trusted;
  final bool weak;
  final bool rejected;
  final List<MatchReason> reasons;
}

_WorkEval _evaluateWork(WorkRef source, WorkRef cand) {
  final reasons = <MatchReason>[];
  var trusted = false;
  var weak = false;

  // 订阅上下文未知（旧订阅）：不自动认作同一条目。
  final profileUnknown =
      source.profileId == null ||
      source.profileId!.trim().isEmpty ||
      cand.profileId == null ||
      cand.profileId!.trim().isEmpty;
  if (profileUnknown) {
    weak = true;
    reasons.add(MatchReason.subscriptionContextUnknown);
  }

  // 外部 ID：同命名空间才算可信；任一冲突直接拒绝。
  final sharedNamespaces = source.externalIds.keys
      .where(cand.externalIds.containsKey)
      .toList();
  var idMatch = false;
  var idConflict = false;
  for (final ns in sharedNamespaces) {
    final a = source.externalIds[ns]!.trim().toLowerCase();
    final b = cand.externalIds[ns]!.trim().toLowerCase();
    if (a.isNotEmpty && b.isNotEmpty) {
      if (a == b) {
        idMatch = true;
      } else {
        idConflict = true;
      }
    }
  }
  if (idConflict) {
    reasons.add(MatchReason.workIdConflict);
    return _WorkEval(
      trusted: false,
      weak: false,
      rejected: true,
      reasons: reasons,
    );
  }

  // 年份：都已知且冲突 → 拒绝（同名翻拍）；“未知/unknown”等占位视为未知。
  bool knownYear(String value) {
    final v = value.trim().toLowerCase();
    return v.isNotEmpty &&
        v != '未知' &&
        v != 'unknown' &&
        v != '不详' &&
        v != 'n/a' &&
        v != '-';
  }

  final sy = knownYear(source.year) ? source.year.trim() : '';
  final cy = knownYear(cand.year) ? cand.year.trim() : '';
  var yearMatch = false;
  if (sy.isNotEmpty && cy.isNotEmpty) {
    if (sy != cy) {
      reasons.add(MatchReason.yearConflict);
      return _WorkEval(
        trusted: false,
        weak: false,
        rejected: true,
        reasons: reasons,
      );
    }
    yearMatch = true;
  }

  // 类型冲突（电影 ↔ 剧集）：拒绝。
  final sk = _kindOfType(source.type);
  final ck = _kindOfType(cand.type);
  if (sk != _WorkKind.unknown && ck != _WorkKind.unknown && sk != ck) {
    reasons.add(MatchReason.typeConflict);
    return _WorkEval(
      trusted: false,
      weak: false,
      rejected: true,
      reasons: reasons,
    );
  }

  // 标题归一比较。
  final sa = _normalizeTitleKey(source.name);
  final cb = _normalizeTitleKey(cand.name);
  var titleMatch = false;
  if (sa.isNotEmpty && cb.isNotEmpty) {
    if (sa == cb) {
      titleMatch = true;
    } else {
      final score = searchTitleScore(source.name, cand.name);
      if (score >= 85) titleMatch = true;
    }
  }
  if (!titleMatch) {
    reasons.add(MatchReason.titleMismatch);
    return _WorkEval(
      trusted: false,
      weak: false,
      rejected: true,
      reasons: reasons,
    );
  }

  // 作品标题显式季号冲突 → 拒绝。
  final ss = _seasonOfTitle(source.name);
  final cs = _seasonOfTitle(cand.name);
  if (ss != null && cs != null && ss != cs) {
    reasons.add(MatchReason.seasonConflict);
    return _WorkEval(
      trusted: false,
      weak: false,
      rejected: true,
      reasons: reasons,
    );
  }
  var seasonAmbiguous = false;
  if ((ss != null) != (cs != null)) {
    // 单侧标题季号缺失：年份/外部 ID 不得消除季号疑点。
    seasonAmbiguous = true;
    weak = true;
    reasons.add(MatchReason.seasonUnknown);
  }

  if (idMatch) {
    trusted = true;
    reasons.add(MatchReason.trustedExternalId);
    if (yearMatch) reasons.add(MatchReason.trustedNameAndYear);
  } else if (yearMatch) {
    trusted = true;
    reasons.add(MatchReason.trustedNameAndYear);
  } else if (source.sameWork && cand.sameWork) {
    trusted = true;
    reasons.add(MatchReason.trustedSameWork);
  } else {
    weak = true;
    reasons.add(MatchReason.weakYearMissing);
  }
  if (profileUnknown) {
    trusted = false;
    weak = true;
  }
  if (seasonAmbiguous) {
    trusted = false;
    weak = true;
  }
  return _WorkEval(
    trusted: trusted && !weak,
    weak: weak,
    rejected: false,
    reasons: reasons,
  );
}

class _EpisodeEval {
  _EpisodeEval({
    required this.matched,
    required this.partialClue,
    required this.reasons,
    this.episode,
  });

  final bool matched;
  final bool partialClue;
  final List<MatchReason> reasons;
  final EpisodeIdentity? episode;
}

_EpisodeEval _evaluateEpisode(
  _EpisodeParsed source,
  _EpisodeParsed cand,
  int? sourceWorkSeason,
  int? candWorkSeason,
) {
  // 标题季号与集名季号内部冲突：拒绝自动匹配。
  if (source.season != null &&
      sourceWorkSeason != null &&
      source.season != sourceWorkSeason) {
    return _EpisodeEval(
      matched: false,
      partialClue: false,
      reasons: [MatchReason.seasonConflict],
    );
  }
  if (cand.season != null &&
      candWorkSeason != null &&
      cand.season != candWorkSeason) {
    return _EpisodeEval(
      matched: false,
      partialClue: false,
      reasons: [MatchReason.seasonConflict],
    );
  }

  // 特典 vs 正片：拒绝。
  if (source.isSpecial != cand.isSpecial) {
    return _EpisodeEval(
      matched: false,
      partialClue: false,
      reasons: [MatchReason.specialVsRegular],
    );
  }

  // 特典之间按编号 + 显式季比较（不同季同编号特别篇各自独立）。
  if (source.isSpecial && cand.isSpecial) {
    final a = source.episode;
    final b = cand.episode;
    if (a != null && b != null && a == b) {
      if (source.season != null &&
          cand.season != null &&
          source.season != cand.season) {
        return _EpisodeEval(
          matched: false,
          partialClue: false,
          reasons: [MatchReason.seasonConflict],
        );
      }
      if ((source.season != null) != (cand.season != null)) {
        return _EpisodeEval(
          matched: false,
          partialClue: true,
          reasons: [MatchReason.seasonUnknown],
        );
      }
      return _EpisodeEval(
        matched: true,
        partialClue: false,
        reasons: [MatchReason.uniqueEpisode],
        episode: EpisodeIdentity.special(
          number: a,
          season: source.season,
          versionId: source.version,
        ),
      );
    }
    return _EpisodeEval(
      matched: false,
      partialClue: false,
      reasons: [MatchReason.episodeNumberMismatch],
    );
  }

  // 日期综艺：不同日期拒绝；同日期需其余证据一致且唯一；身份保持日期类型。
  if (source.isDate || cand.isDate) {
    if (!source.isDate || !cand.isDate) {
      return _EpisodeEval(
        matched: false,
        partialClue: false,
        reasons: [MatchReason.dateMismatch],
      );
    }
    if (source.info.dateOrdinal != cand.info.dateOrdinal) {
      return _EpisodeEval(
        matched: false,
        partialClue: false,
        reasons: [MatchReason.dateMismatch],
      );
    }
    if (source.season != null &&
        cand.season != null &&
        source.season != cand.season) {
      return _EpisodeEval(
        matched: false,
        partialClue: false,
        reasons: [MatchReason.seasonConflict],
      );
    }
    if (source.format.isNotEmpty &&
        cand.format.isNotEmpty &&
        source.format != cand.format) {
      return _EpisodeEval(
        matched: false,
        partialClue: true,
        reasons: [MatchReason.dateFormatConflict],
      );
    }
    if (source.titleKey.isNotEmpty &&
        cand.titleKey.isNotEmpty &&
        source.titleKey != cand.titleKey) {
      return _EpisodeEval(
        matched: false,
        partialClue: true,
        reasons: [MatchReason.dateFormatConflict],
      );
    }
    return _EpisodeEval(
      matched: true,
      partialClue: false,
      reasons: [MatchReason.uniqueEpisode],
      episode: EpisodeIdentity.date(
        dateOrdinal: source.info.dateOrdinal!,
        season: source.season,
        versionId: source.version,
      ),
    );
  }

  // 区间 / 合集 / 上下篇：禁止自动映射位置。
  if (source.range || cand.range || source.part || cand.part) {
    final partial = _rangeCovers(source, cand);
    return _EpisodeEval(
      matched: false,
      partialClue: partial || source.part || cand.part,
      reasons: [
        if (source.range || cand.range) MatchReason.episodeRangeUnsupported,
        if (source.part || cand.part) MatchReason.episodePartUnsupported,
      ],
    );
  }

  final a = source.episode;
  final b = cand.episode;
  // 没有可靠集号（旧记录）保持未知。
  if (a == null || b == null) {
    if (a == null &&
        b == null &&
        source.titleKey.isNotEmpty &&
        source.titleKey == cand.titleKey) {
      return _EpisodeEval(
        matched: false,
        partialClue: true,
        reasons: [MatchReason.legacyEpisodeUnknown],
      );
    }
    return _EpisodeEval(
      matched: false,
      partialClue: false,
      reasons: [MatchReason.episodeMetaMissing],
    );
  }
  // 明确季号冲突：禁止跨季（旧签名相同也不能放行）；缺季号不当第 1 季。
  if (source.season != null && cand.season != null) {
    if (source.season != cand.season) {
      return _EpisodeEval(
        matched: false,
        partialClue: false,
        reasons: [MatchReason.seasonConflict],
      );
    }
  } else if (source.season != cand.season) {
    return _EpisodeEval(
      matched: false,
      partialClue: true,
      reasons: [MatchReason.seasonUnknown],
    );
  }
  if (a != b) {
    return _EpisodeEval(
      matched: false,
      partialClue: source.season == null && cand.season != null,
      reasons: [
        MatchReason.episodeNumberMismatch,
        if (source.season == null && cand.season != null)
          MatchReason.seasonMappingMissing,
      ],
    );
  }
  return _EpisodeEval(
    matched: true,
    partialClue: false,
    reasons: [MatchReason.uniqueEpisode],
    episode: EpisodeIdentity.regular(
      season: source.season,
      episode: a,
      versionId: source.version,
    ),
  );
}

bool _rangeCovers(_EpisodeParsed a, _EpisodeParsed b) {
  final ae = a.episode;
  final aEnd = a.info.episodeEnd;
  final be = b.episode;
  final bEnd = b.info.episodeEnd;
  if (ae != null && aEnd != null && be != null) {
    if (be >= ae && be <= aEnd) return true;
  }
  if (be != null && bEnd != null && ae != null) {
    if (ae >= be && ae <= bEnd) return true;
  }
  return false;
}

class _MatchedEntry {
  _MatchedEntry({
    required this.workIndex,
    required this.episodeIndex,
    required this.workTrusted,
    required this.weak,
    required this.workReasons,
    required this.candEpisode,
    required this.candRef,
  });

  final int workIndex;
  final int episodeIndex;
  final bool workTrusted;
  final bool weak;
  final List<MatchReason> workReasons;
  final _EpisodeParsed candEpisode;
  final EpisodeRef candRef;
}

EpisodeIdentity _identityOf(_EpisodeParsed ep) {
  if (ep.isSpecial) {
    return EpisodeIdentity.special(
      number: ep.episode ?? 0,
      season: ep.season,
      versionId: ep.version,
    );
  }
  if (ep.isDate) {
    return EpisodeIdentity.date(
      dateOrdinal: ep.info.dateOrdinal ?? '',
      season: ep.season,
      versionId: ep.version,
    );
  }
  if (ep.episode != null) {
    return EpisodeIdentity.regular(
      season: ep.season,
      episode: ep.episode!,
      versionId: ep.version,
    );
  }
  return EpisodeIdentity.movie(versionId: ep.version);
}

class _TimelineEval {
  const _TimelineEval({
    required this.versionConflict,
    required this.versionEvidenceKnown,
    required this.durationMismatch,
    required this.durationEvidenceKnown,
    required this.positionFits,
    required this.timelineCompatible,
  });

  final bool versionConflict;
  final bool versionEvidenceKnown;
  final bool durationMismatch;
  final bool durationEvidenceKnown;
  final bool positionFits;
  final bool timelineCompatible;
}

_TimelineEval _evaluateTimeline(
  EpisodeMatchQuery query,
  _EpisodeParsed sourceEpisode,
  _MatchedEntry entry,
) {
  final candWork = query.candidates[entry.workIndex].work;
  final sv = query.sourceWork.versionId?.trim().isNotEmpty == true
      ? query.sourceWork.versionId!.trim()
      : sourceEpisode.version;
  final cv = candWork.versionId?.trim().isNotEmpty == true
      ? candWork.versionId!.trim()
      : entry.candEpisode.version;
  final knownA = sv != 'unknown';
  final knownB = cv != 'unknown';
  var versionConflict = false;
  if (knownA && knownB && sv != cv) {
    versionConflict = true;
  } else if (sv != cv) {
    final known = knownA ? sv : (knownB ? cv : 'unknown');
    if (known != 'unknown' && known != 'standard') {
      versionConflict = true;
    }
  }
  final versionEvidenceKnown = knownA && knownB && sv == cv;
  final sd = query.sourceEpisode.durationMs;
  final cd = entry.candRef.durationMs;
  var durationEvidenceKnown = false;
  var durationMismatch = false;
  var positionFits = true;
  if (sd != null && sd > 0 && cd != null && cd > 0) {
    durationEvidenceKnown = true;
    final diff = (sd - cd).abs();
    final threshold = sd * 0.1 > 120000 ? sd * 0.1 : 120000.0;
    if (diff > threshold) durationMismatch = true;
  }
  if (cd != null && cd > 0 && query.positionMs >= cd) {
    positionFits = false;
  }
  return _TimelineEval(
    versionConflict: versionConflict,
    versionEvidenceKnown: versionEvidenceKnown,
    durationMismatch: durationMismatch,
    durationEvidenceKnown: durationEvidenceKnown,
    positionFits: positionFits,
    timelineCompatible:
        versionEvidenceKnown &&
        durationEvidenceKnown &&
        !versionConflict &&
        !durationMismatch,
  );
}

EpisodeMatchResult matchEpisode(EpisodeMatchQuery query) {
  final sourceEpisode = _parseEpisode(query.sourceEpisode);
  final sourceWorkSeason = _seasonOfTitle(query.sourceWork.name);
  final reports = <CandidateWorkReport>[];
  final matched = <_MatchedEntry>[];
  final candidateIndices = <int>[];
  final mismatchReasons = <MatchReason>[];
  CandidateMatch? firstPartial;
  final allPartialReasons = <MatchReason>[];
  final rejectedReasons = <MatchReason>[];
  final humanReasons = <MatchReason>[];
  var anyTrustedWork = false;
  var anyWeakWork = false;
  var humanRejectedAny = false;
  var splitAny = false;

  for (var wi = 0; wi < query.candidates.length; wi++) {
    final candidate = query.candidates[wi];
    final workEval = _evaluateWork(query.sourceWork, candidate.work);
    final pairKey = associationPairKey(query.sourceWork, candidate.work);
    final assocState = query.associations?.stateOf(query.memberKey, pairKey);
    final humanRejected = assocState == AssociationState.rejected;
    final splitAssociation = assocState == AssociationState.split;
    final candReasons = <MatchReason>[...workEval.reasons];
    if (humanRejected) {
      humanRejectedAny = true;
      candReasons.add(MatchReason.humanRejected);
      humanReasons.add(MatchReason.humanRejected);
    }
    if (splitAssociation) {
      splitAny = true;
      candReasons.add(MatchReason.splitAssociation);
      humanReasons.add(MatchReason.splitAssociation);
    }
    final workKey = workSourceKey(candidate.work);

    if (workEval.rejected || humanRejected || splitAssociation) {
      if (workEval.rejected) {
        for (final r in workEval.reasons) {
          if (!rejectedReasons.contains(r)) rejectedReasons.add(r);
        }
      }
      reports.add(
        CandidateWorkReport(
          workIndex: wi,
          workTrusted: false,
          weak: workEval.weak,
          rejected: workEval.rejected,
          humanRejected: humanRejected,
          splitAssociation: splitAssociation,
          matchedEpisodeIndices: const [],
          partialClue: false,
          reasons: candReasons,
          workKey: workKey,
        ),
      );
      continue;
    }
    if (workEval.trusted) anyTrustedWork = true;
    if (workEval.weak) anyWeakWork = true;

    final candWorkSeason = _seasonOfTitle(candidate.work.name);
    final matchedEpisodes = <int>[];
    final candidateMismatch = <MatchReason>[];
    final candidatePartialReasons = <MatchReason>[];
    var candidatePartial = false;
    final lineRefs = <String?>[];
    for (var ei = 0; ei < candidate.episodes.length; ei++) {
      final candEpisode = _parseEpisode(candidate.episodes[ei]);
      lineRefs.add(candidate.episodes[ei].name);
      final eval = _evaluateEpisode(
        sourceEpisode,
        candEpisode,
        sourceWorkSeason,
        candWorkSeason,
      );
      if (eval.matched) {
        matchedEpisodes.add(ei);
        matched.add(
          _MatchedEntry(
            workIndex: wi,
            episodeIndex: ei,
            workTrusted: workEval.trusted,
            weak: workEval.weak,
            workReasons: candReasons,
            candEpisode: candEpisode,
            candRef: candidate.episodes[ei],
          ),
        );
        candidateIndices.add(ei);
      } else if (eval.partialClue) {
        candidatePartial = true;
        firstPartial ??= CandidateMatch(
          workIndex: wi,
          episodeIndex: ei,
          partialClue: true,
        );
        for (final r in eval.reasons) {
          if (!candidatePartialReasons.contains(r)) {
            candidatePartialReasons.add(r);
          }
          if (!allPartialReasons.contains(r)) allPartialReasons.add(r);
        }
      } else {
        for (final r in eval.reasons) {
          if (!candidateMismatch.contains(r)) candidateMismatch.add(r);
          if (!mismatchReasons.contains(r)) mismatchReasons.add(r);
        }
      }
    }
    final reportReasons = <MatchReason>[...candReasons];
    if (matchedEpisodes.isNotEmpty) {
      reportReasons.add(MatchReason.uniqueEpisode);
    } else if (candidatePartial) {
      reportReasons.addAll(candidatePartialReasons);
    } else {
      reportReasons.addAll(candidateMismatch);
    }
    reports.add(
      CandidateWorkReport(
        workIndex: wi,
        workTrusted: workEval.trusted,
        weak: workEval.weak,
        rejected: false,
        humanRejected: false,
        splitAssociation: false,
        matchedEpisodeIndices: matchedEpisodes,
        partialClue: candidatePartial,
        reasons: reportReasons,
        workKey: workKey,
        lineRefs: lineRefs,
      ),
    );
  }

  final uniqueIndices = candidateIndices.toSet().toList()..sort();
  final recommendations = <MatchReason>[];
  final selectedTarget = sourceEpisode;

  // 非无痕且自动选择时才生成关联建议。
  TitleAssociation? buildProposal(int workIndex, EpisodeIdentity identity) {
    if (query.incognito) return null;
    final candWork = query.candidates[workIndex].work;
    final sourceRef = SourceRef(
      profileId:
          query.sourceWork.profileId == null ||
              query.sourceWork.profileId!.trim().isEmpty
          ? null
          : ConfigProfileId(query.sourceWork.profileId!),
      siteKey: query.sourceWork.siteKey,
      vodId: query.sourceWork.vodId,
      sourceType: SourceType.unknown,
    );
    return TitleAssociation(
      viewerId: ViewerId(query.memberKey),
      // 关联键包含订阅上下文与来源的结构化哈希，避免字符串拼接与站内同号冲突。
      canonicalTitleId: 'title-${workSourceKey(candWork)}',
      source: sourceRef,
      episode: identity,
      state: AssociationState.candidate,
      decidedBy: AssociationEvidence.trustedMetadata,
    );
  }

  EpisodeMatchResult result({
    required MatchDecision decision,
    required bool workTrusted,
    required bool episodeUnique,
    required bool timelineCompatible,
    required bool trustedSameEpisode,
    required bool allowCarryProgress,
    required List<CandidateMatch> matches,
    required List<MatchReason> reasons,
    required int? suggestedStartMs,
    required bool restartRecommended,
    int? candidateWorkIndex,
    int? candidateEpisodeIndex,
    EpisodeIdentity? targetEpisode,
    EpisodeIdentity? candidateEpisode,
    TitleAssociation? proposal,
    bool persistAssociation = false,
    bool requiresRuntimeTimelineCheck = false,
  }) {
    final finalReasons = <MatchReason>[];
    for (final r in reasons) {
      if (!finalReasons.contains(r)) finalReasons.add(r);
    }
    return EpisodeMatchResult(
      decision: decision,
      workTrusted: workTrusted,
      episodeUnique: episodeUnique,
      timelineCompatible: timelineCompatible,
      trustedSameEpisode: trustedSameEpisode,
      allowCarryProgress: allowCarryProgress,
      candidateIndices: uniqueIndices,
      matches: List<CandidateMatch>.unmodifiable(matches),
      reasons: List<MatchReason>.unmodifiable(finalReasons),
      suggestedStartMs: suggestedStartMs,
      restartRecommended: restartRecommended,
      candidateWorkIndex: candidateWorkIndex,
      candidateEpisodeIndex: candidateEpisodeIndex,
      targetEpisode: targetEpisode,
      candidateEpisode: candidateEpisode,
      associationProposal: proposal,
      persistAssociation: persistAssociation,
      candidateReports: List<CandidateWorkReport>.unmodifiable(reports),
      requiresRuntimeTimelineCheck: requiresRuntimeTimelineCheck,
    );
  }

  if (matched.length > 1) {
    // 只有同一已确认作品（共享可信外部 ID）的多条等价线路可进入排序；
    // 否则保留各候选作品/集下标并要求人工确认，绝不随便选第一个。
    final sourceIds = query.sourceWork.externalIds;
    // 同一候选作品（同订阅/来源/作品 ID）的多条线路属于已确认的同一作品；
    // 若跨不同候选作品，则必须共享可信外部作品 ID 才能视为同一作品。
    final firstCandidateWorkKey = workSourceKey(
      query.candidates[matched.first.workIndex].work,
    );
    final workIndexes = matched.map((e) => e.workIndex).toList();
    final duplicateWithinWork =
        workIndexes.length != workIndexes.toSet().length;
    var sameConfirmedWork =
        !duplicateWithinWork &&
        matched.every(
          (entry) =>
              entry.workTrusted &&
              workSourceKey(query.candidates[entry.workIndex].work) ==
                  firstCandidateWorkKey,
        );
    if (duplicateWithinWork) sameConfirmedWork = false;
    if (!sameConfirmedWork && sourceIds.isNotEmpty) {
      var sharesExternal = true;
      for (final entry in matched) {
        if (!entry.workTrusted) {
          sharesExternal = false;
          break;
        }
        final candIds = query.candidates[entry.workIndex].work.externalIds;
        final shares = sourceIds.entries.any(
          (e) =>
              e.value.trim().isNotEmpty &&
              candIds[e.key]?.trim().toLowerCase() ==
                  e.value.trim().toLowerCase(),
        );
        if (!shares) {
          sharesExternal = false;
          break;
        }
      }
      sameConfirmedWork = sharesExternal;
    }
    if (sameConfirmedWork) {
      final identities = matched.map((e) => _identityOf(e.candEpisode)).toSet();
      final sameEpisodeIdentity = identities.length == 1;
      if (sameEpisodeIdentity) {
        final first = matched.first;
        final timeline = _evaluateTimeline(query, sourceEpisode, first);
        final posInvalid = query.positionMs < 0;
        final conflict = timeline.versionConflict || timeline.durationMismatch;
        final decision = conflict || posInvalid || !timeline.positionFits
            ? MatchDecision.needsConfirmation
            : MatchDecision.autoSelect;
        final trustedSame = timeline.timelineCompatible;
        final carry =
            decision == MatchDecision.autoSelect &&
            trustedSame &&
            timeline.positionFits &&
            !posInvalid;
        final suggested = decision == MatchDecision.autoSelect
            ? query.positionMs
            : null;
        recommendations.addAll(first.workReasons);
        if (timeline.versionConflict) {
          recommendations.add(MatchReason.versionConflict);
        }
        if (timeline.durationMismatch) {
          recommendations.add(MatchReason.durationMismatch);
        }
        if (!timeline.positionFits) {
          recommendations.add(MatchReason.durationShorterThanPosition);
          recommendations.add(MatchReason.restartSuggested);
        }
        if (posInvalid) recommendations.add(MatchReason.negativePosition);
        if (decision == MatchDecision.autoSelect) {
          if (!timeline.versionEvidenceKnown) {
            recommendations.add(MatchReason.versionUnknown);
          }
          if (!timeline.durationEvidenceKnown) {
            recommendations.add(MatchReason.durationUnknown);
          }
          if (!timeline.timelineCompatible) {
            recommendations.add(MatchReason.runtimeTimelineCheckRequired);
          }
          if (suggested != null) {
            recommendations.add(MatchReason.positionCarried);
          }
        }
        if (query.incognito) {
          recommendations.add(MatchReason.incognitoNoPersist);
        }
        return result(
          decision: decision,
          workTrusted: true,
          episodeUnique: true,
          timelineCompatible: timeline.timelineCompatible,
          trustedSameEpisode: trustedSame,
          allowCarryProgress: carry && decision == MatchDecision.autoSelect,
          matches: [
            for (final e in matched)
              CandidateMatch(
                workIndex: e.workIndex,
                episodeIndex: e.episodeIndex,
              ),
          ],
          reasons: recommendations,
          suggestedStartMs: suggested,
          restartRecommended: !timeline.positionFits && !conflict,
          candidateWorkIndex: decision == MatchDecision.autoSelect
              ? first.workIndex
              : null,
          candidateEpisodeIndex: decision == MatchDecision.autoSelect
              ? first.episodeIndex
              : null,
          targetEpisode: decision == MatchDecision.autoSelect
              ? _identityOf(selectedTarget)
              : null,
          candidateEpisode: decision == MatchDecision.autoSelect
              ? _identityOf(first.candEpisode)
              : null,
          proposal: decision == MatchDecision.autoSelect
              ? buildProposal(first.workIndex, _identityOf(selectedTarget))
              : null,
          persistAssociation:
              decision == MatchDecision.autoSelect && !query.incognito,
          requiresRuntimeTimelineCheck:
              decision == MatchDecision.autoSelect &&
              !timeline.timelineCompatible,
        );
      }
    }
    final matches = [
      for (final e in matched)
        CandidateMatch(workIndex: e.workIndex, episodeIndex: e.episodeIndex),
    ];
    return result(
      decision: MatchDecision.needsConfirmation,
      workTrusted: false,
      episodeUnique: false,
      timelineCompatible: false,
      trustedSameEpisode: false,
      allowCarryProgress: false,
      matches: matches,
      reasons: [
        MatchReason.ambiguousCandidates,
        if (!sameConfirmedWork) MatchReason.workIdentityAmbiguous,
        if (query.incognito) MatchReason.incognitoNoPersist,
      ],
      suggestedStartMs: null,
      restartRecommended: false,
    );
  }

  if (matched.length == 1) {
    final entry = matched.single;
    final timeline = _evaluateTimeline(query, sourceEpisode, entry);
    final posInvalid = query.positionMs < 0;
    final conflict = timeline.versionConflict || timeline.durationMismatch;
    final reasons = <MatchReason>[...entry.workReasons];
    final trustedWork = entry.workTrusted;
    MatchDecision decision;
    if (!trustedWork) {
      decision = MatchDecision.needsConfirmation;
      if (!reasons.contains(MatchReason.weakTitleOnly)) {
        reasons.add(MatchReason.weakTitleOnly);
      }
    } else if (conflict) {
      decision = MatchDecision.needsConfirmation;
      if (timeline.versionConflict) reasons.add(MatchReason.versionConflict);
      if (timeline.durationMismatch) reasons.add(MatchReason.durationMismatch);
    } else if (!timeline.positionFits) {
      decision = MatchDecision.needsConfirmation;
      reasons.add(MatchReason.durationShorterThanPosition);
      reasons.add(MatchReason.restartSuggested);
    } else if (posInvalid) {
      decision = MatchDecision.needsConfirmation;
      reasons.add(MatchReason.negativePosition);
    } else {
      decision = MatchDecision.autoSelect;
    }
    final auto = decision == MatchDecision.autoSelect;
    final trustedSame = trustedWork && timeline.timelineCompatible;
    final carry = auto && trustedSame && timeline.positionFits;
    final suggested = auto ? query.positionMs : null;
    if (auto) {
      reasons.add(MatchReason.uniqueEpisode);
      if (!timeline.versionEvidenceKnown) {
        reasons.add(MatchReason.versionUnknown);
      }
      if (!timeline.durationEvidenceKnown) {
        reasons.add(MatchReason.durationUnknown);
      }
      if (!timeline.timelineCompatible) {
        reasons.add(MatchReason.runtimeTimelineCheckRequired);
      }
      if (suggested != null) reasons.add(MatchReason.positionCarried);
    }
    if (!timeline.positionFits && trustedWork && !conflict) {
      reasons.add(MatchReason.restartSuggested);
    }
    final identityTarget = _identityOf(selectedTarget);
    final identityCand = _identityOf(entry.candEpisode);
    TitleAssociation? proposal;
    var persist = false;
    if (query.incognito) {
      reasons.add(MatchReason.incognitoNoPersist);
    } else if (auto) {
      proposal = buildProposal(entry.workIndex, identityTarget);
      persist = true;
    }
    return result(
      decision: decision,
      workTrusted: trustedWork,
      episodeUnique: true,
      timelineCompatible: timeline.timelineCompatible,
      trustedSameEpisode: trustedSame,
      allowCarryProgress: carry,
      matches: [
        CandidateMatch(
          workIndex: entry.workIndex,
          episodeIndex: entry.episodeIndex,
        ),
      ],
      reasons: reasons,
      suggestedStartMs: suggested,
      restartRecommended: !timeline.positionFits && trustedWork && !conflict,
      candidateWorkIndex: auto ? entry.workIndex : null,
      candidateEpisodeIndex: auto ? entry.episodeIndex : null,
      targetEpisode: auto ? identityTarget : null,
      candidateEpisode: auto ? identityCand : null,
      proposal: proposal,
      persistAssociation: persist,
      requiresRuntimeTimelineCheck: auto && !timeline.timelineCompatible,
    );
  }

  // 没有命中：保留弱证据 / 区间线索 / 拒绝原因供界面解释。
  if (firstPartial != null) {
    final matches = [firstPartial];
    final reasons = <MatchReason>[];
    for (final r in allPartialReasons) {
      if (!reasons.contains(r)) reasons.add(r);
    }
    for (final r in mismatchReasons) {
      if (!reasons.contains(r)) reasons.add(r);
    }
    if (anyWeakWork && !reasons.contains(MatchReason.weakTitleOnly)) {
      reasons.add(MatchReason.weakTitleOnly);
    }
    if (query.incognito) reasons.add(MatchReason.incognitoNoPersist);
    return result(
      decision: MatchDecision.needsConfirmation,
      workTrusted: anyTrustedWork,
      episodeUnique: false,
      timelineCompatible: false,
      trustedSameEpisode: false,
      allowCarryProgress: false,
      matches: matches,
      reasons: reasons,
      suggestedStartMs: null,
      restartRecommended: false,
    );
  }
  if (humanRejectedAny || splitAny) {
    final reasons = <MatchReason>[...humanReasons];
    if (query.incognito) reasons.add(MatchReason.incognitoNoPersist);
    return result(
      decision: MatchDecision.needsConfirmation,
      workTrusted: anyTrustedWork,
      episodeUnique: false,
      timelineCompatible: false,
      trustedSameEpisode: false,
      allowCarryProgress: false,
      matches: const [],
      reasons: reasons,
      suggestedStartMs: null,
      restartRecommended: false,
    );
  }
  final reasons = <MatchReason>[];
  for (final r in rejectedReasons) {
    if (!reasons.contains(r)) reasons.add(r);
  }
  for (final r in mismatchReasons) {
    if (!reasons.contains(r)) reasons.add(r);
  }
  if (anyWeakWork && !reasons.contains(MatchReason.weakTitleOnly)) {
    reasons.add(MatchReason.weakTitleOnly);
  }
  if (query.sourceWork.profileId == null ||
      query.sourceWork.profileId!.trim().isEmpty) {
    if (!reasons.contains(MatchReason.subscriptionContextUnknown)) {
      reasons.add(MatchReason.subscriptionContextUnknown);
    }
  }
  if (!anyTrustedWork &&
      query.sourceWork.vodId.isNotEmpty &&
      query.candidates.any((c) => c.work.vodId == query.sourceWork.vodId)) {
    if (!reasons.contains(MatchReason.siteLocalIdIgnored)) {
      reasons.add(MatchReason.siteLocalIdIgnored);
    }
  }
  if (query.incognito) reasons.add(MatchReason.incognitoNoPersist);
  return result(
    decision: MatchDecision.noCandidate,
    workTrusted: anyTrustedWork,
    episodeUnique: false,
    timelineCompatible: false,
    trustedSameEpisode: false,
    allowCarryProgress: false,
    matches: const [],
    reasons: reasons,
    suggestedStartMs: null,
    restartRecommended: false,
  );
}

// ---------------------------------------------------------------------------
// 真实 VodItem / VodDetail 适配（覆盖只有名称与年份、没有外部 ID 的常见情况）
// ---------------------------------------------------------------------------

class VodTitleInput {
  const VodTitleInput({
    required this.item,
    required this.detail,
    required this.flag,
    this.siteKey = '',
    this.profileId,
    this.externalIds = const {},
    this.workVersionId,
  });

  final VodItem item;
  final VodDetail detail;
  final String flag;
  final String siteKey;
  final String? profileId;
  final Map<String, String> externalIds;
  final String? workVersionId;
}

WorkRef _workRefOf(VodTitleInput input) {
  final detail = input.detail;
  final item = input.item;
  final mergedExternal = <String, String>{
    ...parseExternalIds(item.tag),
    ...parseExternalIds(detail.remarks),
    ...input.externalIds,
  };
  final type = detail.type.trim().isNotEmpty ? detail.type : item.type;
  final year = detail.year.trim().isNotEmpty ? detail.year : item.year;
  final name = detail.name.trim().isNotEmpty ? detail.name : item.name;
  return WorkRef(
    name: name,
    year: year,
    type: type,
    profileId: input.profileId,
    siteKey: input.siteKey.isNotEmpty ? input.siteKey : detail.sourceKey,
    vodId: detail.id.isNotEmpty ? detail.id : item.id,
    externalIds: mergedExternal,
    versionId: input.workVersionId,
  );
}

EpisodeRef _episodeRefOf(
  Episode episode, {
  int? durationMs,
  String? versionId,
}) => EpisodeRef(
  name: episode.name,
  durationMs: durationMs,
  versionId: versionId,
  formatToken: _formatTokenOf(episode.name),
);

/// 真实模型适配：从 VodDetail/VodItem 读取作品与选集，用纯匹配器求结果。
///
/// 播放器可传入源/目标时长与显式版本；缺这些证据时仍可识别候选，但
/// `requiresRuntimeTimelineCheck=true`，必须在选中控制器初始化后校验再 seek。
EpisodeMatchResult matchAcrossVod({
  required VodTitleInput source,
  required int sourceEpisodeIndex,
  required List<VodTitleInput> candidates,
  required int positionMs,
  String memberKey = 'default',
  bool incognito = false,
  AssociationBook? associations,
  int? sourceDurationMs,
  String? sourceVersionId,
  Map<int, List<int?>>? candidateDurationsMs,
  Map<int, List<String?>>? candidateVersionIds,
}) {
  final sourceEpisodes = source.detail.episodeList(source.flag);
  if (sourceEpisodeIndex < 0 || sourceEpisodeIndex >= sourceEpisodes.length) {
    return const EpisodeMatchResult(
      decision: MatchDecision.noCandidate,
      workTrusted: false,
      episodeUnique: false,
      timelineCompatible: false,
      trustedSameEpisode: false,
      allowCarryProgress: false,
      candidateIndices: [],
      matches: [],
      reasons: [MatchReason.episodeMetaMissing],
      suggestedStartMs: null,
      restartRecommended: false,
    );
  }
  final sourceEpisode = _episodeRefOf(
    sourceEpisodes[sourceEpisodeIndex],
    durationMs: sourceDurationMs,
    versionId: sourceVersionId,
  );
  final workCandidates = <WorkCandidate>[];
  for (var i = 0; i < candidates.length; i++) {
    final c = candidates[i];
    final episodes = c.detail.episodeList(c.flag);
    final refs = <EpisodeRef>[];
    final candDurations = candidateDurationsMs?[i];
    final candVersions = candidateVersionIds?[i];
    for (var j = 0; j < episodes.length; j++) {
      final ref = _episodeRefOf(
        episodes[j],
        durationMs: candDurations != null && j < candDurations.length
            ? candDurations[j]
            : null,
        versionId: candVersions != null && j < candVersions.length
            ? candVersions[j]
            : null,
      );
      refs.add(ref);
    }
    final workRef = _workRefOf(c);
    workCandidates.add(
      WorkCandidate(
        work: workRef,
        episodes: refs,
        workKey: workSourceKey(workRef),
      ),
    );
  }
  final sourceWork = _workRefOf(source);
  return matchEpisode(
    EpisodeMatchQuery(
      sourceWork: sourceWork,
      sourceEpisode: sourceEpisode,
      candidates: workCandidates,
      positionMs: positionMs,
      memberKey: memberKey,
      incognito: incognito,
      associations: associations,
      sourceKey: workSourceKey(sourceWork),
    ),
  );
}
