import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/matching/episode_matcher.dart';

VodItem _item({
  required String name,
  String id = 'v1',
  String year = '',
  String type = '',
  String tag = '',
  String sourceKey = '',
}) => VodItem(
  id: id,
  name: name,
  year: year,
  type: type,
  tag: tag,
  sourceKey: sourceKey,
);

VodDetail _detail({
  required String name,
  String id = 'v1',
  String year = '',
  String type = '',
  String sourceKey = '',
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
        Episode(name: episodeNames[i], url: 'https://example.invalid/$i'),
    ],
  },
);

VodTitleInput _input({
  required String name,
  required List<String> episodes,
  String id = 'v1',
  String year = '',
  String type = '',
  String tag = '',
  String siteKey = 'site-a',
  String? profileId = 'main',
  String flag = '线路',
}) => VodTitleInput(
  item: _item(name: name, id: id, year: year, type: type, tag: tag),
  detail: _detail(
    name: name,
    id: id,
    year: year,
    type: type,
    episodeNames: episodes,
    flag: flag,
  ),
  flag: flag,
  siteKey: siteKey,
  profileId: profileId,
);

void main() {
  final replayRows = <Map<String, dynamic>>[];
  var correctAuto = 0;
  var wrongAuto = 0;
  var needsConfirmCount = 0;
  var noCandidateCount = 0;

  void record(String id, EpisodeMatchResult r, {required bool expectAuto}) {
    if (r.decision == MatchDecision.autoSelect) {
      if (expectAuto) {
        correctAuto++;
      } else {
        wrongAuto++;
      }
    } else if (r.decision == MatchDecision.needsConfirmation) {
      needsConfirmCount++;
    } else {
      noCandidateCount++;
    }
    replayRows.add({
      'id': id,
      'decision': r.decision.name,
      'workTrusted': r.workTrusted,
      'episodeUnique': r.episodeUnique,
      'timelineCompatible': r.timelineCompatible,
      'trustedSameEpisode': r.trustedSameEpisode,
      'allowCarryProgress': r.allowCarryProgress,
      'candidateWorkIndex': r.candidateWorkIndex,
      'candidateEpisodeIndex': r.candidateEpisodeIndex,
      'candidateIndices': r.candidateIndices,
      'suggestedStartMs': r.suggestedStartMs,
      'reasons': r.reasons.map((e) => e.name).toList(),
    });
  }

  group('02B M01–M08 离线回放（真实 VodItem / VodDetail 适配）', () {
    test('M01 同作品同版同季 A 第15集 23:18 → B 倒序唯一命中第15集，建议 1,398,000ms', () {
      final source = _input(
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第14集', '第15集', '第16集'],
      );
      final reversed = [for (var n = 20; n >= 1; n--) '第$n集'];
      final candidateB = _input(
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: reversed,
      );
      final r = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 1,
        candidates: [candidateB],
        positionMs: 1398000,
      );
      record('M01', r, expectAuto: true);
      expect(r.decision, MatchDecision.autoSelect);
      expect(r.workTrusted, isTrue);
      expect(r.episodeUnique, isTrue);
      // 缺时长/版本证据：可自动选择同集并给建议位置，但需运行时校验后才允许带入进度。
      expect(r.timelineCompatible, isFalse);
      expect(r.trustedSameEpisode, isFalse);
      expect(r.allowCarryProgress, isFalse);
      expect(r.requiresRuntimeTimelineCheck, isTrue);
      expect(r.candidateWorkIndex, 0);
      // B 倒序 [第20集..第1集]：第15集位于下标 5。
      expect(reversed[r.candidateEpisodeIndex!], '第15集');
      expect(r.candidateEpisodeIndex, 5);
      expect(r.suggestedStartMs, 1398000);
      expect(r.restartRecommended, isFalse);
      expect(r.associationProposal, isNotNull);
      expect(r.persistAssociation, isTrue);
      expect(r.reasons, contains(MatchReason.trustedNameAndYear));
      expect(r.reasons, contains(MatchReason.positionCarried));
      expect(r.reasons, contains(MatchReason.runtimeTimelineCheckRequired));
    });

    test('M01b 补齐同版本与时间轴证据后：可带入进度并允许直接 seek', () {
      final source = _input(
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第14集', '第15集', '第16集'],
      );
      final reversed = [for (var n = 20; n >= 1; n--) '第$n集'];
      final candidateB = _input(
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: reversed,
      );
      final r = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 1,
        candidates: [candidateB],
        positionMs: 1398000,
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        candidateDurationsMs: {0: List<int?>.filled(20, 2700000)},
        candidateVersionIds: {0: List<String?>.filled(20, 'standard')},
      );
      expect(r.decision, MatchDecision.autoSelect);
      expect(r.timelineCompatible, isTrue);
      expect(r.trustedSameEpisode, isTrue);
      expect(r.allowCarryProgress, isTrue);
      expect(r.requiresRuntimeTimelineCheck, isFalse);
      expect(r.suggestedStartMs, 1398000);
      expect(r.candidateEpisodeIndex, 5);
    });

    test('M02 S01E16 对 S02E16 片名相同：禁止自动跨季', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['S01E16'],
      );
      final candidate = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['S02E16'],
      );
      final r = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [candidate],
        positionMs: 1200000,
      );
      record('M02', r, expectAuto: false);
      expect(r.decision, isNot(MatchDecision.autoSelect));
      expect(r.reasons, contains(MatchReason.seasonConflict));
      expect(r.allowCarryProgress, isFalse);
      expect(r.suggestedStartMs, isNull);
    });

    test('M03 年份冲突 / 作品 ID 冲突 / 电影对剧集 均拒绝自动跳转', () {
      final source = _input(
        name: '同名作品',
        year: '2010',
        type: '电视剧',
        id: '100',
        tag: 'tmdb:11',
        episodes: ['第16集'],
      );
      // 年份冲突。
      final yearConflict = _input(
        name: '同名作品',
        year: '2020',
        type: '电视剧',
        id: '200',
        tag: 'tmdb:11',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final r1 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [yearConflict],
        positionMs: 600000,
      );
      record('M03-year', r1, expectAuto: false);
      expect(r1.decision, isNot(MatchDecision.autoSelect));
      expect(r1.reasons, contains(MatchReason.yearConflict));
      expect(r1.suggestedStartMs, isNull);

      // 作品 ID 冲突（同命名空间不同值）。
      final idConflict = _input(
        name: '同名作品',
        year: '2010',
        type: '电视剧',
        id: '201',
        tag: 'tmdb:99',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final r2 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [idConflict],
        positionMs: 600000,
      );
      record('M03-id', r2, expectAuto: false);
      expect(r2.decision, isNot(MatchDecision.autoSelect));
      expect(r2.reasons, contains(MatchReason.workIdConflict));

      // 电影对剧集。
      final movie = _input(
        name: '同名作品',
        year: '2010',
        type: '电影',
        id: '202',
        tag: 'tmdb:11',
        siteKey: 'site-b',
        episodes: ['正片'],
      );
      final r3 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [movie],
        positionMs: 600000,
      );
      record('M03-type', r3, expectAuto: false);
      expect(r3.decision, isNot(MatchDecision.autoSelect));
      expect(r3.reasons, contains(MatchReason.typeConflict));
    });

    test('M04 目标 16 仅有 15/17 或两个无法区分的 16：不按下标或首个兜底', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第16集'],
      );
      final onlyOther = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第15集', '第17集'],
      );
      final r1 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [onlyOther],
        positionMs: 500000,
      );
      record('M04-missing', r1, expectAuto: false);
      expect(r1.decision, MatchDecision.noCandidate);
      expect(r1.candidateIndices, isEmpty);
      expect(r1.suggestedStartMs, isNull);

      final dup1 = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '201',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final dup2 = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '202',
        siteKey: 'site-c',
        episodes: ['第16集'],
      );
      final r2 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [dup1, dup2],
        positionMs: 500000,
      );
      record('M04-ambiguous', r2, expectAuto: false);
      expect(r2.decision, MatchDecision.needsConfirmation);
      expect(r2.reasons, contains(MatchReason.ambiguousCandidates));
      expect(r2.candidateWorkIndex, isNull);
      expect(r2.suggestedStartMs, isNull);

      // 同一作品内重复两个 16 也不选第一个。
      final duplicateInside = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '203',
        siteKey: 'site-b',
        episodes: ['第16集', '第16集'],
      );
      final r3 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [duplicateInside],
        positionMs: 500000,
      );
      record('M04-dup-in-work', r3, expectAuto: false);
      expect(r3.decision, MatchDecision.needsConfirmation);
      expect(r3.candidateEpisodeIndex, isNull);
    });

    test('M05 SP01 对正片 01、不同日期综艺拒绝；同日期不同格式需确认；一致且唯一才通过', () {
      final spSource = _input(
        name: '合成动画',
        year: '2024',
        type: '动漫',
        id: '100',
        episodes: ['SP01'],
      );
      final regular = _input(
        name: '合成动画',
        year: '2024',
        type: '动漫',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第01集'],
      );
      final r1 = matchAcrossVod(
        source: spSource,
        sourceEpisodeIndex: 0,
        candidates: [regular],
        positionMs: 300000,
      );
      record('M05-sp', r1, expectAuto: false);
      expect(r1.decision, isNot(MatchDecision.autoSelect));
      expect(r1.reasons, contains(MatchReason.specialVsRegular));

      final varietySource = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '100',
        episodes: ['2024-05-10期'],
      );
      final otherDate = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '200',
        siteKey: 'site-b',
        episodes: ['2024-05-11期'],
      );
      final r2 = matchAcrossVod(
        source: varietySource,
        sourceEpisodeIndex: 0,
        candidates: [otherDate],
        positionMs: 300000,
      );
      record('M05-date', r2, expectAuto: false);
      expect(r2.decision, isNot(MatchDecision.autoSelect));
      expect(r2.reasons, contains(MatchReason.dateMismatch));

      final formatSource = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '100',
        episodes: ['2024-05-10期 纯享版'],
      );
      final formatCand = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '200',
        siteKey: 'site-b',
        episodes: ['2024-05-10期 正片'],
      );
      final r3 = matchAcrossVod(
        source: formatSource,
        sourceEpisodeIndex: 0,
        candidates: [formatCand],
        positionMs: 300000,
      );
      record('M05-format', r3, expectAuto: false);
      expect(r3.decision, MatchDecision.needsConfirmation);
      expect(r3.reasons, contains(MatchReason.dateFormatConflict));
      expect(r3.suggestedStartMs, isNull);

      final sameFormatSource = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '100',
        episodes: ['2024-05-10期'],
      );
      final sameFormatCand = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '200',
        siteKey: 'site-b',
        episodes: ['2024-05-10期'],
      );
      final r4 = matchAcrossVod(
        source: sameFormatSource,
        sourceEpisodeIndex: 0,
        candidates: [sameFormatCand],
        positionMs: 300000,
      );
      record('M05-consistent', r4, expectAuto: true);
      expect(r4.decision, MatchDecision.autoSelect);
      expect(r4.suggestedStartMs, 300000);
    });

    test('M06 15–16 合集 / 上下篇 / 累计 28 对第二季 16：无可靠映射不带入位置', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第16集'],
      );
      final collection = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第15-16集'],
      );
      final r1 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [collection],
        positionMs: 600000,
      );
      record('M06-range', r1, expectAuto: false);
      expect(r1.decision, MatchDecision.needsConfirmation);
      expect(r1.reasons, contains(MatchReason.episodeRangeUnsupported));
      expect(r1.suggestedStartMs, isNull);

      final partSource = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第16集 上篇'],
      );
      final partCand = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集 下篇'],
      );
      final r2 = matchAcrossVod(
        source: partSource,
        sourceEpisodeIndex: 0,
        candidates: [partCand],
        positionMs: 600000,
      );
      record('M06-part', r2, expectAuto: false);
      expect(r2.decision, MatchDecision.needsConfirmation);
      expect(r2.reasons, contains(MatchReason.episodePartUnsupported));
      expect(r2.suggestedStartMs, isNull);

      final cumulativeSource = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第28集'],
      );
      final secondSeason = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['S02E16'],
      );
      final r3 = matchAcrossVod(
        source: cumulativeSource,
        sourceEpisodeIndex: 0,
        candidates: [secondSeason],
        positionMs: 600000,
      );
      record('M06-cumulative', r3, expectAuto: false);
      expect(r3.decision, isNot(MatchDecision.autoSelect));
      expect(r3.allowCarryProgress, isFalse);
      expect(r3.suggestedStartMs, isNull);
    });

    test('M07 导演剪辑版 / 片长明显不同 / 目标短于当前进度：不静默续播', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        episodes: ['第16集'],
      );
      final directorCut = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集 导演剪辑版'],
      );
      final r1 = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 600000,
      );
      record('M07-director-cut', r1, expectAuto: false);
      expect(r1.decision, MatchDecision.needsConfirmation);
      expect(r1.reasons, contains(MatchReason.versionConflict));
      expect(r1.timelineCompatible, isFalse);
      expect(r1.allowCarryProgress, isFalse);
      expect(r1.suggestedStartMs, isNull);

      // 核心查询：片长明显不同 / 目标时长短于当前进度。
      final work = const WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'site-a',
        vodId: '100',
      );
      final candWork = const WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'site-b',
        vodId: '200',
      );
      final r2 = matchEpisode(
        EpisodeMatchQuery(
          sourceWork: work,
          sourceEpisode: const EpisodeRef(name: '第16集', durationMs: 2700000),
          candidates: [
            WorkCandidate(
              work: candWork,
              episodes: const [EpisodeRef(name: '第16集', durationMs: 3600000)],
              workKey: 'site-b|200',
            ),
          ],
          positionMs: 600000,
        ),
      );
      record('M07-duration', r2, expectAuto: false);
      expect(r2.decision, MatchDecision.needsConfirmation);
      expect(r2.reasons, contains(MatchReason.durationMismatch));
      expect(r2.timelineCompatible, isFalse);
      expect(r2.allowCarryProgress, isFalse);
      expect(r2.suggestedStartMs, isNull);

      final r3 = matchEpisode(
        EpisodeMatchQuery(
          sourceWork: work,
          sourceEpisode: const EpisodeRef(
            name: '第16集',
            durationMs: 2700000,
            versionId: 'standard',
          ),
          candidates: [
            WorkCandidate(
              work: candWork,
              episodes: const [
                EpisodeRef(
                  name: '第16集',
                  durationMs: 2600000,
                  versionId: 'standard',
                ),
              ],
              workKey: 'site-b|200',
            ),
          ],
          positionMs: 2650000,
        ),
      );
      record('M07-short-target', r3, expectAuto: false);
      expect(r3.decision, MatchDecision.needsConfirmation);
      expect(r3.trustedSameEpisode, isTrue, reason: '版本与片长相同，但进度超出目标时长');
      expect(r3.allowCarryProgress, isFalse);
      expect(r3.suggestedStartMs, isNull);
      expect(r3.restartRecommended, isTrue);
      expect(r3.reasons, contains(MatchReason.durationShorterThanPosition));
    });

    test('M08 旧订阅未知 / 站内同号 / A 拒绝关联后切 B / 成员隔离 / 无痕不写关联', () {
      final baseSource = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        siteKey: 'site-a',
        episodes: ['第16集'],
      );
      final baseCand = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      // 旧订阅上下文未知。
      final unknownProfileSource = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '100',
        siteKey: 'site-a',
        profileId: null,
        episodes: ['第16集'],
      );
      final unknownProfileCand = _input(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        id: '200',
        siteKey: 'site-b',
        profileId: null,
        episodes: ['第16集'],
      );
      final r1 = matchAcrossVod(
        source: unknownProfileSource,
        sourceEpisodeIndex: 0,
        candidates: [unknownProfileCand],
        positionMs: 500000,
      );
      record('M08-legacy-profile', r1, expectAuto: false);
      expect(r1.decision, isNot(MatchDecision.autoSelect));
      expect(r1.reasons, contains(MatchReason.subscriptionContextUnknown));

      // 站内同号（不同站/不同作品）不是跨站全局 ID。
      final sameSiteIdCand = _input(
        name: '完全不同的作品',
        year: '2024',
        type: '电视剧',
        id: '100',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final r2 = matchAcrossVod(
        source: baseSource,
        sourceEpisodeIndex: 0,
        candidates: [sameSiteIdCand],
        positionMs: 500000,
      );
      record('M08-site-local-id', r2, expectAuto: false);
      expect(r2.decision, isNot(MatchDecision.autoSelect));
      expect(r2.workTrusted, isFalse);

      // A 拒绝关联后切到 B：成员 A 不得自动；成员 B 隔离，仍可匹配。
      final book = AssociationBook();
      const sourceWorkRef = WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'site-a',
        vodId: '100',
      );
      const candWorkRef = WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'site-b',
        vodId: '200',
      );
      final pairKey = associationPairKey(sourceWorkRef, candWorkRef);
      book.record(
        memberKey: 'viewer-a',
        pairKey: pairKey,
        state: AssociationState.rejected,
      );
      final rA = matchAcrossVod(
        source: baseSource,
        sourceEpisodeIndex: 0,
        candidates: [baseCand],
        positionMs: 500000,
        memberKey: 'viewer-a',
        associations: book,
      );
      record('M08-rejected-member-a', rA, expectAuto: false);
      expect(rA.decision, MatchDecision.needsConfirmation);
      expect(rA.reasons, contains(MatchReason.humanRejected));
      expect(rA.suggestedStartMs, isNull);

      final rB = matchAcrossVod(
        source: baseSource,
        sourceEpisodeIndex: 0,
        candidates: [baseCand],
        positionMs: 500000,
        memberKey: 'viewer-b',
        associations: book,
      );
      record('M08-member-b-isolated', rB, expectAuto: true);
      expect(rB.decision, MatchDecision.autoSelect);
      expect(rB.suggestedStartMs, 500000);

      // 拆分同样禁止自动。
      book.record(
        memberKey: 'viewer-b',
        pairKey: pairKey,
        state: AssociationState.split,
      );
      final rSplit = matchAcrossVod(
        source: baseSource,
        sourceEpisodeIndex: 0,
        candidates: [baseCand],
        positionMs: 500000,
        memberKey: 'viewer-b',
        associations: book,
      );
      record('M08-split', rSplit, expectAuto: false);
      expect(rSplit.reasons, contains(MatchReason.splitAssociation));

      // 无痕：不产生关联建议、不落库（匹配器本身无写入）。
      final rIncognito = matchAcrossVod(
        source: baseSource,
        sourceEpisodeIndex: 0,
        candidates: [baseCand],
        positionMs: 500000,
        memberKey: 'viewer-c',
        incognito: true,
      );
      record('M08-incognito', rIncognito, expectAuto: true);
      expect(rIncognito.associationProposal, isNull);
      expect(rIncognito.persistAssociation, isFalse);
      expect(rIncognito.reasons, contains(MatchReason.incognitoNoPersist));
      expect(book.stateOf('viewer-c', pairKey), isNull);
    });
  });

  test('离线回放统计：错误自动选择必须为 0，M01 必须正确自动选择', () {
    // 此测试依赖上面用例写入的统计（同文件顺序执行）。
    final payload = jsonEncode({
      'correctAuto': correctAuto,
      'wrongAuto': wrongAuto,
      'needsConfirmation': needsConfirmCount,
      'noCandidate': noCandidateCount,
      'rows': replayRows,
    });
    // ignore: avoid_print
    print('02B replay: $payload');
    expect(wrongAuto, 0);
    expect(correctAuto, greaterThanOrEqualTo(1));
    expect(
      replayRows.any((e) => e['id'] == 'M01' && e['decision'] == 'autoSelect'),
      isTrue,
    );
    expect(needsConfirmCount, greaterThan(0));
    expect(noCandidateCount, greaterThan(0));
  });
}
