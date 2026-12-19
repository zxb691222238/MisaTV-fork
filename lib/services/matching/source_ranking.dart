// 02C 智能选源：搜索中途早校验、线路质量评分、来源/线路屏蔽与画质偏好。
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../models/vod.dart';
import '../diagnostics/play_diagnosis.dart';
import 'episode_matcher.dart' show parseExternalIds;

enum QualityPreference { auto, high1080, uhd4k }

class SourceQualityPrefs {
  const SourceQualityPrefs({
    this.blockedSources = const {},
    this.blockedLines = const {},
    this.blockedSourceKeys = const {},
    this.preferQuality = QualityPreference.auto,
    this.strictQualityFilter = false,
  });

  /// 旧版按站点 key 记录的屏蔽来源（仅默认成员旧数据兼容）。
  final Set<String> blockedSources;

  /// 稳定线路匿名键（`ln-...`，含订阅/站点/线路）。
  final Set<String> blockedLines;

  /// 订阅内稳定来源键（`pv-...`，含订阅上下文；避免同名站点跨订阅串用）。
  final Set<String> blockedSourceKeys;
  final QualityPreference preferQuality;

  /// 默认 false：画质偏好只是排序加分（软偏好）；显式开启后才跳过低于偏好线路。
  final bool strictQualityFilter;

  bool isSourceBlocked(String profileId, String siteKey) =>
      blockedSources.contains(siteKey) ||
      blockedSourceKeys.contains(
        SourceQualityScorer.sourceKeyFor(profileId, siteKey),
      );

  bool isLineBlocked(String profileId, String siteKey, String flag) =>
      blockedLines.contains(
        SourceQualityScorer.lineKeyFor(profileId, siteKey, flag),
      );

  SourceQualityPrefs copyWith({
    Set<String>? blockedSources,
    Set<String>? blockedLines,
    Set<String>? blockedSourceKeys,
    QualityPreference? preferQuality,
    bool? strictQualityFilter,
  }) => SourceQualityPrefs(
    blockedSources: blockedSources ?? this.blockedSources,
    blockedLines: blockedLines ?? this.blockedLines,
    blockedSourceKeys: blockedSourceKeys ?? this.blockedSourceKeys,
    preferQuality: preferQuality ?? this.preferQuality,
    strictQualityFilter: strictQualityFilter ?? this.strictQualityFilter,
  );

  Map<String, dynamic> toJson() => {
    'blockedSources': blockedSources.toList()..sort(),
    'blockedLines': blockedLines.toList()..sort(),
    'blockedSourceKeys': blockedSourceKeys.toList()..sort(),
    'preferQuality': preferQuality.name,
    'strictQualityFilter': strictQualityFilter,
  };

  static SourceQualityPrefs fromJson(Object? raw) {
    if (raw is! Map) return const SourceQualityPrefs();
    final map = Map<String, dynamic>.from(raw);
    final sources = map['blockedSources'];
    final lines = map['blockedLines'];
    final sourceKeys = map['blockedSourceKeys'];
    final prefer = map['preferQuality'];
    return SourceQualityPrefs(
      blockedSources: sources is List
          ? sources.whereType<String>().toSet()
          : const {},
      blockedLines: lines is List
          ? lines.whereType<String>().toSet()
          : const {},
      blockedSourceKeys: sourceKeys is List
          ? sourceKeys.whereType<String>().toSet()
          : const {},
      preferQuality: QualityPreference.values.firstWhere(
        (e) => e.name == prefer,
        orElse: () => QualityPreference.auto,
      ),
      strictQualityFilter: map['strictQualityFilter'] == true,
    );
  }
}

/// 线路屏蔽与画质偏好持久化：按成员隔离；旧 `source_quality_prefs_v1`
/// 仅由默认成员读取/迁移，新成员使用独立键，不广播旧偏好。
class SourceQualityStore {
  static const String storageKey = 'source_quality_prefs_v1';

