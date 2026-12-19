import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/diagnostics/play_diagnosis.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/matching/source_ranking.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/widgets/play_diagnosis_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R5 选源偏好成员/订阅隔离与软硬筛选、清晰度筛选', () {
    test('旧偏好只归默认成员；新成员独立键不广播；订阅来源键隔离', () async {
      SharedPreferences.setMockInitialValues({
        SourceQualityStore.storageKey: jsonEncode({
          'blockedSources': ['siteB'],
          'blockedLines': ['ln-old'],
          'preferQuality': 'uhd4k',
        }),
      });
      final legacy = await SourceQualityStore.load();
      expect(legacy.blockedSources, contains('siteB'));
      expect(legacy.preferQuality, QualityPreference.uhd4k);
      expect(legacy.strictQualityFilter, isFalse);

      // 新成员不读取默认成员旧键，也不会被广播旧偏好。
      final memberB = await SourceQualityStore.load(memberKey: 'viewer-b');
      expect(memberB.blockedSources, isEmpty);
      expect(memberB.blockedLines, isEmpty);
      expect(memberB.preferQuality, QualityPreference.auto);
      expect(
        SourceQualityStore.storageKeyFor('viewer-b'),
        isNot(SourceQualityStore.storageKey),
      );

      // 成员 B 写入自己的来源/线路屏蔽与硬筛选。
      final scoped = SourceQualityScorer.sourceKeyFor('p2', 'siteB');
      await SourceQualityStore.save(
        SourceQualityPrefs(
          blockedLines: {'ln-b'},
          blockedSourceKeys: {scoped},
          preferQuality: QualityPreference.high1080,
          strictQualityFilter: true,
        ),
        memberKey: 'viewer-b',
      );
      final reloadedB = await SourceQualityStore.load(memberKey: 'viewer-b');
      expect(reloadedB.blockedLines, {'ln-b'});
      expect(reloadedB.isSourceBlocked('p2', 'siteB'), isTrue);
      expect(
        reloadedB.isSourceBlocked('p1', 'siteB'),
        isFalse,
        reason: '同站点不同订阅不串用',
      );
      expect(reloadedB.strictQualityFilter, isTrue);

      // 默认成员偏好保持不变。
      final reloadedDefault = await SourceQualityStore.load();
      expect(reloadedDefault.blockedSources, contains('siteB'));
      expect(reloadedDefault.blockedLines, {'ln-old'});
      expect(reloadedDefault.preferQuality, QualityPreference.uhd4k);
      expect(reloadedDefault.strictQualityFilter, isFalse);

      // 硬筛选关闭时低于偏好的候选仍可参与（软偏好只在评分中排序）。
      final soft = SourceQualityPrefs(preferQuality: QualityPreference.uhd4k);
      final score4k = SourceQualityScorer.score(
        siteKey: 'siteA',
        flag: '4K',
        profileId: 'p1',
        prefs: soft,
        itemQualityText: '剧 4K',
      );
      final score1080 = SourceQualityScorer.score(
        siteKey: 'siteA',
        flag: '1080P',
        profileId: 'p1',
        prefs: soft,
        itemQualityText: '剧 1080P',
      );
      expect(soft.strictQualityFilter, isFalse);
      expect(score4k.blocked, isFalse);
      expect(score1080.blocked, isFalse);
      expect(score4k.score, greaterThan(score1080.score));
    });

    test('结果页清晰度筛选：声明/预测/实际优先、未知单列、全部含未知、保留手动顺序', () {
      VodItem item(String id, String tag) => VodItem(
        id: id,
        name: '剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        tag: tag,
      );
      final items = [
        item('a', '流畅'),
        item('b', '1080P'),
        item('c', '4K'),
        item('d', '720P'),
        item('e', ''),
      ];
      final counts = clarityFilterCounts(items);
      expect(counts[ClarityFilter.all], 5);
      expect(counts[ClarityFilter.uhd4k], 1);
      expect(counts[ClarityFilter.fhd1080], 1);
      expect(counts[ClarityFilter.hd720], 1);
      expect(counts[ClarityFilter.smooth], 1);
      expect(counts[ClarityFilter.unknown], 1);
      expect(
        counts.entries
            .where((e) => e.key != ClarityFilter.all)
            .fold<int>(0, (sum, e) => sum + e.value),
        5,
        reason: '全部计数 = 各清晰度桶之和（含未知）',
      );
      expect(
        applyClarityFilter(items, ClarityFilter.unknown).map((e) => e.id),
        ['e'],
      );
      // 过滤保持原始/手动排序。
      expect(
        applyClarityFilter(
          items.reversed.toList(),
          ClarityFilter.all,
        ).map((e) => e.id),
        ['e', 'd', 'c', 'b', 'a'],
      );
      // 实际分辨率优先于声明与预测。
      final resolutions = {
        'siteB|b': const SourceClarityResolution(
          declared: '4K',
          predicted: '1080P',
          actual: '720P',
        ),
        'siteB|e': const SourceClarityResolution(
          declared: '流畅',
          predicted: '1080P',
          actual: '',
        ),
      };
      expect(
        applyClarityFilter(
          items,
          ClarityFilter.hd720,
          resolutions: resolutions,
        ).map((e) => e.id),
        ['b', 'd'],
      );
      expect(
        applyClarityFilter(
          items,
          ClarityFilter.fhd1080,
          resolutions: resolutions,
        ).map((e) => e.id),
        ['e'],
      );
      expect(
        applyClarityFilter(
          items,
          ClarityFilter.unknown,
          resolutions: {
            'siteB|b': const SourceClarityResolution(
              declared: '',
              predicted: '',
              actual: '',
            ),
            'siteB|e': const SourceClarityResolution(predicted: '1080P'),
          },
        ).map((e) => e.id),
        ['b'],
      );
    });

    testWidgets('无样本/清空统计时仍可查看偏好并解除屏蔽（含旧版来源）', (tester) async {
      SharedPreferences.setMockInitialValues({
        SourceQualityStore.storageKey: jsonEncode({
          'blockedSources': ['siteLegacy'],
          'blockedLines': ['ln-no-sample'],
          'preferQuality': 'auto',
        }),
      });
      final store = await LocalStore.create();
      final http = AppHttp();
      final source = SourceService(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
      final app = AppState(
        store: store,
        http: http,
        sourceService: source,
        searchService: SearchService(source),
        liveService: LiveService(http, source),
        driveTokens: <String, String>{},
      );
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Scaffold(
              body: PlayDiagnosisBody(
                recorder: PlayDiagnosisRecorder.instance,
                memberKey: 'default',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('暂无播放记录'), findsOneWidget);
      expect(find.textContaining('画质偏好'), findsWidgets);
      expect(find.byKey(const Key('quality-strict-toggle')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('quality-block-line-ln-no-sample')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('quality-unblock-legacy-siteLegacy')),
        findsOneWidget,
      );

      // 解除屏蔽后立即落盘，重启仍保持解除。
      await tester.tap(
        find.byKey(const ValueKey('quality-block-line-ln-no-sample')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('quality-unblock-legacy-siteLegacy')),
      );
      await tester.pump();
      final saved = await SourceQualityStore.load();
      expect(saved.blockedLines, isEmpty);
      expect(saved.blockedSources, isEmpty);

      // 硬筛选开关可独立切换并保存。
      await tester.tap(find.byKey(const Key('quality-strict-toggle')));
      await tester.pump();
      expect((await SourceQualityStore.load()).strictQualityFilter, isTrue);

      // 清空统计不会改动屏蔽与偏好。
      PlayDiagnosisRecorder.instance.clear(memberKey: 'default');
      await tester.pump();
      expect(find.byKey(const Key('quality-strict-toggle')), findsOneWidget);
      expect((await SourceQualityStore.load()).strictQualityFilter, isTrue);
    });
  });
}
