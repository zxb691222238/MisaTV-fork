import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/diagnostics/play_diagnosis.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/matching/source_ranking.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site1 = SourceBean(key: 's1', name: '源一', type: 1, api: '');
const _site2 = SourceBean(key: 's2', name: '源二', type: 1, api: '');
const _site3 = SourceBean(key: 's3', name: '被屏蔽源', type: 1, api: '');

class _FakeSearchSource extends SourceService {
  _FakeSearchSource()
    : super(
        CmsSource(AppHttp()),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: AppHttp()),
      );

  final Map<String, Completer<List<VodItem>>> gates = {};
  final List<String> calls = [];
  int cancelCalls = 0;

  @override
  void beginSearchRound(int round) {}

  @override
  void cancelSearchRound(int round) {
    cancelCalls++;
  }

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) {
    calls.add(site.key);
    return gates.putIfAbsent(site.key, Completer.new).future;
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('02C 搜索中途校验与屏蔽/质量评分', () {
    test('搜索流式早校验：冲突项仍保留展示但标记不参与自动换源；屏蔽源被排除；不取消其它源搜索', () async {
      final source = _FakeSearchSource();
      final service = SearchService(source);
      final filter = AutoSwitchSearchFilter(
        titleKeyOf: (name) => name,
        sourceTitleKey: '合成长剧',
        sourceYear: '2024',
        sourceType: '电视剧',
        sourceExternalIds: const {'tmdb': '11'},
      );
      final progress = <SearchProgress>[];
      final finished = Completer<void>();
      final sub = service
          .search(
            '合成长剧',
            const [_site1, _site2, _site3],
            blockedSources: const {'s3'},
            autoFilter: filter,
          )
          .listen((p) {
            progress.add(p);
            if (p.finished && !finished.isCompleted) finished.complete();
          });
      addTearDown(sub.cancel);

      await _waitUntil(
        () => source.calls.contains('s1') && source.calls.contains('s2'),
      );
      expect(source.calls.contains('s3'), isFalse, reason: '被屏蔽来源不参与搜索');
      final items1 = [
        VodItem(
          id: 'v1',
          name: '合成长剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 's1',
          tag: 'tmdb:11',
        ),
        VodItem(
          id: 'bad-title',
          name: '别的剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 's1',
        ),
        VodItem(
          id: 'bad-year',
          name: '合成长剧',
          year: '2004',
          type: '电视剧',
          sourceKey: 's1',
        ),
        VodItem(
          id: 'bad-type',
          name: '合成长剧',
          year: '2024',
          type: '电影',
          sourceKey: 's1',
        ),
        VodItem(
          id: 'bad-id',
          name: '合成长剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 's1',
          tag: 'tmdb:99',
        ),
      ];
      source.gates['s1']!.complete(items1);
      await _waitUntil(() => progress.any((p) => !p.finished && p.done == 1));
      expect(finished.isCompleted, isFalse);
      expect(source.cancelCalls, 0, reason: '一个源返回后不得取消其它源搜索');
      final interim = progress.last;
      expect(interim.autoExclusions.keys.toSet(), {
        's1|bad-title',
        's1|bad-year',
        's1|bad-type',
        's1|bad-id',
      });
      expect(interim.autoExclusions.containsKey('s1|v1'), isFalse);
      // 冲突项仍留在普通搜索结果中（只是不参与自动换源）。
      expect(interim.sourceItems['s1']!.length, 5);

      source.gates['s2']!.complete([
        VodItem(
          id: 'v2',
          name: '合成长剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 's2',
        ),
      ]);
      await finished.future.timeout(const Duration(seconds: 5));
      final last = progress.last;
      expect(last.finished, isTrue);
      expect(last.total, 2);
      expect(last.perSource.map((e) => e.key).toSet(), {'s1', 's2'});
      expect(last.sourceItems['s2']!.single.id, 'v2');
      expect(last.autoExclusions.containsKey('s2|v2'), isFalse);
      expect(source.cancelCalls, 0);
    });

    test('线路质量评分：成功优于失败/近期失败，取消不污染；屏蔽来源/线路剔除；画质偏好与稳定决胜', () {
      var now = 0;
      final recorder = PlayDiagnosisRecorder(
        clock: () => now,
        maxRecentAttempts: 100,
      );
      void record(
        String site,
        String flag, {
        int success = 0,
        int failed = 0,
        int cancelled = 0,
      }) {
        for (var i = 0; i < success + failed + cancelled; i++) {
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
          now += 120 * 1000;
          final isCancelled = i >= success + failed;
          final ok = i < success;
          recorder.endAttempt(
            req,
            tok,
            isCancelled
                ? AttemptOutcome.cancelled
                : (ok ? AttemptOutcome.success : AttemptOutcome.failed),
            failure: ok || isCancelled
                ? DiagnoseFailure.none
                : DiagnoseFailure.initTimeout,
          );
          recorder.endRequest(
            req,
            outcome: isCancelled
                ? RequestOutcome.cancelled
                : (ok ? RequestOutcome.success : RequestOutcome.failed),
            failure: ok || isCancelled
                ? DiagnoseFailure.none
                : DiagnoseFailure.initTimeout,
          );
        }
      }

      record('site-a', 'A', success: 3);
      record('site-b', 'B', failed: 3);
      record('site-c', 'C', cancelled: 3);
      record('site-d', 'D', success: 1, failed: 1);
      record('site-d', 'D2', success: 1);

      final stats = recorder.recentStats();
      expect(
        stats
            .byLine[SourceQualityScorer.lineKeyFor('main', 'site-c', 'C')]!
            .samples,
        0,
      );
      SourceScore scoreOf(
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

      final a = scoreOf('site-a', 'A');
      final b = scoreOf('site-b', 'B');
      final c = scoreOf('site-c', 'C');
      final e = scoreOf('site-e', 'E');
      expect(a.samples, 3);
      expect(a.successRate, 1.0);
      expect(a.recentFailures, 0);
      expect(b.samples, 3);
      expect(b.successRate, 0.0);
      expect(b.recentFailures, 3);
      expect(a.score, greaterThan(b.score));
      expect(c.samples, 0, reason: '取消不进入 ranking 样本');
      expect(c.successRate, isNull);
      expect(c.score, equals(e.score), reason: '取消不污染评分');
      expect(e.samples, 0);
      expect(e.score, 60);
      expect(SourceQualityScorer.qualitySummaryText(a), contains('样本 3'));
      expect(SourceQualityScorer.qualitySummaryText(a), contains('近期失败 0'));

      // 屏蔽线路：仅剔除该线路。
      final lineA = a.lineKey;
      final blockedLinePrefs = SourceQualityPrefs(blockedLines: {lineA});
      expect(scoreOf('site-a', 'A', prefs: blockedLinePrefs).eligible, isFalse);
      expect(scoreOf('site-a', 'A', prefs: blockedLinePrefs).blockedBy, 'line');
      final rankedWithBlock = SourceQualityScorer.rankedFlags(
        flags: const ['B', 'A', 'A2'],
        siteKey: 'site-a',
        profileId: 'main',
        recorder: recorder,
        prefs: blockedLinePrefs,
      );
      expect(rankedWithBlock.contains('A'), isFalse);
      expect(rankedWithBlock, ['A2', 'B'], reason: '同分按 flag 字典序');

      // 屏蔽来源：剔除该来源全部线路。
      final blockedSourcePrefs = const SourceQualityPrefs(
        blockedSources: {'site-a'},
      );
      final blockedSource = scoreOf('site-a', 'A', prefs: blockedSourcePrefs);
      expect(blockedSource.blocked, isTrue);
      expect(blockedSource.blockedBy, 'source');
      expect(
        SourceQualityScorer.rankedFlags(
          flags: const ['A', 'A2'],
          siteKey: 'site-a',
          profileId: 'main',
          recorder: recorder,
          prefs: blockedSourcePrefs,
        ),
        isEmpty,
      );

      // 输入顺序不影响同分胜负。
      final order1 = SourceQualityScorer.rankedFlags(
        flags: const ['Z', 'A', 'M'],
        siteKey: 'site-e',
        profileId: 'main',
        recorder: recorder,
      );
      final order2 = SourceQualityScorer.rankedFlags(
        flags: const ['M', 'Z', 'A'],
        siteKey: 'site-e',
        profileId: 'main',
        recorder: recorder,
      );
      expect(order1, ['A', 'M', 'Z']);
      expect(order2, order1);

      // 画质偏好：只有明确画质标记才加/减分。
      final auto4k = scoreOf('site-e', 'Q', quality: '4K HDR');
      final auto720 = scoreOf('site-e', 'Q', quality: '720P');
      expect(auto4k.score, auto720.score);
      const prefer4k = SourceQualityPrefs(
        preferQuality: QualityPreference.uhd4k,
      );
      final uhd4k = scoreOf('site-e', 'Q', prefs: prefer4k, quality: '4K HDR');
      final uhd720 = scoreOf('site-e', 'Q', prefs: prefer4k, quality: '720P');
      expect(uhd4k.score, greaterThan(uhd720.score));
      expect(
        SourceQualityScorer.rankedFlags(
          flags: const ['低', '高'],
          siteKey: 'site-e',
          profileId: 'main',
          recorder: recorder,
          prefs: prefer4k,
          itemQualityText: '',
        ),
        isNotEmpty,
      );
    });

    test('来源/线路屏蔽与画质偏好持久化往返', () async {
      const prefs = SourceQualityPrefs(
        blockedSources: {'bad-site'},
        blockedLines: {'ln-1', 'ln-2'},
        preferQuality: QualityPreference.high1080,
      );
      await SourceQualityStore.save(prefs);
      final loaded = await SourceQualityStore.load();
      expect(loaded.blockedSources, {'bad-site'});
      expect(loaded.blockedLines, {'ln-1', 'ln-2'});
      expect(loaded.preferQuality, QualityPreference.high1080);
    });
  });
}
