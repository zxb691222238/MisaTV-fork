import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/matching/episode_continuation.dart';

VodDetail _detail({
  required String name,
  required Map<String, List<String>> episodes,
  String id = 'v1',
  String year = '2024',
  String type = '电视剧',
}) => VodDetail(
  id: id,
  name: name,
  year: year,
  type: type,
  flags: episodes.keys.toList(),
  episodes: {
    for (final e in episodes.entries)
      e.key: [
        for (var i = 0; i < e.value.length; i++)
          Episode(name: e.value[i], url: 'https://example.invalid/${e.key}/$i'),
      ],
  },
);

void main() {
  group('02B 实际续播服务：同站换线与历史定位', () {
    test('同站手动换线：倒序线路唯一命中第15集并建议 23:18；补齐同版本/时长证据后无需运行时校验', () {
      final detail = _detail(
        name: '合生长剧',
        episodes: {
          'A': ['第14集', '第15集', '第16集'],
          'B': [for (var n = 20; n >= 1; n--) '第$n集'],
        },
      );
      final r = resolveSameSiteContinuation(
        detail: detail,
        sourceFlag: 'A',
        sourceIndex: 1,
        targetFlag: 'B',
        targetEpisodes: detail.episodeList('B'),
        positionMs: 1398000,
        profileId: 'main',
        siteKey: 'site-a',
      );
      expect(r.status, ContinuationStatus.autoPlay);
      expect(r.chosen, isNotNull);
      expect(r.chosen!.flag, 'B');
      expect(r.chosen!.episodeIndex, 5);
      expect(r.chosen!.episodeName, '第15集');
      expect(r.chosen!.suggestedStartMs, 1398000);
      expect(r.chosen!.requiresConfirmation, isFalse);
      expect(r.chosen!.requiresRuntimeTimelineCheck, isTrue);
      expect(r.chosen!.canCarrySuggested, isTrue);

      final full = resolveSameSiteContinuation(
        detail: detail,
        sourceFlag: 'A',
        sourceIndex: 1,
        targetFlag: 'B',
        targetEpisodes: detail.episodeList('B'),
        positionMs: 1398000,
        profileId: 'main',
        siteKey: 'site-a',
        sourceDurationMs: 2700000,
        sourceVersionId: 'standard',
        targetDurationsMs: List<int?>.filled(20, 2700000),
        targetVersionIds: List<String?>.filled(20, 'standard'),
      );
      expect(full.status, ContinuationStatus.autoPlay);
      expect(full.chosen!.episodeIndex, 5);
      expect(full.chosen!.requiresRuntimeTimelineCheck, isFalse);
      expect(full.raw!.timelineCompatible, isTrue);
      expect(full.chosen!.suggestedStartMs, 1398000);
    });

    test('同站换线：重复同集歧义需确认并保留候选下标；版本冲突只能从头；旧记录不猜', () {
      final duplicateDetail = _detail(
        name: '合生剧',
        episodes: {
          'A': ['第16集'],
          'B': ['第16集', '第16集'],
        },
      );
      final r = resolveSameSiteContinuation(
        detail: duplicateDetail,
        sourceFlag: 'A',
        sourceIndex: 0,
        targetFlag: 'B',
        targetEpisodes: duplicateDetail.episodeList('B'),
        positionMs: 500000,
        profileId: 'main',
        siteKey: 'site-a',
      );
      expect(r.status, ContinuationStatus.needsConfirmation);
      expect(r.chosen, isNull);
      expect(r.options, hasLength(2));
      expect(r.options.map((e) => e.episodeIndex).toSet(), {0, 1});
      expect(r.options.every((e) => e.requiresConfirmation), isTrue);
      expect(r.options.every((e) => !e.fromStartOnly), isTrue);
      expect(r.options.first.suggestedStartMs, 500000);
      expect(r.options.first.requiresRuntimeTimelineCheck, isTrue);
      expect(r.message, contains('多个'));

      final cutDetail = _detail(
        name: '合生剧',
        episodes: {
          'A': ['第16集'],
          'B': ['第16集 导演剪辑版'],
        },
      );
      final cut = resolveSameSiteContinuation(
        detail: cutDetail,
        sourceFlag: 'A',
        sourceIndex: 0,
        targetFlag: 'B',
        targetEpisodes: cutDetail.episodeList('B'),
        positionMs: 500000,
        profileId: 'main',
        siteKey: 'site-a',
      );
      expect(cut.status, ContinuationStatus.needsConfirmation);
      expect(cut.options.single.fromStartOnly, isTrue);
      expect(cut.options.single.suggestedStartMs, isNull);
      expect(cut.message, contains('版本'));

      final legacyDetail = _detail(
        name: '合生剧',
        episodes: {
          'A': ['正片'],
          'B': ['正片'],
        },
      );
      final legacy = resolveSameSiteContinuation(
        detail: legacyDetail,
        sourceFlag: 'A',
        sourceIndex: 0,
        targetFlag: 'B',
        targetEpisodes: legacyDetail.episodeList('B'),
        positionMs: 500000,
        profileId: 'main',
        siteKey: 'site-a',
      );
      expect(legacy.status, isNot(ContinuationStatus.autoPlay));
      expect(legacy.chosen, isNull);
      expect(legacy.options.every((e) => e.suggestedStartMs == null), isTrue);
    });

    test('locateSameSiteEpisodeIndex：唯一才返回下标，歧义返回 null', () {
      final unique = _detail(
        name: '合生剧',
        episodes: {
          'A': ['第14集', '第2集'],
          'B': ['第3集', '第2集', '第1集'],
        },
      );
      expect(
        locateSameSiteEpisodeIndex(
          detail: unique,
          sourceFlag: 'A',
          sourceIndex: 1,
          targetFlag: 'B',
          targetEpisodes: unique.episodeList('B'),
          profileId: 'main',
          siteKey: 'site-a',
        ),
        1,
        reason: 'B [第3,第2,第1]：第2集位于下标 1',
      );
      expect(
        locateSameSiteEpisodeIndex(
          detail: unique,
          sourceFlag: 'A',
          sourceIndex: 0,
          targetFlag: 'B',
          targetEpisodes: unique.episodeList('B'),
          profileId: 'main',
          siteKey: 'site-a',
        ),
        isNull,
        reason: '第14集在目标选集不存在，不能按数组下标兜底',
      );
      final dup = _detail(
        name: '合生剧',
        episodes: {
          'A': ['第16集'],
          'B': ['第16集', '第16集'],
        },
      );
      expect(
        locateSameSiteEpisodeIndex(
          detail: dup,
          sourceFlag: 'A',
          sourceIndex: 0,
          targetFlag: 'B',
          targetEpisodes: dup.episodeList('B'),
          profileId: 'main',
          siteKey: 'site-a',
        ),
        isNull,
      );
    });
  });

  group('02B 实际续播服务：跨源自动/确认', () {
    test('跨源：同名翻拍年份冲突被拒，正确候选倒序唯一命中自动续播；输入顺序不影响结果', () {
      final sourceDetail = _detail(
        name: '合成长剧',
        id: '100',
        episodes: {
          '线路': ['第15集'],
        },
      );
      final wrongYear = VodItem(
        id: '200',
        name: '合成长剧',
        year: '2004',
        type: '电视剧',
        sourceKey: 'site-b',
      );
      final wrongDetail = _detail(
        name: '合成长剧',
        id: '200',
        year: '2004',
        episodes: {
          '线路': ['第15集'],
        },
      );
      final goodItem = VodItem(
        id: '300',
        name: '合成长剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'site-c',
      );
      final goodDetail = _detail(
        name: '合成长剧',
        id: '300',
        year: '2024',
        episodes: {
          '线路': [for (var n = 20; n >= 1; n--) '第$n集'],
        },
      );
      for (final reversed in [false, true]) {
        final candidates = reversed
            ? [
                CrossSourceCandidate(
                  siteKey: 'site-c',
                  siteName: '好源',
                  detail: goodDetail,
                  item: goodItem,
                ),
                CrossSourceCandidate(
                  siteKey: 'site-b',
                  siteName: '翻拍源',
                  detail: wrongDetail,
                  item: wrongYear,
                ),
              ]
            : [
                CrossSourceCandidate(
                  siteKey: 'site-b',
                  siteName: '翻拍源',
                  detail: wrongDetail,
                  item: wrongYear,
                ),
                CrossSourceCandidate(
                  siteKey: 'site-c',
                  siteName: '好源',
                  detail: goodDetail,
                  item: goodItem,
                ),
              ];
        final r = resolveCrossSourceContinuation(
          sourceDetail: sourceDetail,
          sourceFlag: '线路',
          sourceIndex: 0,
          sourceSiteKey: 'site-a',
          sourceProfileId: 'main',
          positionMs: 1398000,
          candidates: candidates,
        );
        expect(r.status, ContinuationStatus.autoPlay);
        expect(r.chosen, isNotNull);
        expect(r.chosen!.siteKey, 'site-c');
        expect(r.chosen!.episodeIndex, 5);
        expect(r.chosen!.suggestedStartMs, 1398000);
        expect(r.chosen!.requiresConfirmation, isFalse);
      }
    });

    test('跨源：两个同名同年候选都有同集需确认并保留两者；同一候选多线路按排序选优自动', () {
      final sourceDetail = _detail(
        name: '合成剧',
        id: '100',
        episodes: {
          '线路': ['第15集'],
        },
      );
      CrossSourceCandidate cand(String site, String name) =>
          CrossSourceCandidate(
            siteKey: site,
            siteName: name,
            item: VodItem(
              id: site,
              name: '合成剧',
              year: '2024',
              type: '电视剧',
              sourceKey: site,
            ),
            detail: _detail(
              name: '合成剧',
              id: site,
              episodes: {
                '线路': ['第15集'],
              },
            ),
          );
      final ambiguous = resolveCrossSourceContinuation(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 0,
        sourceSiteKey: 'site-a',
        sourceProfileId: 'main',
        positionMs: 500000,
        candidates: [cand('site-b', 'B源'), cand('site-c', 'C源')],
      );
      expect(ambiguous.status, ContinuationStatus.needsConfirmation);
      expect(ambiguous.options, hasLength(2));
      expect(
        ambiguous.options.map((e) => (e.siteKey, e.episodeIndex)).toSet(),
        {('site-b', 0), ('site-c', 0)},
      );
      expect(ambiguous.options.every((e) => e.requiresConfirmation), isTrue);
      expect(ambiguous.options.first.suggestedStartMs, 500000);
      expect(ambiguous.options.first.fromStartOnly, isFalse);
      expect(ambiguous.message, contains('多个'));

      // 同一候选详情多条等价线路：按传入 flags 排序优先选第一条并可自动。
      final multiLine = CrossSourceCandidate(
        siteKey: 'site-b',
        siteName: 'B源',
        item: VodItem(
          id: 'mb',
          name: '合成剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 'site-b',
        ),
        detail: _detail(
          name: '合成剧',
          id: 'mb',
          episodes: {
            'A': ['第15集'],
            'B': ['第15集'],
          },
        ),
        flags: const ['B', 'A'],
      );
      final sameWork = resolveCrossSourceContinuation(
        sourceDetail: sourceDetail,
        sourceFlag: '线路',
        sourceIndex: 0,
        sourceSiteKey: 'site-a',
        sourceProfileId: 'main',
        positionMs: 500000,
        candidates: [multiLine],
      );
      expect(sameWork.status, ContinuationStatus.autoPlay);
      expect(sameWork.chosen!.flag, 'B');
      expect(sameWork.options, hasLength(2));
      expect(sameWork.options.every((e) => !e.requiresConfirmation), isTrue);
      expect(
        sameWork.options.every((e) => e.suggestedStartMs == 500000),
        isTrue,
      );
    });

    test('跨源：跨季 / 电影对剧集 / 歧义之外的反例均不自动带入进度', () {
      final seriesDetail = _detail(
        name: '合成剧',
        id: '100',
        type: '电视剧',
        episodes: {
          '线路': ['S01E16'],
        },
      );
      final season2 = CrossSourceCandidate(
        siteKey: 'site-b',
        siteName: 'B源',
        item: VodItem(
          id: 'b',
          name: '合成剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 'site-b',
        ),
        detail: _detail(
          name: '合成剧',
          id: 'b',
          type: '电视剧',
          episodes: {
            '线路': ['S02E16'],
          },
        ),
      );
      final seasonResult = resolveCrossSourceContinuation(
        sourceDetail: seriesDetail,
        sourceFlag: '线路',
        sourceIndex: 0,
        sourceSiteKey: 'site-a',
        sourceProfileId: 'main',
        positionMs: 600000,
        candidates: [season2],
      );
      expect(seasonResult.status, ContinuationStatus.noCandidate);
      expect(seasonResult.chosen, isNull);
      expect(seasonResult.message, contains('季号'));

      final movieDetail = _detail(
        name: '合成剧',
        id: '100',
        type: '电视剧',
        episodes: {
          '线路': ['正片'],
        },
      );
      final movieCand = CrossSourceCandidate(
        siteKey: 'site-b',
        siteName: 'B源',
        item: VodItem(
          id: 'b',
          name: '合成剧',
          year: '2024',
          type: '电影',
          sourceKey: 'site-b',
        ),
        detail: _detail(
          name: '合成剧',
          id: 'b',
          type: '电影',
          episodes: {
            '线路': ['正片'],
          },
        ),
      );
      final movieResult = resolveCrossSourceContinuation(
        sourceDetail: movieDetail,
        sourceFlag: '线路',
        sourceIndex: 0,
        sourceSiteKey: 'site-a',
        sourceProfileId: 'main',
        positionMs: 600000,
        candidates: [movieCand],
      );
      expect(movieResult.status, ContinuationStatus.noCandidate);
      expect(movieResult.message, contains('类型'));
    });
  });
}
