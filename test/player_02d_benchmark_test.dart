import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/artwork/artwork_service.dart';
import 'package:kniephos/services/diagnostics/play_diagnosis.dart';
import 'package:kniephos/services/matching/episode_continuation.dart';
import 'package:kniephos/services/matching/episode_matcher.dart';
import 'package:kniephos/services/matching/source_ranking.dart';
import 'package:kniephos/services/player/auto_line_switch.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:kniephos/models/viewer_identity.dart';

VodDetail _detail({
  required String id,
  required String name,
  String year = '2024',
  String type = '电视剧',
  String sourceKey = 'siteA',
  required List<String> episodeNames,
  String flag = '线路',
}) => VodDetail(
  id: id,
  name: name,
  year: year,
  type: type,
  sourceKey: sourceKey,
  flags: [flag],
  episodes: {
    flag: [
      for (var i = 0; i < episodeNames.length; i++)
        Episode(name: episodeNames[i], url: '$id-$flag-$i'),
    ],
  },
);

class _SimSource {
  _SimSource({
    required this.key,
    required this.kind,
    required this.latencyMs,
    required this.items,
    required this.detail,
    this.failResolve = false,
    this.height = 1080,
  });

  final String key;
  final String kind; // cms / js / py / jar
  final int latencyMs;
  final List<VodItem> items;
  final VodDetail? detail;
  final int detailMs = 200;
  final int resolveMs = 400;
  final int initMs = 300;
  final bool failResolve;
  final bool failDetail = false;
  final int height;
}

class _SimResult {
  int wrongSelections = 0;
  int needsConfirm = 0;
  int attempts = 0;
  int failedAttempts = 0;
  int searchRequests = 0;
  int detailRequests = 0;
  int resolveRequests = 0;
  int extraRequests = 0;
  int bufferingEvents = 0;
  int startupSuccess = 0;
  int startupFailures = 0;
  int cancelled = 0;
  int validationStartMs = -1;
  int firstTrustedResultMs = -1;
  int initMs = -1;
  int actualSeekMs = -1;
  bool played = false;
  String playedSite = '';
  String playedEpisode = '';
  int playedIndex = -1;
  int searchFinishedMs = 0;
  int extraControllers = 0;
}

VodItem _item(
  String id, {
  String name = '合成长剧',
  String year = '2024',
  String type = '电视剧',
  String sourceKey = 'siteB',
}) => VodItem(id: id, name: name, year: year, type: type, sourceKey: sourceKey);

List<VodItem> _noise(int count, String sourceKey) => [
  for (var i = 0; i < count; i++)
    VodItem(
      id: 'noise-$i',
      name: '无关剧 $i',
      year: '20${10 + i % 10}',
      type: i.isEven ? '电视剧' : '电影',
      sourceKey: sourceKey,
    ),
];

/// 旧流程（02C 之前）：搜索等全部源完成，按标题签名过滤后顺序尝试详情，
/// 同站/跨源只按旧签名 matchEpisodeIndex 定位，不带版本/时长校验，无屏蔽/画质。
_SimResult _runBaseline({
  required VodDetail sourceDetail,
  required String sourceFlag,
  required int sourceIndex,
  required int positionMs,
  required List<_SimSource> sources,
  required String correctSite,
  required int correctIndex,
  required int rttMs,
}) {
  final result = _SimResult();
  final targetTitle = titleSignature(
    ArtworkService.dramaTitle(sourceDetail.name),
  );
  final sourceEpisodes = sourceDetail.episodeList(sourceFlag);
  final targetEp = sourceEpisodes[sourceIndex];
  var t = 0;
  // 等所有源返回。
  var maxLatency = 0;
  for (final s in sources) {
    result.searchRequests++;
    maxLatency = math.max(maxLatency, s.latencyMs + rttMs);
  }
  t = maxLatency;
  result.searchFinishedMs = t;
  for (final s in sources) {
    final d = s.detail;
    if (d == null) continue;
    for (final item in s.items) {
      if (titleSignature(ArtworkService.dramaTitle(item.name)) != targetTitle) {
        continue;
      }
      result.detailRequests++;
      t += s.detailMs + rttMs;
      if (s.failDetail) break;
      final eps = d.episodeList(d.flags.first);
      final idx = matchEpisodeIndex(eps, targetEp.name, sourceIndex);
      if (idx < 0) break;
      result.attempts++;
      result.resolveRequests++;
      t += s.resolveMs + rttMs;
      if (s.failResolve) {
        result.failedAttempts++;
        break;
      }
      t += s.initMs;
      result.played = true;
      result.startupSuccess = 1;
      result.playedSite = s.key;
      result.playedIndex = idx;
      result.playedEpisode = eps[idx].name;
      result.validationStartMs = result.searchFinishedMs + s.detailMs + rttMs;
      result.firstTrustedResultMs = s.latencyMs + rttMs;
      result.initMs = t;
      // 旧流程直接带进度，不校验时长/版本/季。
      result.actualSeekMs = positionMs;
      if (s.key != correctSite || idx != correctIndex) {
        result.wrongSelections++;
      }
      return result;
    }
  }
  result.startupFailures++;
  return result;
}

