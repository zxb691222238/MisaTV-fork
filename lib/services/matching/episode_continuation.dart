// 02B 同片同集续播的实际播放器接入服务（纯 Dart，不直接依赖 UI）。
//
// 复用独立匹配器，把同站换线、历史定位与跨源自动/手动切换包装成
// 播放器可直接消费的候选、建议起播位置与确认原因；自动入口只在
// 强阳性且唯一时返回 autoPlay，其余显式要求确认或从头播放。
import '../../models/vod.dart';
import 'episode_matcher.dart';

enum ContinuationStatus { autoPlay, needsConfirmation, noCandidate }

class ContinuationOption {
  const ContinuationOption({
    required this.siteKey,
    required this.siteName,
    required this.flag,
    required this.episodeIndex,
    required this.episodeName,
    required this.workName,
    required this.year,
    required this.type,
    required this.match,
    required this.suggestedStartMs,
    required this.requiresConfirmation,
    required this.requiresRuntimeTimelineCheck,
    required this.fromStartOnly,
    required this.reasonCodes,
    this.candidateIndex = -1,
  });

  final int candidateIndex;
  final String siteKey;
  final String siteName;
  final String flag;
  final int episodeIndex;
  final String episodeName;
  final String workName;
  final String year;
  final String type;
  final EpisodeMatchResult match;
  final int? suggestedStartMs;
  final bool requiresConfirmation;
  final bool requiresRuntimeTimelineCheck;

  /// 版本/片长冲突或目标时长短于当前进度：只能从头播或人工另行确认。
  final bool fromStartOnly;
  final List<String> reasonCodes;

  bool get canCarrySuggested =>
      suggestedStartMs != null && !requiresConfirmation && !fromStartOnly;
}

class EpisodeContinuationResult {
  const EpisodeContinuationResult({
    required this.status,
    required this.options,
    required this.message,
    this.chosen,
    this.raw,
  });

  final ContinuationStatus status;
  final List<ContinuationOption> options;
  final ContinuationOption? chosen;
  final String message;
  final EpisodeMatchResult? raw;
}

WorkRef _workRefFromVod({
  required VodDetail detail,
  VodItem? item,
  required String siteKey,
  String? profileId,
  Map<String, String> externalIds = const {},
  String? workVersionId,
}) {
  final merged = <String, String>{
    if (item != null) ...parseExternalIds(item.tag),
    ...parseExternalIds(detail.remarks),
    ...externalIds,
  };
  return WorkRef(
    name: detail.name.trim().isNotEmpty ? detail.name : (item?.name ?? ''),
    year: detail.year.trim().isNotEmpty ? detail.year : (item?.year ?? ''),
    type: detail.type.trim().isNotEmpty ? detail.type : (item?.type ?? ''),
    profileId: profileId,
    siteKey: siteKey.isNotEmpty ? siteKey : detail.sourceKey,
    vodId: detail.id.isNotEmpty ? detail.id : (item?.id ?? ''),
    externalIds: merged,
    versionId: workVersionId,
    sameWork: false,
  );
}

List<String> _fixedReasons(EpisodeMatchResult result) =>
    result.reasons.map((e) => e.name).toList();

/// 供关联决策持久化使用：计算与匹配器一致的跨源作品对键。
String crossSourceAssociationPairKey({
  required VodDetail sourceDetail,
  required String sourceSiteKey,
  String? sourceProfileId,
  required VodDetail candidateDetail,
  required String candidateSiteKey,
  VodItem? sourceItem,
  VodItem? candidateItem,
}) {
  final source = _workRefFromVod(
    detail: sourceDetail,
    item: sourceItem,
    siteKey: sourceSiteKey,
    profileId: sourceProfileId,
  );
  final candidate = _workRefFromVod(
    detail: candidateDetail,
    item: candidateItem,
    siteKey: candidateSiteKey,
    profileId: sourceProfileId,
  );
  return associationPairKey(source, candidate);
}