  static String storageKeyFor(String memberKey) {
    final key = memberKey.trim();
    if (key.isEmpty || key == 'default') return storageKey;
    return '$storageKey.v2.$key';
  }

  static Future<SourceQualityPrefs> load({String memberKey = 'default'}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKeyFor(memberKey));
    if (raw == null || raw.isEmpty) return const SourceQualityPrefs();
    try {
      return SourceQualityPrefs.fromJson(jsonDecode(raw));
    } catch (_) {
      return const SourceQualityPrefs();
    }
  }

  static Future<void> save(
    SourceQualityPrefs prefs, {
    String memberKey = 'default',
  }) async {
    final store = await SharedPreferences.getInstance();
    await store.setString(storageKeyFor(memberKey), jsonEncode(prefs.toJson()));
  }
}

/// 搜索结果清晰度筛选：声明文本 → 预测 → 实际分辨率（实际优先）。
/// 未知项独立成桶；「全部」= 所有条目（含未知），筛选不改变原排序（保留手动排序）。
enum ClarityFilter { all, uhd4k, fhd1080, hd720, smooth, unknown }

ClarityFilter clarityOfText(String text) {
  final t = text.toLowerCase();
  if (RegExp(r'(^|[^0-9])(2160|4k|uhd|hdr|蓝光4k)').hasMatch(t)) {
    return ClarityFilter.uhd4k;
  }
  if (RegExp(r'(^|[^0-9])(1080|蓝光|高清|hd)').hasMatch(t)) {
    return ClarityFilter.fhd1080;
  }
  if (RegExp(r'(^|[^0-9])720').hasMatch(t)) {
    return ClarityFilter.hd720;
  }
  if (RegExp(r'流畅|标清|(^|[^0-9])(480|360|sd)').hasMatch(t)) {
    return ClarityFilter.smooth;
  }
  return ClarityFilter.unknown;
}

class SourceClarityResolution {
  const SourceClarityResolution({
    this.declared = '',
    this.predicted = '',
    this.actual = '',
  });

  final String declared;
  final String predicted;
  final String actual;

  ClarityFilter get bucket {
    for (final text in [actual, predicted, declared]) {
      if (text.trim().isEmpty) continue;
      final b = clarityOfText(text);
      if (b != ClarityFilter.unknown) return b;
    }
    return ClarityFilter.unknown;
  }
}

String clarityFilterLabel(ClarityFilter filter) => switch (filter) {
  ClarityFilter.all => '全部',
  ClarityFilter.uhd4k => '4K',
  ClarityFilter.fhd1080 => '1080P',
  ClarityFilter.hd720 => '720P',
  ClarityFilter.smooth => '流畅',
  ClarityFilter.unknown => '未知',
};

List<VodItem> applyClarityFilter(
  List<VodItem> items,
  ClarityFilter filter, {
  Map<String, SourceClarityResolution> resolutions = const {},
}) {
  if (filter == ClarityFilter.all) return items;
  return [
    for (final item in items)
      if (resolutions['${item.sourceKey}|${item.id}']?.bucket == filter &&
          filter != ClarityFilter.unknown)
        item
      else if (filter == ClarityFilter.unknown &&
          (resolutions['${item.sourceKey}|${item.id}']?.bucket ??
                  SourceClarityResolution(
                    declared: '${item.name} ${item.remarks} ${item.tag}',
                  ).bucket) ==
              ClarityFilter.unknown)
        item
      else if (!resolutions.containsKey('${item.sourceKey}|${item.id}') &&
          filter != ClarityFilter.unknown &&
          clarityOfText('${item.name} ${item.remarks} ${item.tag}') == filter)
        item,
  ];
}

