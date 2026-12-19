import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/viewer_identity.dart'
    show AssociationEvidence, AssociationState, ViewerId;
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/matching/association_store.dart';
import 'package:kniephos/services/player/history_resume.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

VodDetail _detail(
  List<String> episodes, {
  String type = '电视剧',
  List<String> flags = const ['A'],
}) => VodDetail(
  id: 'X',
  name: '合成长剧',
  year: '2024',
  type: type,
  sourceKey: 'siteA',
  flags: flags,
  episodes: {
    for (final flag in flags)
      flag: [
        for (final name in episodes) Episode(name: name, url: '$flag:$name'),
      ],
  },
);

Future<AppState> _app() async {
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
  final runtime = await ViewerMemberRuntime.bootstrap(store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R4 历史续播显式身份判断（不按旧下标猜）', () {
    test('仅另一季 S02E16 / 缺集 / 旧线下线仅剩他季：拒绝自动续播', () {
      final s02 = _detail(['第16集']);
      // 旧记录 S01E16，当前详情实际是 S02E16。
      final seasonConflict = resolveHistoryResume(
        freshDetail: VodDetail(
          id: 'X',
          name: '合成长剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 'siteA',
          flags: const ['A'],
          episodes: {
            'A': [Episode(name: 'S02E16', url: 'A16')],
          },
        ),
        oldFlag: 'A',
        episodeName: 'S01E16',
        rawUrl: 'A16',
      );
      expect(seasonConflict.playable, isFalse);
      expect(
        seasonConflict.kind,
        anyOf(HistoryResumeKind.conflict, HistoryResumeKind.missing),
      );

      final missing = resolveHistoryResume(
        freshDetail: _detail(['第1集', '第2集']),
        oldFlag: 'A',
        episodeName: '第16集',
        rawUrl: '',
      );
      expect(missing.playable, isFalse);
      expect(missing.kind, HistoryResumeKind.missing);

      final offlineOtherSeason = resolveHistoryResume(
        freshDetail: VodDetail(
          id: 'X',
          name: '合成长剧',
          year: '2024',
          type: '电视剧',
          sourceKey: 'siteA',
          flags: const ['B'],
          episodes: {
            'B': [Episode(name: 'S02E16', url: 'B16')],
          },
        ),
        oldFlag: 'A',
        episodeName: 'S01E16',
        rawUrl: 'A16',
      );
      expect(offlineOtherSeason.playable, isFalse);
      expect(offlineOtherSeason.kind, HistoryResumeKind.missing);
      expect(s02.episodeList('A'), hasLength(1));
    });

    test('倒序重排仍按 S01E16 唯一身份定位；同集重复两处判歧义拒绝', () {
      final reversed = resolveHistoryResume(
        freshDetail: _detail(['第16集', '第15集', '第14集']),
        oldFlag: 'A',
        episodeName: '第16集',
        rawUrl: '',
      );
      expect(reversed.playable, isTrue);
      expect(reversed.flag, 'A');
      expect(reversed.index, 0, reason: '按显式集名定位而不是旧下标 clamp');

      final reversed2 = resolveHistoryResume(
        freshDetail: _detail(['第15集', '第16集', '第17集']),
        oldFlag: 'A',
        episodeName: '第15集',
        rawUrl: '',
      );
      expect(reversed2.playable, isTrue);
      expect(reversed2.index, 0);

      final duplicate = resolveHistoryResume(
        freshDetail: _detail(['S01E16', '正片', 'S01E16']),
        oldFlag: 'A',
        episodeName: 'S01E16',
        rawUrl: '',
      );
      expect(duplicate.playable, isFalse);
      expect(duplicate.kind, HistoryResumeKind.ambiguous);
    });

    test('旧线路下线但其他线路唯一同集可继续；普通电影单集安全路径保留', () {
      final offlineUnique = resolveHistoryResume(
        freshDetail: _detail(['第15集', '第16集'], flags: const ['B']),
        oldFlag: 'A',
        episodeName: '第16集',
        rawUrl: 'A16',
      );
      expect(offlineUnique.playable, isTrue);
      expect(offlineUnique.flag, 'B');
      expect(offlineUnique.index, 1);

      final movie = resolveHistoryResume(
        freshDetail: _detail(['正片'], type: '电影', flags: const ['B']),
        oldFlag: 'A',
        episodeName: '正片',
        rawUrl: 'A正片',
      );
      expect(movie.playable, isTrue);
      expect(movie.flag, 'B');
      expect(movie.index, 0);
      expect(movie.kind, HistoryResumeKind.movie);
    });
  });

  group('R4 关联决定持久化与成员/订阅隔离', () {
    test('拒绝/拆分/撤销跨重启保留；成员与订阅隔离；人工拒绝不被自动建议覆盖；无痕不写', () async {
      SharedPreferences.setMockInitialValues({});
      final app = await _app();
      final store = AssociationStore(app.store);
      AssociationDecision make({
        required String id,
        required String memberKey,
        required String subscriptionKey,
        AssociationState state = AssociationState.rejected,
      }) => AssociationDecision(
        id: id,
        memberKey: memberKey,
        subscriptionKey: subscriptionKey,
        canonicalKey: '$subscriptionKey|合成长剧|2024|电视剧',
        pairKey: 'pair-$id',
        siteKey: 'siteB',
        flag: '线路',
        episodeName: '第16集',
        sourceTitle: '合成长剧',
        sourceSiteKey: 'siteA',
        sourceFlag: 'A',
        sourceEpisodeName: '第16集',
        state: state,
        decidedBy: AssociationEvidence.human,
        updatedAtMs: 100,
      );

      // 默认成员 + p1 订阅：人工拒绝。
      await store.humanDecision(
        make(id: 'd1', memberKey: 'default', subscriptionKey: 'p1'),
      );
      var book = store.bookFor(memberKey: 'default', subscriptionKey: 'p1');
      expect(book.stateOf('default', 'pair-d1'), AssociationState.rejected);
      // 不同订阅不串用。
      final otherSub = store.bookFor(
        memberKey: 'default',
        subscriptionKey: 'p2',
      );
      expect(otherSub.stateOf('default', 'pair-d1'), isNull);

      // 自动建议不能覆盖人工拒绝。
      await store.applyAutomaticSuggestion(
        make(
          id: 'd1',
          memberKey: 'default',
          subscriptionKey: 'p1',
          state: AssociationState.candidate,
        ).copyWith(decidedBy: AssociationEvidence.trustedMetadata),
      );
      expect(
        store.loadSync().decisions.firstWhere((e) => e.id == 'd1').state,
        AssociationState.rejected,
      );

      // 拆分保留原始目标键；撤销回退到上一步决定。
      await store.humanDecision(
        make(
          id: 'd1',
          memberKey: 'default',
          subscriptionKey: 'p1',
          state: AssociationState.split,
        ),
      );
      final split = store.loadSync().decisions.firstWhere((e) => e.id == 'd1');
      expect(split.state, AssociationState.split);
      expect(split.originalTargetKey, isNotNull);
      await store.undo();
      expect(
        store.loadSync().decisions.firstWhere((e) => e.id == 'd1').state,
        AssociationState.rejected,
      );

      // 成员隔离：切换到 B 后看不到/改不到默认成员决定。
      expect(
        await app.createViewerMember(id: 'viewer-b', displayName: 'B'),
        isNotNull,
      );
      expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
      final storeB = AssociationStore(app.store);
      expect(storeB.loadSync().decisions, isEmpty);
      expect(
        storeB
            .bookFor(memberKey: 'viewer-b', subscriptionKey: 'p1')
            .stateOf('viewer-b', 'pair-d1'),
        isNull,
      );
      // B 自己记录拆分等决定；默认成员不受影响。
      await storeB.humanDecision(
        make(id: 'd1', memberKey: 'viewer-b', subscriptionKey: 'p1'),
      );
      expect(storeB.loadSync().decisions.single.memberKey, 'viewer-b');
      expect(await app.switchViewerMember(ViewerId.defaultMember), isTrue);
      final storeDefault = AssociationStore(app.store);
      expect(storeDefault.loadSync().decisions.single.memberKey, 'default');

      // 无痕不写：持久化结果保持不变。
      final before = app.store.readScopedString(LocalStore.kAssociations);
      await storeDefault.humanDecision(
        make(
          id: 'd-ghost',
          memberKey: 'default',
          subscriptionKey: 'p1',
          state: AssociationState.split,
        ),
        incognito: true,
      );
      expect(app.store.readScopedString(LocalStore.kAssociations), before);
      expect(
        storeDefault.loadSync().decisions.any((e) => e.id == 'd-ghost'),
        isFalse,
      );

      // 重启（新 AppState 读同一持久化）后决定仍在。
      final restarted = await _app();
      final store2 = AssociationStore(restarted.store);
      expect(
        store2.loadSync().decisions.firstWhere((e) => e.id == 'd1').state,
        AssociationState.rejected,
      );
      expect(
        store2
            .bookFor(memberKey: 'default', subscriptionKey: 'p1')
            .stateOf('default', 'pair-d1'),
        AssociationState.rejected,
      );
    });
  });
}