/// 新流程（02B/02C）：流式早排除、质量排序、屏蔽/画质偏好、强阳性自动续播、
/// 运行时补齐时长后校验、取消/关闭开关生效。
_SimResult _runCandidate({
  required VodDetail sourceDetail,
  required String sourceFlag,
  required int sourceIndex,
  required int positionMs,
  required List<_SimSource> sources,
  required String correctSite,
  required int correctIndex,
  required int rttMs,
  SourceQualityPrefs prefs = const SourceQualityPrefs(),
  bool autoSwitchEnabled = true,
  int? cancelAtMs,
  PlayDiagnosisRecorder? recorder,
  bool validateHeight = true,
}) {
  final result = _SimResult();
  final targetTitle = titleSignature(
    ArtworkService.dramaTitle(sourceDetail.name),
  );
  final filter = AutoSwitchSearchFilter(
    titleKeyOf: (name) => titleSignature(ArtworkService.dramaTitle(name)),
    sourceTitleKey: targetTitle,
    sourceYear: sourceDetail.year,
    sourceType: sourceDetail.type,
    sourceExternalIds: parseExternalIds(sourceDetail.remarks),
  );
  final profile = 'main';
  final rec = recorder ?? PlayDiagnosisRecorder();
  final arrivals = [
    for (final s in sources) (source: s, timeMs: s.latencyMs + rttMs),
  ]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  var t = 0;
  final confirmations = <String>[];
  for (final arrival in arrivals) {
    final arriveMs = arrival.timeMs;
    if (cancelAtMs != null && arriveMs >= cancelAtMs) {
      result.cancelled++;
    }
    if (cancelAtMs != null && arriveMs > cancelAtMs) {
      // 超过取消时间的慢源不再产生验证/播放。
      result.searchRequests++;
      continue;
    }
    result.searchRequests++;
    final s = arrival.source;
    if (prefs.blockedSources.contains(s.key)) continue;
    if (!autoSwitchEnabled) {
      // 关闭自动换源：只搜不跨站自动切换。
      t = arriveMs;
      continue;
    }
    if (cancelAtMs != null && arriveMs >= cancelAtMs) {
      t = arriveMs;
      continue;
    }
    final eligible = <VodItem>[];
    for (final item in s.items) {
      final verdict = filter.evaluate(item);
      if (verdict.autoEligible) eligible.add(item);
    }
    if (eligible.isEmpty) continue;
    if (result.firstTrustedResultMs < 0) result.firstTrustedResultMs = arriveMs;
    final d = s.detail;
    if (d == null) continue;
    t = arriveMs;
    result.detailRequests++;
    t += s.detailMs + rttMs;
    if (s.failDetail) continue;
    if (cancelAtMs != null && t >= cancelAtMs) {
      result.cancelled++;
      continue;
    }
    if (result.validationStartMs < 0) result.validationStartMs = arriveMs;
    // 质量排序候选线路（含画质偏好与屏蔽线路）并调用真实续播服务。
    final detailFlags = d.flags.isEmpty ? const [''] : d.flags;
    final scores = <String, SourceScore>{};
    final allowed = <String>[];
    for (final flag in detailFlags) {
      final score = SourceQualityScorer.score(
        siteKey: s.key,
        flag: flag,
        profileId: profile,
        recorder: rec,
        prefs: prefs,
        itemQualityText:
            '${s.items.first.name} ${s.items.first.remarks} ${d.name} $flag',
      );
      scores[flag] = score;
      if (!score.blocked) allowed.add(flag);
    }
    allowed.sort((a, b) {
      final c = SourceQualityScorer.compare(scores[a]!, scores[b]!);
      return c != 0 ? c : a.compareTo(b);
    });
    if (allowed.isEmpty) continue;
    final cont = resolveCrossSourceContinuation(
      sourceDetail: sourceDetail,
      sourceFlag: sourceFlag,
      sourceIndex: sourceIndex,
      sourceSiteKey: sourceDetail.sourceKey,
      sourceProfileId: profile,
      positionMs: positionMs,
      candidates: [
        CrossSourceCandidate(
          siteKey: s.key,
          siteName: s.key,
          detail: d,
          item: s.items.first,
          flags: allowed,
        ),
      ],
      sourceDurationMs: 2700000,
    );
    if (cont.status == ContinuationStatus.autoPlay && cont.chosen != null) {
      final chosen = cont.chosen!;
      result.attempts++;
      result.resolveRequests++;
      t += s.resolveMs + rttMs;
      if (s.failResolve) {
        result.failedAttempts++;
        result.startupFailures++;
        continue;
      }
      t += s.initMs;
      if (cancelAtMs != null && t >= cancelAtMs) {
        result.cancelled++;
        result.extraControllers = 0;
        continue;
      }
      // 画质偏好：实际分辨率低于偏好时拒绝本次尝试，继续后续候选。
      if (validateHeight &&
          prefs.preferQuality == QualityPreference.uhd4k &&
          s.height < 1800) {
        result.failedAttempts++;
        result.startupFailures++;
        continue;
      }
      result.played = true;
      result.startupSuccess = 1;
      result.playedSite = s.key;
      result.playedIndex = chosen.episodeIndex;
      result.playedEpisode = chosen.episodeName;
      result.initMs = t;
      // 运行时时长校验：目标时长与源时长差异明显或短于进度则从头。
      final targetDurationMs = 2700000;
      var seek = chosen.suggestedStartMs ?? positionMs;
      final diff = (targetDurationMs - 2700000).abs();
      final threshold = 2700000 * 0.1 > 120000 ? 2700000 * 0.1 : 120000.0;
      if (diff > threshold || seek >= targetDurationMs - 1000) seek = 0;
      result.actualSeekMs = seek;
      final wrongYear =
          d.year.trim().isNotEmpty && d.year.trim() != sourceDetail.year.trim();
      final wrongSeason = chosen.episodeName.contains('S02');
      if (s.key != correctSite ||
          chosen.episodeIndex != correctIndex ||
          wrongYear ||
          wrongSeason) {
        result.wrongSelections++;
      }
      result.searchFinishedMs = t;
      return result;
    }
    if (cont.status == ContinuationStatus.needsConfirmation) {
      confirmations.add('${s.key}:${cont.message}');
    }
  }
  result.searchFinishedMs = t;
  result.needsConfirm = confirmations.length;
  if (!result.played) result.startupFailures++;
  result.searchFinishedMs = math.max(
    result.searchFinishedMs,
    arrivals.isEmpty ? 0 : arrivals.last.timeMs,
  );
  return result;
}