/// 同站换线/历史定位：按本剧集显式身份在目标线路中找同一集。
///
/// 保留原列表顺序不决定身份；唯一命中且作品可信才返回 autoPlay；
/// 版本冲突/片长冲突/歧义/旧记录无可靠身份时要求确认而不是猜测。
EpisodeContinuationResult resolveSameSiteContinuation({
  required VodDetail detail,
  required String sourceFlag,
  required int sourceIndex,
  required String targetFlag,
  required List<Episode> targetEpisodes,
  required int positionMs,
  String? profileId,
  String? siteKey,
  Map<String, String> externalIds = const {},
  int? sourceDurationMs,
  String? sourceVersionId,
  String? workVersionId,
  List<int?>? targetDurationsMs,
  List<String?>? targetVersionIds,
  AssociationBook? associations,
  String memberKey = 'default',
  bool incognito = false,

  /// 历史快速起播等场景：源集名来自占位单集列表（下标与完整详情不一致），
  /// 显式传入源集名，避免用完整详情同下标误判成另一集。
  String? sourceEpisodeName,
}) {
  final sourceEpisodes = detail.episodeList(sourceFlag);
  if (sourceEpisodeName == null &&
      (sourceIndex < 0 || sourceIndex >= sourceEpisodes.length)) {
    return const EpisodeContinuationResult(
      status: ContinuationStatus.noCandidate,
      options: [],
      message: '源选集下标无效，无法定位同一集',
    );
  }
  final work = _workRefFromVod(
    detail: detail,
    siteKey: siteKey ?? detail.sourceKey,
    profileId: profileId,
    externalIds: externalIds,
    workVersionId: workVersionId,
  );
  // 同站换线/定位是同一详情记录内部匹配：作品身份相同，但季号/集身份/
  // 版本与时长仍由集级证据单独判定。
  final sameWork = WorkRef(
    name: work.name,
    year: work.year,
    type: work.type,
    profileId: work.profileId,
    siteKey: work.siteKey,
    vodId: work.vodId,
    externalIds: work.externalIds,
    versionId: work.versionId,
    sameWork: true,
  );
  final sourceEpisode = EpisodeRef(
    name: sourceEpisodeName ?? sourceEpisodes[sourceIndex].name,
    durationMs: sourceDurationMs,
    versionId: sourceVersionId,
  );
  final targetRefs = <EpisodeRef>[];
  for (var i = 0; i < targetEpisodes.length; i++) {
    targetRefs.add(
      EpisodeRef(
        name: targetEpisodes[i].name,
        durationMs: targetDurationsMs != null && i < targetDurationsMs.length
            ? targetDurationsMs[i]
            : null,
        versionId: targetVersionIds != null && i < targetVersionIds.length
            ? targetVersionIds[i]
            : null,
      ),
    );
  }
  final result = matchEpisode(
    EpisodeMatchQuery(
      sourceWork: sameWork,
      sourceEpisode: sourceEpisode,
      candidates: [
        WorkCandidate(
          work: sameWork,
          episodes: targetRefs,
          workKey: workSourceKey(work),
        ),
      ],
      positionMs: positionMs,
      memberKey: memberKey,
      incognito: incognito,
      associations: associations,
      sourceKey: workSourceKey(work),
    ),
  );
  return _resultFromMatch(
    result,
    siteKeys: [siteKey ?? detail.sourceKey],
    siteNames: [siteKey ?? detail.sourceKey],
    flags: [targetFlag],
    episodeNames: [
      [for (final e in targetEpisodes) e.name],
    ],
    works: [detail.name],
    years: [detail.year],
    types: [detail.type],
    positionMs: positionMs,
    isSameSite: true,
    sameSiteDefaultIndex: -1,
  );
}

class CrossSourceCandidate {
  const CrossSourceCandidate({
    required this.siteKey,
    required this.siteName,
    required this.detail,
    this.item,
    this.externalIds = const {},
    this.flags,
    this.workVersionId,
    this.episodeDurationsMs,
    this.episodeVersionIds,
  });

  final String siteKey;
  final String siteName;
  final VodDetail detail;
  final VodItem? item;
  final Map<String, String> externalIds;
  final List<String>? flags;
  final String? workVersionId;
  final Map<String, List<int?>>? episodeDurationsMs;
  final Map<String, List<String?>>? episodeVersionIds;
}

