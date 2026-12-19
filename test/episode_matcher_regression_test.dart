import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/matching/episode_matcher.dart';

VodTitleInput _input({
  required String name,
  required List<String> episodes,
  String id = 'v1',
  String year = '',
  String type = '电视剧',
  String tag = '',
  String siteKey = 'site-a',
  String? profileId = 'main',
  Map<String, String> externalIds = const {},
  String? workVersionId,
}) => VodTitleInput(
  item: VodItem(id: id, name: name, year: year, type: type, tag: tag),
  detail: VodDetail(
    id: id,
    name: name,
    year: year,
    type: type,
    flags: const ['线路'],
    episodes: {
      '线路': [
        for (var i = 0; i < episodes.length; i++)
          Episode(name: episodes[i], url: 'https://example.invalid/$i'),
      ],
    },
  ),
  flag: '线路',
  siteKey: siteKey,
  profileId: profileId,
  externalIds: externalIds,
  workVersionId: workVersionId,
);

void main() {
  group('B1 多候选独立判定（不借用信任）', () {
    test('B1-1 强候选仅第14集，弱候选缺年份有第15集：两种顺序都不得自动选弱候选或带入进度', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        episodes: ['第15集'],
      );
      final strong = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第14集'],
      );
      final weak = _input(
        name: '合成剧',
        year: '',
        id: '300',
        siteKey: 'site-c',
        episodes: ['第15集'],
      );
      for (final order in [
        [strong, weak],
        [weak, strong],
      ]) {
        final r = matchAcrossVod(
          source: source,
          sourceEpisodeIndex: 0,
          candidates: order,
          positionMs: 600000,
        );
        expect(r.decision, isNot(MatchDecision.autoSelect));
        expect(r.decision, MatchDecision.needsConfirmation);
        expect(r.allowCarryProgress, isFalse);
        expect(r.suggestedStartMs, isNull);
        expect(r.workTrusted, isFalse);
        expect(r.candidateWorkIndex, isNull);
        expect(r.reasons, contains(MatchReason.weakTitleOnly));
        expect(
          r.candidateReports.any(
            (report) => report.weak && report.matchedEpisodeIndices.contains(0),
          ),
          isTrue,
        );
      }
    });

    test('B1-2 一条同名翻拍年份错误，另一条与 M01 同等可信：正确候选独立自动选择，错误原因只附被拒候选', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        episodes: ['第15集'],
      );
      final wrongYear = _input(
        name: '合成剧',
        year: '2004',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第15集'],
      );
      final good = _input(
        name: '合成剧',
        year: '2024',
        id: '300',
        siteKey: 'site-c',
        episodes: ['第15集'],
      );
      for (final reversed in [false, true]) {
        final candidates = reversed ? [good, wrongYear] : [wrongYear, good];
        final goodIndex = reversed ? 0 : 1;
        final badIndex = reversed ? 1 : 0;
        final r = matchAcrossVod(
          source: source,
          sourceEpisodeIndex: 0,
          candidates: candidates,
          positionMs: 1398000,
        );
        expect(r.decision, MatchDecision.autoSelect);
        expect(r.workTrusted, isTrue);
        expect(r.candidateWorkIndex, goodIndex);
        expect(r.suggestedStartMs, 1398000);
        expect(r.reasons, isNot(contains(MatchReason.yearConflict)));
        final badReport = r.candidateReports[badIndex];
        expect(badReport.rejected, isTrue);
        expect(badReport.reasons, contains(MatchReason.yearConflict));
        expect(badReport.matchedEpisodeIndices, isEmpty);
        final goodReport = r.candidateReports[goodIndex];
        expect(goodReport.workTrusted, isTrue);
        expect(goodReport.matchedEpisodeIndices, [0]);
      }
    });

    test('B1-3 A 拒绝来源 B 不影响独立可信候选 C；切换成员按各自关联决定', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        siteKey: 'site-a',
        episodes: ['第15集'],
      );
      final candB = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第15集'],
      );
      final candC = _input(
        name: '合成剧',
        year: '2024',
        id: '300',
        siteKey: 'site-c',
        episodes: ['第15集'],
      );
      final book = AssociationBook();
      final sourceWork = const WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'site-a',
        vodId: '100',
      );
      final bWork = const WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'site-b',
        vodId: '200',
      );
      book.record(
        memberKey: 'viewer-a',
        pairKey: associationPairKey(sourceWork, bWork),
        state: AssociationState.rejected,
      );
      final r = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [candB, candC],
        positionMs: 500000,
        memberKey: 'viewer-a',
        associations: book,
      );
      expect(r.decision, MatchDecision.autoSelect);
      expect(r.workTrusted, isTrue);
      expect(r.candidateWorkIndex, 1);
      expect(r.reasons, isNot(contains(MatchReason.humanRejected)));
      expect(r.candidateReports[0].humanRejected, isTrue);
      expect(r.candidateReports[0].matchedEpisodeIndices, isEmpty);
      expect(r.candidateReports[1].workTrusted, isTrue);
      expect(r.candidateReports[1].matchedEpisodeIndices, [0]);

      // 只有被拒绝的 B 时：成员 A 需要确认；成员 B 没有该拒绝决定，可独立自动选择。
      final onlyBForA = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [candB],
        positionMs: 500000,
        memberKey: 'viewer-a',
        associations: book,
      );
      expect(onlyBForA.decision, MatchDecision.needsConfirmation);
      expect(onlyBForA.reasons, contains(MatchReason.humanRejected));
      final onlyBForB = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [candB],
        positionMs: 500000,
        memberKey: 'viewer-b',
        associations: book,
      );
      expect(onlyBForB.decision, MatchDecision.autoSelect);
      expect(onlyBForB.workTrusted, isTrue);
    });

    test('B1-4 两个同名同年候选都有第15集：无外部作品 ID 保留两候选要求确认；同一确认作品多等价线路可自动选择', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        episodes: ['第15集'],
      );
      final c1 = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第15集'],
      );
      final c2 = _input(
        name: '合成剧',
        year: '2024',
        id: '300',
        siteKey: 'site-c',
        episodes: ['第15集'],
      );
      final r = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [c1, c2],
        positionMs: 500000,
      );
      expect(r.decision, MatchDecision.needsConfirmation);
      expect(r.workTrusted, isFalse);
      expect(r.candidateWorkIndex, isNull);
      expect(r.candidateEpisodeIndex, isNull);
      expect(r.suggestedStartMs, isNull);
      expect(r.matches, hasLength(2));
      expect(r.matches.map((e) => (e.workIndex, e.episodeIndex)).toSet(), {
        (0, 0),
        (1, 0),
      });
      expect(r.candidateReports[0].matchedEpisodeIndices, [0]);
      expect(r.candidateReports[1].matchedEpisodeIndices, [0]);
      expect(r.reasons, contains(MatchReason.workIdentityAmbiguous));

      // 同一确认作品（共享 tmdb 外部 ID）两条等价线路：可自动选择并保留两条线路候选。
      final ext = {'tmdb': '55'};
      final sourceId = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        episodes: ['第15集'],
        externalIds: ext,
      );
      final line1 = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第15集'],
        externalIds: ext,
      );
      final line2 = _input(
        name: '合成剧',
        year: '2024',
        id: '300',
        siteKey: 'site-c',
        episodes: ['第15集'],
        externalIds: ext,
      );
      final shared = matchAcrossVod(
        source: sourceId,
        sourceEpisodeIndex: 0,
        candidates: [line1, line2],
        positionMs: 123000,
      );
      expect(shared.decision, MatchDecision.autoSelect);
      expect(shared.workTrusted, isTrue);
      expect(shared.candidateWorkIndex, 0);
      expect(shared.matches, hasLength(2));
      expect(shared.suggestedStartMs, 123000);
      expect(shared.reasons, contains(MatchReason.trustedExternalId));
    });
  });

  group('B2 作品/剧集/时间轴分离与身份稳定', () {
    test('B2 同年单侧季号缺失、“未知”年份、标题与集名季号冲突均不得自动', () {
      final sourceSeason = _input(
        name: '合成剧 第二季',
        year: '2024',
        id: '100',
        episodes: ['第16集'],
      );
      final candNoSeason = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final r1 = matchAcrossVod(
        source: sourceSeason,
        sourceEpisodeIndex: 0,
        candidates: [candNoSeason],
        positionMs: 500000,
      );
      expect(r1.decision, MatchDecision.needsConfirmation);
      expect(r1.workTrusted, isFalse);
      expect(r1.allowCarryProgress, isFalse);
      expect(r1.suggestedStartMs, isNull);
      expect(r1.reasons, contains(MatchReason.seasonUnknown));
      // 反向（源无季号、候选有季号）同样不自动。
      final r1b = matchAcrossVod(
        source: candNoSeason,
        sourceEpisodeIndex: 0,
        candidates: [sourceSeason],
        positionMs: 500000,
      );
      expect(r1b.decision, MatchDecision.needsConfirmation);
      expect(r1b.workTrusted, isFalse);

      // 年份都填“未知”：不能当同年可信。
      final unknownYearA = _input(
        name: '同名剧',
        year: '未知',
        id: '100',
        episodes: ['第16集'],
      );
      final unknownYearB = _input(
        name: '同名剧',
        year: '未知',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final r2 = matchAcrossVod(
        source: unknownYearA,
        sourceEpisodeIndex: 0,
        candidates: [unknownYearB],
        positionMs: 500000,
      );
      expect(r2.decision, MatchDecision.needsConfirmation);
      expect(r2.workTrusted, isFalse);
      expect(r2.reasons, contains(MatchReason.weakYearMissing));

      // 标题季号与集名季号冲突。
      final conflictA = _input(
        name: '合成剧 第二季',
        year: '2024',
        id: '100',
        episodes: ['S01E16'],
      );
      final conflictB = _input(
        name: '合成剧 第二季',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['S02E16'],
      );
      final r3 = matchAcrossVod(
        source: conflictA,
        sourceEpisodeIndex: 0,
        candidates: [conflictB],
        positionMs: 500000,
      );
      expect(r3.decision, isNot(MatchDecision.autoSelect));
      expect(r3.reasons, contains(MatchReason.seasonConflict));
      expect(r3.suggestedStartMs, isNull);
    });

    test('B2 版本/片长：导演剪辑版、显式不同版本、片长明显变化、负位置、时长不足均不静默续播；缺证据不装作相容', () {
      final source = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        episodes: ['第16集'],
      );
      final directorCut = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集 导演剪辑版'],
      );
      final rCut = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 500000,
      );
      expect(rCut.decision, MatchDecision.needsConfirmation);
      expect(rCut.timelineCompatible, isFalse);
      expect(rCut.allowCarryProgress, isFalse);
      expect(rCut.suggestedStartMs, isNull);
      expect(rCut.reasons, contains(MatchReason.versionConflict));

      // 显式不同版本 ID。
      final rVersion = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 500000,
        sourceVersionId: 'theatrical',
        candidateVersionIds: {
          0: const ['extended'],
        },
      );
      expect(rVersion.decision, MatchDecision.needsConfirmation);
      expect(rVersion.reasons, contains(MatchReason.versionConflict));
      expect(rVersion.suggestedStartMs, isNull);

      // 版本与片长都明确相同 → 允许带入进度。
      final rSame = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 500000,
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        candidateDurationsMs: {
          0: const [2700000],
        },
        candidateVersionIds: {
          0: const ['standard'],
        },
      );
      expect(rSame.decision, MatchDecision.autoSelect);
      expect(rSame.timelineCompatible, isTrue);
      expect(rSame.trustedSameEpisode, isTrue);
      expect(rSame.allowCarryProgress, isTrue);
      expect(rSame.requiresRuntimeTimelineCheck, isFalse);
      expect(rSame.suggestedStartMs, 500000);

      // 显式同版本但缺时长 → 不把缺数据当相容证据。
      final rNoDuration = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 500000,
        sourceVersionId: 'standard',
        candidateVersionIds: {
          0: const ['standard'],
        },
      );
      expect(rNoDuration.decision, MatchDecision.autoSelect);
      expect(rNoDuration.timelineCompatible, isFalse);
      expect(rNoDuration.allowCarryProgress, isFalse);
      expect(rNoDuration.requiresRuntimeTimelineCheck, isTrue);
      expect(rNoDuration.suggestedStartMs, 500000);
      expect(rNoDuration.reasons, contains(MatchReason.durationUnknown));

      // 片长明显不同。
      final rDuration = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 500000,
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        candidateDurationsMs: {
          0: const [3600000],
        },
        candidateVersionIds: {
          0: const ['standard'],
        },
      );
      expect(rDuration.decision, MatchDecision.needsConfirmation);
      expect(rDuration.reasons, contains(MatchReason.durationMismatch));
      expect(rDuration.suggestedStartMs, isNull);

      // 负位置。
      final rNegative = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: -1,
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        candidateDurationsMs: {
          0: const [2700000],
        },
        candidateVersionIds: {
          0: const ['standard'],
        },
      );
      expect(rNegative.decision, MatchDecision.needsConfirmation);
      expect(rNegative.reasons, contains(MatchReason.negativePosition));
      expect(rNegative.allowCarryProgress, isFalse);
      expect(rNegative.suggestedStartMs, isNull);

      // 目标时长短于当前进度 → 确认+建议从头，不带入进度。
      final rShort = matchAcrossVod(
        source: source,
        sourceEpisodeIndex: 0,
        candidates: [directorCut],
        positionMs: 2650000,
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        candidateDurationsMs: {
          0: const [2600000],
        },
        candidateVersionIds: {
          0: const ['standard'],
        },
      );
      expect(rShort.decision, MatchDecision.needsConfirmation);
      expect(rShort.trustedSameEpisode, isTrue);
      expect(rShort.allowCarryProgress, isFalse);
      expect(rShort.suggestedStartMs, isNull);
      expect(rShort.restartRecommended, isTrue);
    });

    test('B2 日期/季号/特别篇/未知季有独立身份且存档往返稳定；关联键含订阅且分隔符安全', () {
      const d1 = EpisodeIdentity.date(dateOrdinal: '20240510');
      const d2 = EpisodeIdentity.date(dateOrdinal: '20240511');
      expect(d1, isNot(d2));
      expect(d1, isNot(const EpisodeIdentity.movie()));
      expect(d1.kind, EpisodeKind.date);
      expect(EpisodeIdentity.tryDecodeKey(d1.encodeKey()), d1);
      expect(EpisodeIdentity.tryFromJson(d1.toJson()), d1);
      const sp1 = EpisodeIdentity.special(number: 1, season: 1);
      const sp2 = EpisodeIdentity.special(number: 1, season: 2);
      expect(sp1, isNot(sp2));
      expect(EpisodeIdentity.tryDecodeKey(sp1.encodeKey()), sp1);
      expect(EpisodeIdentity.tryDecodeKey(sp2.encodeKey()), sp2);
      const unknownSeason = EpisodeIdentity.regular(season: null, episode: 16);
      expect(unknownSeason.seasonNumber, isNull);
      expect(
        unknownSeason,
        isNot(const EpisodeIdentity.regular(season: 1, episode: 16)),
      );
      expect(
        EpisodeIdentity.tryDecodeKey(unknownSeason.encodeKey()),
        unknownSeason,
      );
      expect(
        EpisodeIdentity.tryFromJson(unknownSeason.toJson()),
        unknownSeason,
      );

      // 匹配器返回的身份：日期保持 date 类型、两期不同；未知季保持 null。
      final varietyA = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '100',
        episodes: ['2024-05-10期'],
      );
      final varietyNext = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '200',
        siteKey: 'site-b',
        episodes: ['2024-05-11期'],
      );
      final varietySame = _input(
        name: '合成综艺',
        year: '2024',
        type: '综艺',
        id: '201',
        siteKey: 'site-b',
        episodes: ['2024-05-10期'],
      );
      final rDate = matchAcrossVod(
        source: varietyA,
        sourceEpisodeIndex: 0,
        candidates: [varietySame],
        positionMs: 1000,
      );
      expect(rDate.decision, MatchDecision.autoSelect);
      expect(rDate.targetEpisode!.kind, EpisodeKind.date);
      expect(rDate.targetEpisode!.dateOrdinal, '20240510');
      expect(rDate.candidateEpisode, rDate.targetEpisode);
      final rNext = matchAcrossVod(
        source: varietyA,
        sourceEpisodeIndex: 0,
        candidates: [varietyNext],
        positionMs: 1000,
      );
      expect(rNext.decision, MatchDecision.noCandidate);
      expect(rNext.reasons, contains(MatchReason.dateMismatch));

      final spSource = _input(
        name: '合成动画',
        year: '2024',
        type: '动漫',
        id: '100',
        episodes: ['S01 SP01'],
      );
      final spCand = _input(
        name: '合成动画',
        year: '2024',
        type: '动漫',
        id: '200',
        siteKey: 'site-b',
        episodes: ['S02 SP01'],
      );
      final rSpecial = matchAcrossVod(
        source: spSource,
        sourceEpisodeIndex: 0,
        candidates: [spCand],
        positionMs: 1000,
      );
      expect(rSpecial.decision, isNot(MatchDecision.autoSelect));
      expect(rSpecial.reasons, contains(MatchReason.seasonConflict));

      final plainSource = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        episodes: ['第16集'],
      );
      final plainCand = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        episodes: ['第16集'],
      );
      final rPlain = matchAcrossVod(
        source: plainSource,
        sourceEpisodeIndex: 0,
        candidates: [plainCand],
        positionMs: 1000,
      );
      expect(rPlain.decision, MatchDecision.autoSelect);
      expect(rPlain.targetEpisode!.seasonNumber, isNull);
      expect(rPlain.candidateEpisode!.seasonNumber, isNull);

      // 关联键包含订阅上下文；分隔符不同组合不得碰撞。
      const sub1Work = WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'sub-1',
        siteKey: 'site-a',
        vodId: '100',
      );
      const sub2Work = WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'sub-2',
        siteKey: 'site-a',
        vodId: '100',
      );
      expect(workSourceKey(sub1Work), isNot(workSourceKey(sub2Work)));
      expect(
        associationPairKey(sub1Work, sub2Work),
        isNot(associationPairKey(sub2Work, sub2Work)),
      );
      const delimA = WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'a|b',
        vodId: 'c',
      );
      const delimB = WorkRef(
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        profileId: 'main',
        siteKey: 'a',
        vodId: 'b|c',
      );
      expect(workSourceKey(delimA), isNot(workSourceKey(delimB)));
      expect(
        associationPairKey(sub1Work, delimA),
        isNot(associationPairKey(delimB, delimB)),
      );

      // 同一站内同号在不同订阅下拒绝决定不串。
      final book = AssociationBook();
      final sourceSub1 = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        profileId: 'sub-1',
        episodes: ['第16集'],
      );
      final candSub2 = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        siteKey: 'site-a',
        profileId: 'sub-2',
        episodes: ['第16集'],
      );
      book.record(
        memberKey: 'viewer-a',
        pairKey: associationPairKey(sub1Work, sub2Work),
        state: AssociationState.rejected,
      );
      final rejectedSub1 = matchAcrossVod(
        source: sourceSub1,
        sourceEpisodeIndex: 0,
        candidates: [candSub2],
        positionMs: 1000,
        memberKey: 'viewer-a',
        associations: book,
      );
      expect(rejectedSub1.decision, MatchDecision.needsConfirmation);
      expect(rejectedSub1.reasons, contains(MatchReason.humanRejected));
      // 两个来源同属 sub-2 时是另一对键，不受对 sub1 的拒绝影响。
      final sourceSub2 = _input(
        name: '合成剧',
        year: '2024',
        id: '100',
        profileId: 'sub-2',
        episodes: ['第16集'],
      );
      final candSub2b = _input(
        name: '合成剧',
        year: '2024',
        id: '200',
        siteKey: 'site-b',
        profileId: 'sub-2',
        episodes: ['第16集'],
      );
      final allowedSub2 = matchAcrossVod(
        source: sourceSub2,
        sourceEpisodeIndex: 0,
        candidates: [candSub2b],
        positionMs: 1000,
        memberKey: 'viewer-a',
        associations: book,
      );
      expect(allowedSub2.decision, MatchDecision.autoSelect);
    });
  });
}
