// 03C 修复反例与回归：F1 个人数据旧快照、F2 同站同名候选、F3 自动/人工关联分离。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/matching/association_store.dart';
import 'package:kniephos/services/matching/episode_continuation.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/viewer/history_progress_applier.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:shared_preferences/shared_preferences.dart';

VideoBookmark _bm(String id, String label, {int createdAt = 1000}) =>
    VideoBookmark(
      id: id,
      workKey: 'p1|siteA|X',
      episodeKey: 'ep1',
      episodeName: '第1集',
      positionMs: 10000,
      durationMs: 2700000,
      label: label,
      createdAtMs: createdAt,
    );

String _bookmarkDoc(List<VideoBookmark> items) => jsonEncode({
  'version': 1,
  'items': [for (final b in items) b.toJson()],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F1 个人集合旧快照合并', () {
    test('书签：主窗新增/改名/删除 + 子窗旧快照新增/改名（两种顺序）', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final bookmarks = VideoBookmarkStore(store);
      await bookmarks.add(_bm('old-del', '待删旧书签', createdAt: 10));
      await bookmarks.add(_bm('old-mod', '旧标题', createdAt: 20));
      final childOld = store.readScopedString(LocalStore.kVideoBookmarks)!;
      final childDoc = jsonDecode(childOld) as Map<String, dynamic>;
      final childItems = List<Map<String, dynamic>>.from(
        (childDoc['items'] as List).map((e) => Map<String, dynamic>.from(e)),
      );
      // 子窗基于旧快照：新增 X、把 old-mod 改名为「子窗改名」。
      childItems.add(_bm('child-x', '子窗新增', createdAt: 30).toJson());
      for (final item in childItems) {
        if (item['id'] == 'old-mod') item['label'] = '子窗改名';
      }
      final childSnapshot = jsonEncode({'version': 1, 'items': childItems});

      // 主窗：新增 Y、把 old-mod 改为「主窗改名」、删除 old-del。
      await bookmarks.add(_bm('main-y', '主窗新增', createdAt: 40));
      await bookmarks.rename('old-mod', '主窗改名');
      await bookmarks.remove('old-del');

      // 顺序 1：主窗已落盘，子窗旧快照随后提交。
      expect(
        await mergePersonalSnapshot(
          store: store,
          key: LocalStore.kVideoBookmarks,
          value: childSnapshot,
        ),
        isTrue,
      );
      final merged = VideoBookmarkStore(store).loadAll();
      final byId = {for (final b in merged) b.id: b};
      expect(byId.containsKey('main-y'), isTrue, reason: '主窗新增 Y 不得被旧快照覆盖');
      expect(byId.containsKey('child-x'), isTrue, reason: '子窗新增 X 必须保留');
      expect(byId.containsKey('old-del'), isFalse, reason: '已删除书签不得复活');
      expect(byId['old-mod']!.label, '主窗改名', reason: '主窗较新的改名不得回退');
      expect(merged.length, 3, reason: '无重复');

      // 顺序 2：子窗旧快照先合并，主窗再基于最新集合操作。
      SharedPreferences.setMockInitialValues({});
      final store2 = await LocalStore.create();
      final b2 = VideoBookmarkStore(store2);
      await b2.add(_bm('old-del', '待删旧书签', createdAt: 10));
      await b2.add(_bm('old-mod', '旧标题', createdAt: 20));
      await mergePersonalSnapshot(
        store: store2,
        key: LocalStore.kVideoBookmarks,
        value: childSnapshot,
      );
      await b2.add(_bm('main-y', '主窗新增', createdAt: 40));
      await b2.rename('old-mod', '主窗改名');
      await b2.remove('old-del');
      final merged2 = b2.loadAll();
      final ids2 = merged2.map((e) => e.id).toSet();
      expect(ids2, containsAll(['main-y', 'child-x', 'old-mod']));
      expect(ids2.contains('old-del'), isFalse);
      expect(merged2.firstWhere((e) => e.id == 'old-mod').label, '主窗改名');
    });

    test('逐集观看状态：不同集已看/进度按条目合并，不回退已看', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final states = EpisodeWatchStateStore(store);
      const work = 'p1|siteA|X';
      await states.recordProgress(
        key: episodeStateKeyFor(
          workKey: work,
          episodeName: 'S01E01',
          episodeIndex: 0,
        ),
        positionMs: 60000,
        durationMs: 2700000,
      );
      final oldSnapshot = store.readScopedString(
        LocalStore.kEpisodeWatchStates,
      )!;
      // 主窗标记 E01 已看，并写入 E02 进度。
      await states.recordWatched(
        key: episodeStateKeyFor(
          workKey: work,
          episodeName: 'S01E01',
          episodeIndex: 0,
        ),
        durationMs: 2700000,
      );
      await states.recordProgress(
        key: episodeStateKeyFor(
          workKey: work,
          episodeName: 'S01E02',
          episodeIndex: 1,
        ),
        positionMs: 120000,
        durationMs: 2700000,
      );
      // 子窗旧快照中 E01 只是 inProgress(60000)，另含 E03 进度。
      final oldDoc = jsonDecode(oldSnapshot) as Map<String, dynamic>;
      final entries = Map<String, dynamic>.from(oldDoc['entries'] as Map);
      final k3 = episodeStateKeyFor(
        workKey: work,
        episodeName: 'S01E03',
        episodeIndex: 2,
      );
      entries[k3] = EpisodeWatchRecord(
        key: k3,
        status: EpisodeWatchStatus.inProgress,
        positionMs: 30000,
        durationMs: 2700000,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch + 1,
        evidence: 'progress',
      ).toJson();
      final childSnapshot = jsonEncode({'version': 1, 'entries': entries});
      await mergePersonalSnapshot(
        store: store,
        key: LocalStore.kEpisodeWatchStates,
        value: childSnapshot,
      );
      final all = EpisodeWatchStateStore(store).load();
      final k1 = episodeStateKeyFor(
        workKey: work,
        episodeName: 'S01E01',
        episodeIndex: 0,
      );
      final k2 = episodeStateKeyFor(
        workKey: work,
        episodeName: 'S01E02',
        episodeIndex: 1,
      );
      expect(all[k1]!.status, EpisodeWatchStatus.watched, reason: '旧进度不得把已看降级');
      expect(all[k2]!.positionMs, 120000, reason: '主窗 E02 进度保留');
      expect(all[k3]!.positionMs, 30000, reason: '子窗 E03 进度保留');
    });

    test('按剧倍速：两部剧独立合并与重置墓碑，旧快照不得复活已重置倍速', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final speed = PerSeriesSpeedStore(store);
      const a = 'p1|siteA|A';
      const b = 'p1|siteA|B';
      const c = 'p1|siteA|C';
      await speed.remember(a, 1.25);
      await speed.remember(b, 1.5);
      final oldSnapshot = store.readScopedString(LocalStore.kPerSeriesSpeed)!;
      // 主窗：重置 A，修改 B。
      await speed.reset(a);
      await speed.remember(b, 2.0);
      // 子窗旧快照：A 仍有旧倍速 1.25，并新增 C=1.75。
      final childDoc = jsonDecode(oldSnapshot) as Map<String, dynamic>;
      final entries = Map<String, dynamic>.from(childDoc['entries'] as Map);
      entries[c] = 1.75;
      final childSnapshot = jsonEncode({'version': 1, 'entries': entries});
      await mergePersonalSnapshot(
        store: store,
        key: LocalStore.kPerSeriesSpeed,
        value: childSnapshot,
      );
      final merged = PerSeriesSpeedStore(store);
      expect(merged.speedFor(a), isNull, reason: '已重置的 A 不得被旧快照复活');
      expect(merged.speedFor(b), 2.0, reason: '主窗较新倍速保留');
      expect(merged.speedFor(c), 1.75, reason: '子窗新增 C 保留');
    });

    test('字幕偏移新增个人键：较新的偏移不被旧快照覆盖', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      const key = 'kniephos.subtitleOffset';
      String doc(int offsetMs, int at) => jsonEncode({
        'version': 2,
        'entries': {
          'siteA|X|1|vstandard': {'offsetMs': offsetMs, 'updatedAtMs': at},
        },
        'deleted': <String, int>{},
      });
      await store.writeScopedString(key, doc(500, 2000));
      expect(
        await mergePersonalSnapshot(
          store: store,
          key: key,
          value: doc(-250, 1000),
        ),
        isTrue,
      );
      final raw = store.readScopedString(key)!;
      final entries =
          ((jsonDecode(raw) as Map)['entries'] as Map)['siteA|X|1|vstandard']
              as Map;
      expect(entries['offsetMs'], 500, reason: '旧偏移快照不得覆盖较新偏移');
    });

    test('子窗口写入成功后可立即读回自己的增删改（未等主窗处理）', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final kv = memoryViewerKv();
      final child = await ViewerMemberRuntime.bootstrap(
        store,
        kv: kv,
        secondaryWindow: true,
      );
      final doc = _bookmarkDoc([_bm('x1', '子窗书签')]);
      expect(
        await store.writeScopedString(LocalStore.kVideoBookmarks, doc),
        isTrue,
      );
      expect(child.personalQueue, isNotEmpty);
      final raw = store.readScopedString(LocalStore.kVideoBookmarks);
      expect(raw, doc, reason: '排队期间子窗口也应读回自己的写入');
      expect(VideoBookmarkStore(store).loadAll().single.label, '子窗书签');
    });
  });

  group('F2/F3 关联候选与自动/人工分离（模型层）', () {
    test('同站同名同线路排序：重复 ranked key 不得重复展开候选', () {
      const source = VodDetail(
        id: 'a1',
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteA',
        flags: ['A'],
        episodes: {
          'A': [Episode(name: 'S02E16', url: 'A16')],
        },
      );
      const detail1 = VodDetail(
        id: 'b1',
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: ['线路'],
        episodes: {
          '线路': [Episode(name: 'S02E16', url: 'b1_16')],
        },
      );
      const detail2 = VodDetail(
        id: 'b2',
        name: '合成剧',
        year: '2024',
        type: '电视剧',
        sourceKey: 'siteB',
        flags: ['线路'],
        episodes: {
          '线路': [Episode(name: 'S02E16', url: 'b2_16')],
        },
      );
      final result = resolveCrossSourceContinuation(
        sourceDetail: source,
        sourceFlag: 'A',
        sourceIndex: 0,
        sourceSiteKey: 'siteA',
        sourceProfileId: 'p1',
        positionMs: 600000,
        candidates: const [
          CrossSourceCandidate(
            siteKey: 'siteB',
            siteName: '乙源',
            detail: detail1,
            item: VodItem(
              id: 'b1',
              name: '合成剧',
              year: '2024',
              type: '电视剧',
              sourceKey: 'siteB',
            ),
          ),
          CrossSourceCandidate(
            siteKey: 'siteB',
            siteName: '乙源',
            detail: detail2,
            item: VodItem(
              id: 'b2',
              name: '合成剧',
              year: '2024',
              type: '电视剧',
              sourceKey: 'siteB',
            ),
          ),
        ],
        rankedCandidateOrder: const ['siteB|线路', 'siteB|线路'],
      );
      expect(
        result.options.length,
        2,
        reason: '两个不同条目各出现一次，不能因 siteKey|flag 重复而重复展开',
      );
      expect(result.options.map((e) => e.candidateIndex).toSet(), {0, 1});
    });

    test('自动建议不占人工撤销栈，人工拒绝/确认不被自动覆盖，旧决定可读', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await LocalStore.create();
      final assoc = AssociationStore(store);
      AssociationDecision decision(String id, String site, String itemId) =>
          AssociationDecision(
            id: 'canon|$site|$itemId|线路',
            memberKey: 'default',
            subscriptionKey: 'p1',
            canonicalKey: 'canon',
            pairKey: 'pair-$itemId',
            siteKey: site,
            flag: '线路',
            episodeName: 'S02E16',
            sourceTitle: '合成剧',
            sourceSiteKey: 'siteA',
            sourceFlag: 'A',
            sourceEpisodeName: 'S02E16',
            state: AssociationState.candidate,
            decidedBy: AssociationEvidence.trustedMetadata,
            updatedAtMs: 1,
          );
      // 自动成功只记候选，不推入人工撤销栈。
      final autoData = await assoc.applyAutomaticSuggestion(
        decision('canon|siteB|b2|线路', 'siteB', 'b2'),
      );
      expect(
        autoData.decisions.single.decidedBy,
        AssociationEvidence.trustedMetadata,
      );
      expect(autoData.undoStack, isEmpty, reason: '自动候选不得占人工撤销栈');
      // 怀疑旧接口污染：自动重放不得产生人工记录。
      final afterUndo = await assoc.undo();
      expect(
        afterUndo.decisions.length,
        1,
        reason: '自动候选不在人工撤销历史中，undo 不应撤销自动结果',
      );
      // 人工拒绝 b2，迟到的自动成功不得覆盖。
      final rejected = await assoc.humanDecision(
        decision('canon|siteB|b2|线路', 'siteB', 'b2').copyWith(
          state: AssociationState.rejected,
          decidedBy: AssociationEvidence.human,
        ),
      );
      expect(
        rejected.decisions.single.state,
        AssociationState.rejected,
        reason: '人工拒绝生效',
      );
      expect(rejected.undoStack.length, 1);
      final lateAuto = await assoc.applyAutomaticSuggestion(
        decision('canon|siteB|b2|线路', 'siteB', 'b2'),
      );
      expect(
        lateAuto.decisions.single.state,
        AssociationState.rejected,
        reason: '迟到的自动成功不得覆盖人工拒绝',
      );
      expect(lateAuto.decisions.single.decidedBy, AssociationEvidence.human);
      // 另一条目 b1 独立存在，不受 b2 影响。
      final other = await assoc.applyAutomaticSuggestion(
        decision('canon|siteB|b1|线路', 'siteB', 'b1'),
      );
      expect(other.decisions.length, 2, reason: '同站同线路不同条目独立决定');
      expect(
        other.decisions.firstWhere((e) => e.id.contains('b1')).state,
        AssociationState.candidate,
      );
      expect(
        other.decisions.firstWhere((e) => e.id.contains('b2')).state,
        AssociationState.rejected,
      );
      // 重载可读。
      final reloaded = AssociationStore(store).loadSync();
      expect(reloaded.decisions.length, 2);
      expect(reloaded.undoStack.length, 1);
    });
  });
}