Map<ClarityFilter, int> clarityFilterCounts(
  List<VodItem> items, {
  Map<String, SourceClarityResolution> resolutions = const {},
}) {
  final counts = <ClarityFilter, int>{
    for (final f in ClarityFilter.values) f: 0,
  };
  counts[ClarityFilter.all] = items.length;
  for (final item in items) {
    final res = resolutions['${item.sourceKey}|${item.id}'];
    final bucket =
        res?.bucket ??
        SourceClarityResolution(
          declared: '${item.name} ${item.remarks} ${item.tag}',
        ).bucket;
    counts[bucket] = (counts[bucket] ?? 0) + 1;
  }
  return counts;
}

class SearchAutoVerdict {
  const SearchAutoVerdict({required this.autoEligible, this.reason});

  const SearchAutoVerdict.rejected(this.reason) : autoEligible = false;

  const SearchAutoVerdict.eligible() : autoEligible = true, reason = null;

  final bool autoEligible;
  final String? reason;
}

/// 搜索中途即校验标题/年份/类型/外部作品 ID 的硬冲突。
///
/// 硬冲突项仍出现在普通搜索结果中（不取消其它源搜索），但被标记为
/// 不参与自动换源，避免把同名翻拍/电影当剧集等带入自动流程。
class AutoSwitchSearchFilter {
  AutoSwitchSearchFilter({
    required this.titleKeyOf,
    required this.sourceTitleKey,
    this.sourceYear = '',
    this.sourceType = '',
    this.sourceExternalIds = const {},
  });

  final String Function(String name) titleKeyOf;
  final String sourceTitleKey;
  final String sourceYear;
  final String sourceType;
  final Map<String, String> sourceExternalIds;

  static bool _knownYear(String value) {
    final v = value.trim().toLowerCase();
    return v.isNotEmpty &&
        v != '未知' &&
        v != 'unknown' &&
        v != '不详' &&
        v != 'n/a' &&
        v != '-';
  }

  static int _kind(String type) {
    final t = type.toLowerCase();
    if (t.contains('电影') || t.contains('movie') || t.contains('片')) {
      return 1;
    }
    if (t.contains('剧') ||
        t.contains('series') ||
        t.contains('动漫') ||
        t.contains('动画') ||
        t.contains('番') ||
        t.contains('综艺') ||
        t.contains('variety')) {
      return 2;
    }
    return 0;
  }

  SearchAutoVerdict evaluate(VodItem item) {
    if (sourceTitleKey.isEmpty) return const SearchAutoVerdict.eligible();
    final candidateTitle = titleKeyOf(item.name);
    if (candidateTitle != sourceTitleKey) {
      return const SearchAutoVerdict.rejected('titleMismatch');
    }
    if (_knownYear(sourceYear) && _knownYear(item.year)) {
      if (sourceYear.trim() != item.year.trim()) {
        return const SearchAutoVerdict.rejected('yearConflict');
      }
    }
    final sk = _kind(sourceType);
    final ck = _kind(item.type);
    if (sk != 0 && ck != 0 && sk != ck) {
      return const SearchAutoVerdict.rejected('typeConflict');
    }
    final candidateExternal = parseExternalIds(item.tag);
    for (final entry in sourceExternalIds.entries) {
      final candidate = candidateExternal[entry.key];
      if (candidate != null &&
          candidate.trim().isNotEmpty &&
          entry.value.trim().isNotEmpty &&
          candidate.trim().toLowerCase() != entry.value.trim().toLowerCase()) {
        return const SearchAutoVerdict.rejected('workIdConflict');
      }
    }
    return const SearchAutoVerdict.eligible();
  }
}

class SourceScore {
  const SourceScore({
    required this.siteKey,
    required this.flag,
    required this.lineKey,
    required this.sourceKey,
    required this.score,
    required this.samples,
    required this.success,
    required this.failed,
    required this.cancelled,
    required this.recentFailures,
    required this.successRate,
    required this.avgStartupMs,
    required this.blocked,
    required this.blockedBy,
    required this.notes,
  });