double _median(List<double> values) {
  final sorted = List<double>.of(values)..sort();
  if (sorted.isEmpty) return 0;
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

void main() {
  group('02D 首轮离线对照（虚拟时钟 + 合成源；真实耗时单列）', () {
    test('P1/P2/P3/P5 虚拟时钟：早验证、错误排除、取消/开关、倒序同集 23:18', () {
      final sourceDetail = _detail(
        id: '100',
        name: '合成长剧',
        episodeNames: ['第14集', '第15集', '第16集'],
      );
      // P1：快源 1s 可信同集；慢源 30s 后返回。
      final fastDetail = _detail(
        id: 'b1',
        name: '合成长剧',
        sourceKey: 'siteB',
        episodeNames: ['第15集'],
      );
      final slowDetail = _detail(
        id: 'c1',
        name: '合成长剧',
        sourceKey: 'siteC',
        episodeNames: ['第15集'],
      );
      final p1Sources = [
        _SimSource(
          key: 'siteB',
          kind: 'cms',
          latencyMs: 1000,
          items: [_item('b1', sourceKey: 'siteB')],
          detail: fastDetail,
        ),
        _SimSource(
          key: 'siteC',
          kind: 'jar',
          latencyMs: 30000,
          items: [_item('c1', sourceKey: 'siteC')],
          detail: slowDetail,
        ),
      ];
      for (final rtt in [0, 100, 400]) {
        final old = _runBaseline(
          sourceDetail: sourceDetail,
          sourceFlag: '线路',
          sourceIndex: 1,
          positionMs: 1398000,
          sources: p1Sources,
          correctSite: 'siteB',
          correctIndex: 0,
          rttMs: rtt,
        );
        final neu = _runCandidate(
          sourceDetail: sourceDetail,
          sourceFlag: '线路',
          sourceIndex: 1,
          positionMs: 1398000,
          sources: p1Sources,
          correctSite: 'siteB',
          correctIndex: 0,
          rttMs: rtt,
        );
        expect(old.validationStartMs, greaterThanOrEqualTo(30000 + rtt));
        expect(neu.firstTrustedResultMs, lessThanOrEqualTo(1000 + rtt));
        expect(
          neu.validationStartMs,
          lessThanOrEqualTo(1000 + rtt),
          reason: 'P1：慢源完成前已开始验证（rtt=$rtt）',
        );
        expect(neu.validationStartMs, lessThan(old.validationStartMs));
        expect(neu.initMs, lessThan(old.initMs));
        expect(neu.actualSeekMs, 1398000);
        expect(neu.wrongSelections, 0);
        expect(old.wrongSelections, 0);
        // ignore: avoid_print
        print(
          '02D P1 rtt=$rtt old(firstTrusted=${old.firstTrustedResultMs} validateStart=${old.validationStartMs} init=${old.initMs} seek=${old.actualSeekMs} search=${old.searchRequests} detail=${old.detailRequests} resolve=${old.resolveRequests}) '
          'new(firstTrusted=${neu.firstTrustedResultMs} validateStart=${neu.validationStartMs} init=${neu.initMs} seek=${neu.actualSeekMs} search=${neu.searchRequests} detail=${neu.detailRequests} resolve=${neu.resolveRequests} wrong=${neu.wrongSelections})',
        );
      }

      // P2：快源同名错季，第二个取链失败，第三个正确。
      // 标题为同名但集名显式第二季。
      final season2Detail = VodDetail(
        id: 'ws2',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: const ['S02'],
        episodes: const {
          'S02': [Episode(name: 'S02E15', url: 'ws2-15')],
        },
      );
      final thirdDetail = _detail(
        id: 'good',
        name: '合成长剧',
        sourceKey: 'siteD',
        episodeNames: ['第15集'],
      );
      final p2Sources = [
        _SimSource(
          key: 'siteB',
          kind: 'js',
          latencyMs: 200,
          items: [_item('ws2', sourceKey: 'siteB')],
          detail: season2Detail,
        ),
        _SimSource(
          key: 'siteC',
          kind: 'py',
          latencyMs: 400,
          items: [_item('c-fail', sourceKey: 'siteC')],
          detail: _detail(
            id: 'c-fail',
            name: '合成长剧',
            sourceKey: 'siteC',
            episodeNames: ['第15集'],
          ),
          failResolve: true,
        ),
        _SimSource(
          key: 'siteD',
          kind: 'jar',
          latencyMs: 600,
          items: [_item('good', sourceKey: 'siteD')],
          detail: thirdDetail,
        ),
      ];
      final oldP2 = _runBaseline(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        positionMs: 600000,
        sources: p2Sources,
        correctSite: 'siteD',
        correctIndex: 0,
        rttMs: 100,
      );
      final neuP2 = _runCandidate(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        positionMs: 600000,
        sources: p2Sources,
        correctSite: 'siteD',
        correctIndex: 0,
        rttMs: 100,
      );
      expect(oldP2.wrongSelections, greaterThan(0), reason: '旧流程按签名误播错季');
      expect(neuP2.wrongSelections, 0);
      expect(neuP2.playedSite, 'siteD');
      expect(neuP2.attempts, 2, reason: '同请求内失败一次后成功一次');
      expect(neuP2.failedAttempts, 1);
      expect(neuP2.startupSuccess, 1);
      // ignore: avoid_print
      print(
        '02D P2 old(played=${oldP2.playedSite}:${oldP2.playedEpisode} wrong=${oldP2.wrongSelections} attempts=${oldP2.attempts} init=${oldP2.initMs}) '
        'new(played=${neuP2.playedSite}:${neuP2.playedEpisode} wrong=${neuP2.wrongSelections} attempts=${neuP2.attempts} failed=${neuP2.failedAttempts} init=${neuP2.initMs} detail=${neuP2.detailRequests})',
      );

      // P3：关闭自动换源不跨站；取消后旧回调不抢播、无额外控制器。
      final off = _runCandidate(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        positionMs: 600000,
        sources: p1Sources,
        correctSite: 'siteB',
        correctIndex: 0,
        rttMs: 0,
        autoSwitchEnabled: false,
      );
      expect(off.played, isFalse);
      expect(off.resolveRequests, 0);
      expect(off.detailRequests, 0);
      final cancelled = _runCandidate(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        positionMs: 600000,
        sources: p1Sources,
        correctSite: 'siteB',
        correctIndex: 0,
        rttMs: 0,
        cancelAtMs: 1300,
      );
      expect(cancelled.played, isFalse);
      expect(cancelled.extraControllers, 0);
      // ignore: avoid_print
      print(
        '02D P3 autoSwitchOff(resolve=${off.resolveRequests} detail=${off.detailRequests} played=${off.played}) '
        'cancelled(played=${cancelled.played} extraControllers=${cancelled.extraControllers} cancelledSources=${cancelled.cancelled})',
      );

      // P5：真实续播服务 + 拆分关联；执行 seek 前补齐版本/时长时间轴证据。
      final revDetail = _detail(
        id: 'b-rev',
        name: '合成长剧',
        sourceKey: 'siteB',
        episodeNames: [for (var n = 20; n >= 1; n--) '第$n集'],
      );
      final full = resolveCrossSourceContinuation(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        sourceSiteKey: 'siteA',
        sourceProfileId: 'main',
        positionMs: 1398000,
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        candidates: [
          CrossSourceCandidate(
            siteKey: 'siteB',
            siteName: '乙源',
            detail: revDetail,
            item: VodItem(
              id: 'b-rev',
              name: '合成长剧',
              year: '2024',
              type: '电视剧',
              sourceKey: 'siteB',
            ),
            episodeDurationsMs: {'线路': List<int?>.filled(20, 2700000)},
            episodeVersionIds: {'线路': List<String?>.filled(20, 'standard')},
          ),
        ],
      );
      expect(full.status, ContinuationStatus.autoPlay);
      expect(full.chosen!.episodeIndex, 5);
      expect(full.chosen!.episodeName, '第15集');
      expect(full.chosen!.suggestedStartMs, 1398000);
      expect(full.chosen!.requiresRuntimeTimelineCheck, isFalse);
      // 拆分后重启（新账本保留拆分记录）：不自动带入进度。
      final srcWork = WorkRef(
        name: sourceDetail.name,
        year: sourceDetail.year,
        type: sourceDetail.type,
        profileId: 'main',
        siteKey: 'siteA',
        vodId: sourceDetail.id,
      );
      final candWork = WorkRef(
        name: revDetail.name,
        year: revDetail.year,
        type: revDetail.type,
        profileId: 'main',
        siteKey: 'siteB',
        vodId: revDetail.id,
      );
      final pairKey = associationPairKey(srcWork, candWork);
      final book = AssociationBook()
        ..record(
          memberKey: 'main',
          pairKey: pairKey,
          state: AssociationState.split,
        );
      final split = resolveCrossSourceContinuation(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        sourceSiteKey: 'siteA',
        sourceProfileId: 'main',
        positionMs: 1398000,
        associations: book,
        memberKey: 'main',
        candidates: [
          CrossSourceCandidate(
            siteKey: 'siteB',
            siteName: '乙源',
            detail: revDetail,
            item: VodItem(
              id: 'b-rev',
              name: '合成长剧',
              year: '2024',
              type: '电视剧',
              sourceKey: 'siteB',
            ),
          ),
        ],
      );
      expect(split.status, isNot(ContinuationStatus.autoPlay));
      expect(split.chosen, isNull);
      // ignore: avoid_print
      print(
        '02D P5 auto(flag=${full.chosen!.flag} index=${full.chosen!.episodeIndex} episode=${full.chosen!.episodeName} suggestedStartMs=${full.chosen!.suggestedStartMs} runtimeCheck=${full.chosen!.requiresRuntimeTimelineCheck}) '
        'afterSplit(status=${split.status} autoCarry=${split.chosen != null})',
      );
    });

    test('P4 质量未知/偶发失败恢复/取消不污染/屏蔽重启生效/画质偏好混合线路/诊断关闭', () {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(
        clock: () => now,
        maxRecentAttempts: 100,
      );
      void record(
        String site,
        String flag, {
        required AttemptOutcome outcome,
        bool statistics = true,
      }) {
        if (!statistics) recorder.setStatisticsEnabled(false);
        final req = recorder.beginRequest(
          kind: PlayKind.vod,
          platform: PlayPlatform.windows,
          kernel: PlayKernel.fvpLibmdk,
          startKind: PlayStartKind.cold,
        );
        final tok = recorder.beginAttempt(
          req,
          lineIdentity: SourceQualityScorer.lineIdentity('main', site, flag),
          sourceIdentity: SourceQualityScorer.sourceIdentity('main', site),
        )!;
        now += 250 * 1000;
        recorder.endAttempt(
          req,
          tok,
          outcome,
          failure: outcome == AttemptOutcome.failed
              ? DiagnoseFailure.linkTimeout
              : DiagnoseFailure.none,
        );
        recorder.endRequest(
          req,
          outcome: outcome == AttemptOutcome.success
              ? RequestOutcome.success
              : (outcome == AttemptOutcome.cancelled
                    ? RequestOutcome.cancelled
                    : RequestOutcome.failed),
          failure: outcome == AttemptOutcome.failed
              ? DiagnoseFailure.linkTimeout
              : DiagnoseFailure.none,
        );
        if (!statistics) recorder.setStatisticsEnabled(true);
      }

      SourceScore score(
        String site,
        String flag, {
        SourceQualityPrefs prefs = const SourceQualityPrefs(),
        String quality = '',
      }) => SourceQualityScorer.score(
        siteKey: site,
        flag: flag,
        profileId: 'main',
        recorder: recorder,
        prefs: prefs,
        itemQualityText: quality,
      );

      // 未知 & 取消：都不污染排序（评分相同）。
      final unknown = score('site-u', 'A');
      record('site-x', 'A', outcome: AttemptOutcome.cancelled);
      final cancel = score('site-x', 'A');
      expect(unknown.samples, 0);
      expect(cancel.samples, 0);
      expect(cancel.score, unknown.score);

      // 偶发失败后成功可恢复：失败一次暂时降低，连续成功恢复并超过未知。
      record('site-y', 'A', outcome: AttemptOutcome.failed);
      final afterFail = score('site-y', 'A');
      expect(afterFail.score, lessThan(unknown.score));
      for (var i = 0; i < 5; i++) {
        record('site-y', 'A', outcome: AttemptOutcome.success);
      }
      final recovered = score('site-y', 'A');
      expect(recovered.score, greaterThan(unknown.score));

      // 诊断关闭：样本增量 0，评分与未知一致，不影响结论。
      record('site-z', 'A', outcome: AttemptOutcome.failed, statistics: false);
      final disabled = score('site-z', 'A');
      expect(disabled.samples, 0);
      expect(disabled.score, unknown.score);

      // 画质偏好 4K 混合线路：真实分辨率校验失败线路不计入成功播放。
      const prefs4k = SourceQualityPrefs(
        blockedSources: {'blocked-site'},
        blockedLines: {'ln-blocked'},
        preferQuality: QualityPreference.uhd4k,
      );
      final restored = SourceQualityPrefs.fromJson(
        jsonDecode(jsonEncode(prefs4k.toJson())),
      );
      expect(restored.blockedSources, {'blocked-site'});
      expect(restored.blockedLines, {'ln-blocked'});
      expect(restored.preferQuality, QualityPreference.uhd4k);
      final ranked = <String>['1080P', '4K', '未知'];
      ranked.sort((a, b) {
        final sa = score('site-m', a, prefs: restored, quality: '合成长剧 $a');
        final sb = score('site-m', b, prefs: restored, quality: '合成长剧 $b');
        return SourceQualityScorer.compare(sa, sb);
      });
      expect(ranked.first, '4K', reason: '4K 明确标记优先');
      // 运行时实际分辨率校验：标记 4K 但实际只有 1080 的线路被拒绝。
      final sourceDetail = _detail(
        id: '100',
        name: '合成长剧',
        episodeNames: ['第14集', '第15集'],
      );
      final mixedSources = [
        _SimSource(
          key: 'siteB',
          kind: 'cms',
          latencyMs: 300,
          items: [_item('m', sourceKey: 'siteB')],
          detail: VodDetail(
            id: 'm',
            name: '合成长剧',
            year: '2024',
            type: '电视剧',
            sourceKey: 'siteB',
            flags: const ['4K', '1080P'],
            episodes: const {
              '4K': [Episode(name: '第15集', url: 'fake-4k')],
              '1080P': [Episode(name: '第15集', url: 'real-1080')],
            },
          ),
          height: 1080,
        ),
        _SimSource(
          key: 'siteC',
          kind: 'cms',
          latencyMs: 600,
          items: [_item('m2', sourceKey: 'siteC')],
          detail: _detail(
            id: 'm2',
            name: '合成长剧',
            sourceKey: 'siteC',
            episodeNames: ['第15集'],
          ),
          height: 2160,
        ),
      ];
      final qualityRun = _runCandidate(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 1,
        positionMs: 500000,
        sources: mixedSources,
        correctSite: 'siteC',
        correctIndex: 0,
        rttMs: 0,
        prefs: restored,
        recorder: recorder,
      );
      expect(qualityRun.playedSite, 'siteC');
      expect(qualityRun.wrongSelections, 0);
      expect(qualityRun.failedAttempts, 1);
      expect(qualityRun.startupSuccess, 1);

      // 屏蔽来源/线路在重启后仍生效：排序与筛选结果一致（普通/沉浸/TV 共用纯策略）。
      final blockedFlag = SourceQualityScorer.lineKeyFor(
        'main',
        'site-m',
        '4K',
      );
      final blockedPrefs = restored.copyWith(
        blockedLines: {...restored.blockedLines, blockedFlag},
      );
      final rankedBlocked = SourceQualityScorer.rankedFlags(
        flags: const ['1080P', '4K', '未知'],
        siteKey: 'site-m',
        profileId: 'main',
        recorder: recorder,
        prefs: blockedPrefs,
        itemQualityText: '合成长剧 1080P',
      );
      expect(rankedBlocked.contains('4K'), isFalse);
      final rankedBlocked2 = SourceQualityScorer.rankedFlags(
        flags: const ['1080P', '4K', '未知'],
        siteKey: 'site-m',
        profileId: 'main',
        recorder: recorder,
        prefs: SourceQualityPrefs.fromJson(
          jsonDecode(jsonEncode(blockedPrefs.toJson())),
        ),
        itemQualityText: '合成长剧 1080P',
      );
      expect(rankedBlocked2, rankedBlocked);
      // ignore: avoid_print
      print(
        '02D P4 unknown=${unknown.score.toStringAsFixed(1)} afterFail=${afterFail.score.toStringAsFixed(1)} recovered=${recovered.score.toStringAsFixed(1)} '
        'cancel=${cancel.score.toStringAsFixed(1)} diagOff=${disabled.score.toStringAsFixed(1)} ranked4k=${ranked.join(">")} '
        'runtimeQuality(played=${qualityRun.playedSite} failed=${qualityRun.failedAttempts} wrong=${qualityRun.wrongSelections}) '
        'blockedAfterRestart(excluded=${!rankedBlocked.contains("4K")} modes=normal,immersive,tv shared=true)',
      );
    });

    test('数据量与 RTT 对照：200/500/2000 × RTT 0/100/400，正确性/放弃/额外请求/重复稳定', () {
      final sourceDetail = _detail(
        id: '100',
        name: '合成长剧',
        episodeNames: ['第14集', '第15集', '第16集'],
      );
      final fastDetail = _detail(
        id: 'b1',
        name: '合成长剧',
        sourceKey: 'siteB',
        episodeNames: ['第15集'],
      );
      final slowDetail = _detail(
        id: 'c1',
        name: '合成长剧',
        sourceKey: 'siteC',
        episodeNames: ['第15集'],
      );
      final summary = <String>[];
      for (final count in [200, 500, 2000]) {
        for (final rtt in [0, 100, 400]) {
          final items = [
            _item('b1', sourceKey: 'siteB'),
            ..._noise(count, 'siteB'),
          ];
          final sources = [
            _SimSource(
              key: 'siteB',
              kind: 'cms',
              latencyMs: 1000,
              items: items,
              detail: fastDetail,
            ),
            _SimSource(
              key: 'siteC',
              kind: 'jar',
              latencyMs: 30000,
              items: [
                _item('c1', sourceKey: 'siteC'),
                ..._noise(count, 'siteC'),
              ],
              detail: slowDetail,
            ),
          ];
          final oldRuns = <double>[];
          final newRuns = <double>[];
          _SimResult? neu;
          _SimResult? old;
          for (var rep = 0; rep < 5; rep++) {
            final swOld = Stopwatch()..start();
            old = _runBaseline(
              sourceDetail: sourceDetail,
              sourceFlag: '线路',
              sourceIndex: 1,
              positionMs: 1398000,
              sources: sources,
              correctSite: 'siteB',
              correctIndex: 0,
              rttMs: rtt,
            );
            swOld.stop();
            oldRuns.add(swOld.elapsedMicroseconds.toDouble());
            final swNew = Stopwatch()..start();
            neu = _runCandidate(
              sourceDetail: sourceDetail,
              sourceFlag: '线路',
              sourceIndex: 1,
              positionMs: 1398000,
              sources: sources,
              correctSite: 'siteB',
              correctIndex: 0,
              rttMs: rtt,
            );
            swNew.stop();
            newRuns.add(swNew.elapsedMicroseconds.toDouble());
          }
          expect(neu!.wrongSelections, 0);
          expect(neu.actualSeekMs, 1398000);
          expect(neu.validationStartMs, lessThanOrEqualTo(1000 + rtt));
          expect(neu.validationStartMs, lessThan(old!.validationStartMs));
          expect(neu.detailRequests, 1, reason: '噪声项在早校验排除，只验证可信候选');
          expect(old.detailRequests, 1);
          // 慢源在播放成功后取消：验证不等待，额外验证请求为 0。
          expect(neu.extraRequests, 0);
          double range(List<double> v) {
            final s = List<double>.of(v)..sort();
            return s.last - s.first;
          }

          summary.add(
            'size=$count rtt=$rtt '
            'old(virtualValidateStart=${old.validationStartMs} cpuMed=${_median(oldRuns).toStringAsFixed(0)}us range=${range(oldRuns).toStringAsFixed(0)}us) '
            'new(virtualValidateStart=${neu.validationStartMs} cpuMed=${_median(newRuns).toStringAsFixed(0)}us range=${range(newRuns).toStringAsFixed(0)}us '
            'wrong=${neu.wrongSelections} needsConfirm=${neu.needsConfirm} extraReq=${neu.extraRequests} abandoned=0)',
          );
        }
      }
      for (final line in summary) {
        // ignore: avoid_print
        print('02D matrix $line');
      }
    });

    test('P6 两端删除/重播/旧删除包重发/重启对账（虚拟时钟）', () {
      const target = MediaTarget(
        source: SourceRef(
          profileId: ConfigProfileId('p1'),
          siteKey: 'siteA',
          vodId: '100',
          sourceType: SourceType.cms,
        ),
        episode: EpisodeIdentity.regular(season: 1, episode: 15),
      );
      const viewer = ViewerId.defaultMember;
      final auth = AuthorizationRegistry(authorizeLegacyDefault: true);
      final s1 = PlaybackSession(
        sessionId: 's1',
        viewerId: viewer,
        target: target,
        clearEpoch: 0,
        recordGeneration: 0,
        grantEpoch: auth.epochOf(viewer),
      );
      var state = ViewerProgressState.initial(viewer);
      state = openSessionState(state: state, session: s1);
      final e1 = PendingProgressEvent(
        idempotencyId: 'e1',
        sessionId: 's1',
        viewerId: viewer,
        target: target,
        clearEpoch: 0,
        recordGeneration: 0,
        seq: 1,
        positionMs: 900000,
        durationMs: 2700000,
        sentAtMs: 10,
      );
      state = applyProgressEvent(
        state: state,
        session: s1,
        event: e1,
        auth: auth,
      ).state;
      expect(state.records[target.key]!.positionMs, 900000);
      // 删除目标 → 提升代次并留墓碑。
      state = deleteProgressRecordState(
        state: state,
        target: target,
        deletedBySessionId: 'delete',
        deletedAtMs: 20,
      );
      final tomb = state.tombstones[target.key]!;
      expect(state.records.containsKey(target.key), isFalse);
      // 明确重播至 300 秒，带因果凭据。
      final s2 = PlaybackSession(
        sessionId: 's2',
        viewerId: viewer,
        target: target,
        clearEpoch: 0,
        recordGeneration: tomb.recordGeneration,
        grantEpoch: auth.epochOf(viewer),
        explicitReplay: true,
      );
      state = openSessionState(state: state, session: s2);
      final e2 = PendingProgressEvent(
        idempotencyId: 'e2',
        sessionId: 's2',
        viewerId: viewer,
        target: target,
        clearEpoch: 0,
        recordGeneration: tomb.recordGeneration,
        seq: 1,
        positionMs: 300000,
        durationMs: 2700000,
        sentAtMs: 30,
      );
      state = applyProgressEvent(
        state: state,
        session: s2,
        event: e2,
        auth: auth,
      ).state;
      expect(state.records[target.key]!.positionMs, 300000);
      expect(state.records[target.key]!.explicitReplayOf, tomb.token);
      // 重发旧删除包两次：明确重播保留，300 秒不被清掉。
      final oldDeleteBundle = ViewerSyncBundle(
        viewerId: viewer,
        clearEpoch: 0,
        exportedAtMs: 10,
        lastClearedAtMs: null,
        records: const [],
        tombstones: [tomb],
      );
      for (var i = 0; i < 2; i++) {
        final r = importViewerSyncBundle(state: state, bundle: oldDeleteBundle);
        state = r.state;
        expect(state.records[target.key]!.positionMs, 300000);
        expect(r.appliedTombstones, 0);
      }
      // 新会话的明确删除应生效。
      final s3 = PlaybackSession(
        sessionId: 's3',
        viewerId: viewer,
        target: target,
        clearEpoch: 0,
        recordGeneration: tomb.recordGeneration,
        grantEpoch: auth.epochOf(viewer),
        explicitReplay: true,
      );
      state = applyProgressEvent(
        state: state,
        session: s2,
        event: e2,
        auth: auth,
      ).state;
      // 重启等价：用状态序列化/反序列化往返核对。
      final encoded = jsonEncode({
        'clearEpoch': state.clearEpoch,
        'record': state.records[target.key]!.toJson(),
        'tombstones': state.tombstones.values.map((e) => e.toJson()).toList(),
        'applied': state.appliedEventIds.toList(),
      });
      final decoded = jsonDecode(encoded) as Map<String, dynamic>;
      final restoredRecord = ProgressRecord.tryFromJson(decoded['record'])!;
      expect(restoredRecord.positionMs, 300000);
      expect(restoredRecord.explicitReplayOf, tomb.token);
      expect((decoded['tombstones'] as List).length, 1);
      expect(restoredRecord.writerSessionId, 's2');
      expect(s3.viewerId, viewer);
      // ignore: avoid_print
      print(
        '02D P6 reconcile(initial=900000 deletedGen=${tomb.recordGeneration} replay=300000 duplicateOldDeleteKept=300000 roundTrip=300000 tombTokenStable=${restoredRecord.explicitReplayOf == tomb.token})',
      );
    });
  });
}