/// 跨源续播：一次评估全部候选/线路，返回强阳性自动选项、需确认选项或原因。
EpisodeContinuationResult resolveCrossSourceContinuation({
  required VodDetail sourceDetail,
  required String sourceFlag,
  required int sourceIndex,
  required String sourceSiteKey,
  required String? sourceProfileId,
  required int positionMs,
  required List<CrossSourceCandidate> candidates,
  VodItem? sourceItem,
  Map<String, String> sourceExternalIds = const {},
  int? sourceDurationMs,
  String? sourceVersionId,
  String? sourceWorkVersionId,
  AssociationBook? associations,
  String memberKey = 'default',
  bool incognito = false,
  List<String>? rankedCandidateOrder, // 可选的 02C 质量/健康排序（siteKey|flag）
}) {
  final sourceEpisodes = sourceDetail.episodeList(sourceFlag);
  if (sourceIndex < 0 || sourceIndex >= sourceEpisodes.length) {
    return const EpisodeContinuationResult(
      status: ContinuationStatus.noCandidate,
      options: [],
      message: '源选集下标无效，无法自动续播',
    );
  }
  final sourceWork = _workRefFromVod(
    detail: sourceDetail,
    item: sourceItem,
    siteKey: sourceSiteKey,
    profileId: sourceProfileId,
    externalIds: sourceExternalIds,
    workVersionId: sourceWorkVersionId,
  );
  final sourceEpisode = EpisodeRef(
    name: sourceEpisodes[sourceIndex].name,
    durationMs: sourceDurationMs,
    versionId: sourceVersionId,
  );
  final expanded = <_ExpandedCandidate>[];
  final workCandidates = <WorkCandidate>[];
  for (var ci = 0; ci < candidates.length; ci++) {
    final c = candidates[ci];
    final flags =
        c.flags ?? (c.detail.flags.isEmpty ? const [''] : c.detail.flags);
    for (final flag in flags) {
      final eps = c.detail.episodeList(flag);
      if (eps.isEmpty) continue;
      final durations = c.episodeDurationsMs?[flag];
      final versions = c.episodeVersionIds?[flag];
      final refs = <EpisodeRef>[];
      for (var i = 0; i < eps.length; i++) {
        refs.add(
          EpisodeRef(
            name: eps[i].name,
            durationMs: durations != null && i < durations.length
                ? durations[i]
                : null,
            versionId: versions != null && i < versions.length
                ? versions[i]
                : null,
          ),
        );
      }
      final work = _workRefFromVod(
        detail: c.detail,
        item: c.item,
        siteKey: c.siteKey,
        profileId: sourceProfileId,
        externalIds: c.externalIds,
        workVersionId: c.workVersionId,
      );
      expanded.add(
        _ExpandedCandidate(
          candidateIndex: ci,
          siteKey: c.siteKey,
          siteName: c.siteName,
          flag: flag,
          episodeNames: [for (final e in eps) e.name],
          workName: work.name,
          year: work.year,
          type: work.type,
        ),
      );
      workCandidates.add(
        WorkCandidate(work: work, episodes: refs, workKey: workSourceKey(work)),
      );
    }
  }
  if (workCandidates.isEmpty) {
    return const EpisodeContinuationResult(
      status: ContinuationStatus.noCandidate,
      options: [],
      message: '没有可用的其他源选集候选',
    );
  }
  // 可选：按 02C 的推荐顺序重排候选，保持匹配语义不变。
  // 同一站点可能返回多个同名条目且线路名相同：每个展开候选只消费一次，
  // 重复的 siteKey|flag 键依次匹配下一个未使用候选，绝不重复展开。
  if (rankedCandidateOrder != null && rankedCandidateOrder.isNotEmpty) {
    final orderedWork = <WorkCandidate>[];
    final orderedExpanded = <_ExpandedCandidate>[];
    final used = List<bool>.filled(expanded.length, false);
    for (final key in rankedCandidateOrder) {
      for (var i = 0; i < expanded.length; i++) {
        if (used[i]) continue;
        if ('${expanded[i].siteKey}|${expanded[i].flag}' == key) {
          used[i] = true;
          orderedWork.add(workCandidates[i]);
          orderedExpanded.add(expanded[i]);
          break;
        }
      }
    }
    for (var i = 0; i < expanded.length; i++) {
      if (used[i]) continue;
      used[i] = true;
      orderedWork.add(workCandidates[i]);
      orderedExpanded.add(expanded[i]);
    }
    workCandidates
      ..clear()
      ..addAll(orderedWork);
    expanded
      ..clear()
      ..addAll(orderedExpanded);
  }
  final result = matchEpisode(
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
  return _resultFromMatch(
    result,
    siteKeys: [for (final e in expanded) e.siteKey],
    siteNames: [for (final e in expanded) e.siteName],
    flags: [for (final e in expanded) e.flag],
    episodeNames: [for (final e in expanded) e.episodeNames],
    works: [for (final e in expanded) e.workName],
    years: [for (final e in expanded) e.year],
    types: [for (final e in expanded) e.type],
    candidateIndices: [for (final e in expanded) e.candidateIndex],
    positionMs: positionMs,
    isSameSite: false,
  );
}

class _ExpandedCandidate {
  const _ExpandedCandidate({
    required this.candidateIndex,
    required this.siteKey,
    required this.siteName,
    required this.flag,
    required this.episodeNames,
    required this.workName,
    required this.year,
    required this.type,
  });

  final int candidateIndex;
  final String siteKey;
  final String siteName;
  final String flag;
  final List<String> episodeNames;
  final String workName;
  final String year;
  final String type;
}

EpisodeContinuationResult _resultFromMatch(
  EpisodeMatchResult result, {
  required List<String> siteKeys,
  required List<String> siteNames,
  required List<String> flags,
  required List<List<String>> episodeNames,
  required List<String> works,
  required List<String> years,
  required List<String> types,
  List<int>? candidateIndices,
  required int positionMs,
  required bool isSameSite,
  int sameSiteDefaultIndex = -1,
}) {
  final auto = result.decision == MatchDecision.autoSelect;
  const blockingCarryReasons = <MatchReason>{
    MatchReason.versionConflict,
    MatchReason.durationMismatch,
    MatchReason.durationShorterThanPosition,
    MatchReason.negativePosition,
    MatchReason.dateFormatConflict,
    MatchReason.episodeRangeUnsupported,
    MatchReason.episodePartUnsupported,
    MatchReason.episodeMetaMissing,
    MatchReason.legacyEpisodeUnknown,
    MatchReason.seasonMappingMissing,
    MatchReason.episodeNumberMismatch,
    MatchReason.specialVsRegular,
    MatchReason.dateMismatch,
    MatchReason.seasonConflict,
    MatchReason.yearConflict,
    MatchReason.workIdConflict,
    MatchReason.typeConflict,
    MatchReason.titleMismatch,
    MatchReason.humanRejected,
    MatchReason.splitAssociation,
  };
  final blockingCarry = result.reasons.any(blockingCarryReasons.contains);
  final options = <ContinuationOption>[];
  ContinuationOption? chosenOption;
  // 自动选择时 matcher 会给出选中的 work/episode；needsConfirmation 时
  // 保留 matches 里的每个候选下标（含歧义多候选/区间线索），不丢候选。
  final matchList = result.matches;
  for (final m in matchList) {
    if (m.workIndex < 0 || m.workIndex >= flags.length) continue;
    final names = episodeNames[m.workIndex];
    if (m.episodeIndex < 0 || m.episodeIndex >= names.length) continue;
    final isChosen =
        auto &&
        m.workIndex == result.candidateWorkIndex &&
        m.episodeIndex == result.candidateEpisodeIndex;
    final partial = m.partialClue || blockingCarry;
    final manualCarryAllowed = !auto && !partial && positionMs >= 0;
    final option = ContinuationOption(
      candidateIndex:
          candidateIndices != null && m.workIndex < candidateIndices.length
          ? candidateIndices[m.workIndex]
          : m.workIndex,
      siteKey: siteKeys[m.workIndex],
      siteName: siteNames[m.workIndex],
      flag: flags[m.workIndex],
      episodeIndex: m.episodeIndex,
      episodeName: names[m.episodeIndex],
      workName: works[m.workIndex],
      year: years[m.workIndex],
      type: types[m.workIndex],
      match: result,
      suggestedStartMs: auto
          ? (result.suggestedStartMs != null && !m.partialClue
                ? result.suggestedStartMs
                : null)
          : (manualCarryAllowed ? positionMs : null),
      requiresConfirmation: !auto,
      requiresRuntimeTimelineCheck:
          (isChosen && result.requiresRuntimeTimelineCheck) ||
          (manualCarryAllowed && !result.timelineCompatible),
      fromStartOnly: !auto && !manualCarryAllowed,
      reasonCodes: _fixedReasons(result),
    );
    options.add(option);
    if (isChosen) chosenOption = option;
  }
  if (!auto && options.isEmpty && sameSiteDefaultIndex >= 0) {
    final names = episodeNames.isNotEmpty ? episodeNames.first : const [];
    if (sameSiteDefaultIndex < names.length) {
      options.add(
        ContinuationOption(
          siteKey: siteKeys.first,
          siteName: siteNames.first,
          flag: flags.first,
          episodeIndex: sameSiteDefaultIndex,
          episodeName: names[sameSiteDefaultIndex],
          workName: works.first,
          year: years.first,
          type: types.first,
          match: result,
          suggestedStartMs: null,
          requiresConfirmation: true,
          requiresRuntimeTimelineCheck: false,
          fromStartOnly: true,
          reasonCodes: _fixedReasons(result),
        ),
      );
    }
  }
  if (auto && options.isNotEmpty) {
    final chosen =
        chosenOption ??
        options.firstWhere(
          (e) => e.episodeIndex >= 0 && !e.requiresConfirmation,
          orElse: () => options.first,
        );
    return EpisodeContinuationResult(
      status: ContinuationStatus.autoPlay,
      options: options,
      chosen: chosen,
      raw: result,
      message: chosen.requiresRuntimeTimelineCheck
          ? '已定位同一集；将在目标播放器初始化后校验时长/版本再带入进度'
          : '已定位同一集，可自动续播',
    );
  }
  if (options.isNotEmpty) {
    final reasonText = _reasonSummary(result.reasons);
    return EpisodeContinuationResult(
      status: ContinuationStatus.needsConfirmation,
      options: options,
      raw: result,
      message: '无法自动续播：$reasonText。请选择确认线路或从头播放。',
    );
  }
  return EpisodeContinuationResult(
    status: ContinuationStatus.noCandidate,
    options: const [],
    raw: result,
    message: '没有可续播的候选：${_reasonSummary(result.reasons)}',
  );
}

String _reasonSummary(List<MatchReason> reasons) {
  if (reasons.isEmpty) return '缺少同集证据';
  const labels = <MatchReason, String>{
    MatchReason.yearConflict: '年份冲突',
    MatchReason.workIdConflict: '作品 ID 冲突',
    MatchReason.typeConflict: '类型冲突（电影/剧集）',
    MatchReason.titleMismatch: '片名不一致',
    MatchReason.seasonConflict: '季号冲突',
    MatchReason.seasonUnknown: '季号未知，无法确认同一季',
    MatchReason.seasonMappingMissing: '缺少季集映射',
    MatchReason.specialVsRegular: '特典与正片不同',
    MatchReason.episodeRangeUnsupported: '合集/区间无法无损映射',
    MatchReason.episodePartUnsupported: '上下篇无法确认',
    MatchReason.episodeMetaMissing: '缺少可靠集号',
    MatchReason.legacyEpisodeUnknown: '旧记录缺少可靠集身份',
    MatchReason.dateMismatch: '日期不同',
    MatchReason.dateFormatConflict: '同日期格式差异',
    MatchReason.versionConflict: '版本/剪辑不同',
    MatchReason.durationMismatch: '片长明显不同',
    MatchReason.durationShorterThanPosition: '目标时长短于当前进度',
    MatchReason.ambiguousCandidates: '存在多个无法区分的候选',
    MatchReason.workIdentityAmbiguous: '无法区分作品',
    MatchReason.weakTitleOnly: '仅有弱标题证据',
    MatchReason.weakYearMissing: '缺年份证据',
    MatchReason.humanRejected: '已被人工拒绝关联',
    MatchReason.splitAssociation: '已拆分关联',
    MatchReason.subscriptionContextUnknown: '订阅上下文未知',
    MatchReason.negativePosition: '播放位置为负',
  };
  final picks = <String>[];
  for (final r in reasons.take(3)) {
    final label = labels[r];
    if (label != null && !picks.contains(label)) picks.add(label);
  }
  return picks.isEmpty ? '证据不足' : picks.join('、');
}

/// 历史续播/选集面板定位辅助：仅在同站唯一且可信时返回目标下标，
/// 否则返回 null（调用方保留原下标/提示确认，不按旧签名猜测）。
int? locateSameSiteEpisodeIndex({
  required VodDetail detail,
  required String sourceFlag,
  required int sourceIndex,
  required String targetFlag,
  required List<Episode> targetEpisodes,
  String? profileId,
  String? siteKey,
  Map<String, String> externalIds = const {},
}) {
  final r = resolveSameSiteContinuation(
    detail: detail,
    sourceFlag: sourceFlag,
    sourceIndex: sourceIndex,
    targetFlag: targetFlag,
    targetEpisodes: targetEpisodes,
    positionMs: 0,
    profileId: profileId,
    siteKey: siteKey,
    externalIds: externalIds,
  );
  if (r.status == ContinuationStatus.autoPlay && r.chosen != null) {
    return r.chosen!.episodeIndex;
  }
  return null;
}