  final String siteKey;
  final String flag;
  final String lineKey;
  final String sourceKey;
  final double score;
  final int samples;
  final int success;
  final int failed;
  final int cancelled;
  final int recentFailures;
  final double? successRate;
  final int? avgStartupMs;
  final bool blocked;
  final String? blockedBy;
  final List<String> notes;

  bool get eligible => !blocked;
}

class SourceQualityScorer {
  static String lineIdentity(String profileId, String siteKey, String flag) =>
      'vod|$profileId|$siteKey|$flag';
  static String sourceIdentity(String profileId, String siteKey) =>
      '$profileId|$siteKey';

  static String lineKeyFor(String profileId, String siteKey, String flag) =>
      PlayDiagnosisRecorder.stableLineKey(
        lineIdentity(profileId, siteKey, flag),
      );

  static String sourceKeyFor(String profileId, String siteKey) =>
      PlayDiagnosisRecorder.stableSourceKey(sourceIdentity(profileId, siteKey));

  /// 仅依据线路近期质量摘要估算评分（设置页展示用，与自动排序同口径成分）。
  static double scoreFromLine(LineQualitySummary? line) {
    var score = 60.0;
    final samples = line?.samples ?? 0;
    final rate = line?.successRate;
    if (samples > 0 && rate != null) {
      final weight = samples >= 5 ? 1.0 : samples / 5.0;
      score += (rate * 45.0 - 20.0) * weight;
      score += ((line?.success ?? 0) - (line?.failed ?? 0)) * 0.5;
    }
    final recentFailures = line?.recentFailureCount ?? 0;
    if (recentFailures > 0) score -= recentFailures * 6.0;
    if (line?.lastFailure != null &&
        line!.lastFailure != DiagnoseFailure.none) {
      score -= 3.0;
    }
    if ((line?.bufferingEvents ?? 0) > 0) {
      score -= (line!.bufferingEvents * 2.0).clamp(0, 8).toDouble();
    }
    return score;
  }

  static int qualityRankOfText(String text) {
    final t = text.toLowerCase();
    if (t.contains('4k') ||
        t.contains('2160') ||
        t.contains('uhd') ||
        t.contains('hdr')) {
      return 4;
    }
    if (t.contains('1080') ||
        t.contains('蓝光') ||
        t.contains('高清') ||
        t.contains('hd')) {
      return 2;
    }
    return 0;
  }

  static SourceScore score({
    required String siteKey,
    required String flag,
    required String profileId,
    String memberKey = 'default',
    PlayDiagnosisRecorder? recorder,
    SourceQualityPrefs prefs = const SourceQualityPrefs(),
    bool sourceHealthy = true,
    String itemQualityText = '',
  }) {
    final rec = recorder ?? PlayDiagnosisRecorder.instance;
    final lineKey = lineKeyFor(profileId, siteKey, flag);
    final sourceKey = sourceKeyFor(profileId, siteKey);
    final stats = rec.recentStats(memberKey: memberKey);
    final line = stats.byLine[lineKey];
    final source = stats.bySource[sourceKey];
    final blockedBySource = prefs.isSourceBlocked(profileId, siteKey);
    final blockedByLine = prefs.blockedLines.contains(lineKey);
    final blocked = blockedBySource || blockedByLine;
    final notes = <String>[];
    var score = 60.0;
    final samples = line?.samples ?? 0;
    final success = line?.success ?? 0;
    final failed = line?.failed ?? 0;
    final cancelled = line?.cancelled ?? 0;
    final rate = line?.successRate;
    if (samples > 0 && rate != null) {
      final weight = samples >= 5 ? 1.0 : samples / 5.0;
      score += (rate * 45.0 - 20.0) * weight;
      score += (success - failed) * 0.5;
      notes.add('线路样本 $samples 成功率 ${(rate * 100).toStringAsFixed(1)}%');
    } else if (source != null && (source.success + source.failed) > 0) {
      final den = source.success + source.failed;
      final rate2 = source.success / den;
      final weight = den >= 5 ? 1.0 : den / 5.0;
      score += (rate2 * 30.0 - 14.0) * weight;
      notes.add('来源样本 $den 成功率 ${(rate2 * 100).toStringAsFixed(0)}%');
    } else {
      notes.add('暂无样本');
    }
    final recentFailures = line?.recentFailureCount ?? 0;
    if (recentFailures > 0) {
      score -= recentFailures * 6.0;
      notes.add('近期失败 $recentFailures 次');
    }
    if (line?.lastFailure != null &&
        line!.lastFailure != DiagnoseFailure.none) {
      score -= 3.0;
    }
    if ((line?.bufferingEvents ?? 0) > 0) {
      score -= (line!.bufferingEvents * 2.0).clamp(0, 8).toDouble();
    }
    if (!sourceHealthy) {
      score -= 15.0;
      notes.add('来源近期失败冷却');
    }
    // 画质偏好：只有明确标记才加分，不从未知文本臆测。
    if (prefs.preferQuality != QualityPreference.auto) {
      final q = qualityRankOfText(itemQualityText);
      if (prefs.preferQuality == QualityPreference.uhd4k) {
        if (q >= 4) {
          score += 12;
          notes.add('4K 偏好匹配');
        } else if (q >= 2) {
          score += 2;
        } else {
          score -= 6;
          notes.add('未标记 4K');
        }
      } else if (prefs.preferQuality == QualityPreference.high1080) {
        if (q >= 2) {
          score += 8;
          notes.add('1080P+ 偏好匹配');
        } else {
          score -= 4;
        }
      }
    }
    return SourceScore(
      siteKey: siteKey,
      flag: flag,
      lineKey: lineKey,
      sourceKey: sourceKey,
      score: blocked ? -1000 : score,
      samples: samples,
      success: success,
      failed: failed,
      cancelled: cancelled,
      recentFailures: recentFailures,
      successRate: rate,
      avgStartupMs: line?.avgStartupMs,
      blocked: blocked,
      blockedBy: blockedBySource ? 'source' : (blockedByLine ? 'line' : null),
      notes: notes,
    );
  }

  /// 确定性排序：分数高优先，同分按 siteKey/flag 字典序，避免输入顺序影响胜负。
  static int compare(SourceScore a, SourceScore b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    final bySite = a.siteKey.compareTo(b.siteKey);
    if (bySite != 0) return bySite;
    return a.flag.compareTo(b.flag);
  }

  static List<String> rankedFlags({
    required List<String> flags,
    required String siteKey,
    required String profileId,
    String memberKey = 'default',
    PlayDiagnosisRecorder? recorder,
    SourceQualityPrefs prefs = const SourceQualityPrefs(),
    bool sourceHealthy = true,
    String itemQualityText = '',
  }) {
    final scores = [
      for (final flag in flags)
        score(
          siteKey: siteKey,
          flag: flag,
          profileId: profileId,
          memberKey: memberKey,
          recorder: recorder,
          prefs: prefs,
          sourceHealthy: sourceHealthy,
          itemQualityText: itemQualityText,
        ),
    ];
    scores.sort(compare);
    return [
      for (final s in scores)
        if (!s.blocked) s.flag,
    ];
  }

  static String qualitySummaryText(SourceScore score) {
    if (score.blocked) {
      return score.blockedBy == 'source' ? '已屏蔽来源，不参与自动选源' : '已屏蔽该线路';
    }
    final rate = score.successRate;
    final parts = <String>[
      '评分 ${score.score.toStringAsFixed(0)}',
      '样本 ${score.samples}',
      if (rate != null) '成功率 ${(rate * 100).toStringAsFixed(0)}%',
      '近期失败 ${score.recentFailures}',
    ];
    return parts.join(' · ');
  }
}
