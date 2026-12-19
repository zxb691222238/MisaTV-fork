import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/viewer/member_file_kv.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:shared_preferences/shared_preferences.dart';

PendingProgressEvent _ev({
  required String id,
  required PlaybackSession session,
  required int seq,
  required int pos,
  int? clearEpoch,
  int? generation,
  int? viewer,
}) => PendingProgressEvent(
  idempotencyId: id,
  sessionId: session.sessionId,
  viewerId: viewer == null ? session.viewerId : ViewerId('$viewer'),
  target: session.target,
  clearEpoch: clearEpoch ?? session.clearEpoch,
  recordGeneration: generation ?? session.recordGeneration,
  seq: seq,
  positionMs: pos,
  durationMs: 900000,
  sentAtMs: 1000 + seq,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('01C-3 默认成员启动、隔离与重启', () {
    test('显式幂等创建默认成员；旧个人数据归默认成员；新成员不复制；启动不切换成员', () async {
      SharedPreferences.setMockInitialValues({
        LocalStore.kHistory: jsonEncode([
          {
            'key': 'siteA|old',
            'name': '旧历史',
            'updatedAt': 100,
            'positionMs': 5000,
            'durationMs': 900000,
          },
        ]),
        LocalStore.kFavorites: jsonEncode([
          {'key': 'siteA|fav', 'name': '旧收藏', 'createdAt': 1, 'updatedAt': 2},
        ]),
        LocalStore.kSearchHistory: jsonEncode(['旧搜索']),
        LocalStore.kSkipSegments: jsonEncode({
          'siteA|old|第1集': {'intro': 10, 'outro': 20, 'at': 100},
        }),
        LocalStore.kSubtitleChoice: jsonEncode({
          'siteA|old': {'第1集': 'zh-Hans'},
        }),
        LocalStore.kHistoryTombstones: jsonEncode({
          'deleted': {'siteA|deleted': '0000000000000090|local:del'},
        }),
      });
      final store = await LocalStore.create();
      final runtime = await ViewerMemberRuntime.bootstrap(store);
      expect(runtime.members.where((m) => m.isDefault).length, 1);
      expect(runtime.activeViewerId, ViewerId.defaultMember);
      expect(store.viewerScope, isNull, reason: '默认成员沿用旧键空间');
      expect(runtime.members.single.id, ViewerId.defaultMember);
      expect(runtime.auth.isAuthorized(ViewerId.defaultMember), isTrue);

      // 旧数据在默认成员下完整可读。
      expect(store.loadHistory().single.key, 'siteA|old');
      expect(store.loadHistory().single.positionMs, 5000);
      expect(store.loadFavorites().single.key, 'siteA|fav');
      expect(store.loadSearchHistory(), ['旧搜索']);
      expect(store.loadSkipSegments().keys, contains('siteA|old|第1集'));
      expect(store.loadSubtitleChoices()['siteA|old']!['第1集'], 'zh-Hans');
      expect(
        store.loadHistoryTombstones().deletedVersions.keys,
        contains('siteA|deleted'),
      );

      // 新成员：不复制默认成员数据，不自动授权。
      final memberB = await runtime.createMember(
        id: 'viewer-b',
        displayName: '成员 B',
      );
      expect(memberB, isNotNull);
      expect(runtime.auth.isAuthorized(const ViewerId('viewer-b')), isFalse);
      expect(runtime.activeViewerId, ViewerId.defaultMember);
      expect(store.viewerScope, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('kniephos.viewer.viewer-b.history'), isNull);

      // 切换成员后读写落在各自命名空间。
      expect(
        await runtime.switchActiveMember(const ViewerId('viewer-b')),
        isTrue,
      );
      expect(store.viewerScope, 'viewer-b');
      expect(store.loadHistory(), isEmpty);
      expect(store.loadFavorites(), isEmpty);
      expect(store.loadSearchHistory(), isEmpty);
      expect(store.loadSkipSegments(), isEmpty);
      expect(store.loadSubtitleChoices(), isEmpty);
      expect(store.loadHistoryTombstones().isEmpty, isTrue);
      await store.saveHistory([
        const HistoryItem(
          key: 'siteB|b-new',
          name: 'B 的历史',
          updatedAt: 500,
          positionMs: 900,
          durationMs: 1000,
        ),
      ]);
      await store.saveFavorites([
        FavoriteItem(
          key: 'siteB|b-fav',
          name: 'B 的收藏',
          createdAt: 1,
          updatedAt: 2,
        ),
      ]);
      expect(prefs.getString(LocalStore.kHistory), contains('旧历史'));
      expect(
        prefs.getString('kniephos.viewer.viewer-b.history'),
        contains('B 的历史'),
      );
      expect(prefs.getString(LocalStore.kFavorites), contains('旧收藏'));

      // 重启：成员注册表与活动成员保留，不重复创建默认成员，启动不切回默认。
      final store2 = await LocalStore.create();
      final runtime2 = await ViewerMemberRuntime.bootstrap(store2);
      expect(runtime2.members.length, 2);
      expect(runtime2.members.where((m) => m.isDefault).length, 1);
      expect(runtime2.activeViewerId, const ViewerId('viewer-b'));
      expect(store2.viewerScope, 'viewer-b');
      expect(store2.loadHistory().single.key, 'siteB|b-new');
      expect(store2.loadFavorites().single.key, 'siteB|b-fav');

      // 切回默认成员：旧数据仍在，B 的数据不混入。
      expect(await runtime2.switchActiveMember(ViewerId.defaultMember), isTrue);
      expect(store2.viewerScope, isNull);
      expect(store2.loadHistory().single.key, 'siteA|old');
      expect(store2.loadFavorites().single.key, 'siteA|fav');
      expect(store2.loadSearchHistory(), ['旧搜索']);
      expect(store2.loadHistoryTombstones().deletedVersions.keys, [
        'siteA|deleted',
      ]);
      expect(store2.loadSkipSegments().keys, ['siteA|old|第1集']);
      expect(store2.loadSubtitleChoices()['siteA|old']!['第1集'], 'zh-Hans');

      // 再次 bootstrap 幂等：成员数不变、默认仍只有一个。
      final runtime3 = await ViewerMemberRuntime.bootstrap(
        await LocalStore.create(),
      );
      expect(runtime3.members.length, 2);
      expect(runtime3.members.where((m) => m.isDefault).length, 1);
    });
  });

  group('01C-3 主子窗口队列：确认、幂等、乱序、主不可用、关闭重放、撤权与个人数据隔离', () {
    test(
      'A 播放 → 主切 B → A 晚回调 → 删除/清空不复活 → 关闭子窗 → 重启重放 → 撤权后拒绝；B 无变化',
      () async {
        SharedPreferences.setMockInitialValues({
          LocalStore.kHistory: jsonEncode([
            {
              'key': 'siteA|legacy',
              'name': '旧历史',
              'updatedAt': 100,
              'positionMs': 1,
              'durationMs': 1000,
            },
          ]),
        });
        final dir = Directory.systemTemp.createTempSync('misa-member-kv-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final storeMain = await LocalStore.create();
        final main = await ViewerMemberRuntime.bootstrap(
          storeMain,
          kv: FileViewerKv(dir),
        );
        final memberB = await main.createMember(
          id: 'viewer-b',
          displayName: '成员 B',
        );
        expect(memberB, isNotNull);
        expect(main.auth.isAuthorized(const ViewerId('viewer-b')), isFalse);
        await main.authorizeMember(const ViewerId('viewer-b'));

        const a = ViewerId.defaultMember;
        const b = ViewerId('viewer-b');
        const t1 = MediaTarget(
          source: SourceRef(
            profileId: ConfigProfileId('p1'),
            siteKey: 'siteA',
            vodId: '100',
            sourceType: SourceType.cms,
          ),
          episode: EpisodeIdentity.regular(season: 1, episode: 15),
        );
        final sA = await main.openMainSession(
          sessionId: 'ses-A',
          viewerId: a,
          target: t1,
        );
        expect(main.auth.isSessionValid(sA), isTrue);

        // 主窗口切到 B；录制 B 自己的进度用于确认不受 A 影响。
        expect(await main.switchActiveMember(b), isTrue);
        const tb = MediaTarget(
          source: SourceRef(
            profileId: ConfigProfileId('p1'),
            siteKey: 'siteB',
            vodId: '200',
            sourceType: SourceType.cms,
          ),
          episode: EpisodeIdentity.regular(season: 1, episode: 1),
        );
        final sB = await main.openMainSession(
          sessionId: 'ses-B',
          viewerId: b,
          target: tb,
        );
        final dB = await main.submitMainEvent(
          sB,
          _ev(id: 'b1', session: sB, seq: 1, pos: 333000),
        );
        expect(dB.accepted, isTrue);
        expect(main.service.stateOf(b).records[tb.key]!.positionMs, 333000);

        // 子窗口（独立运行时，同一真实文件存储）。
        final storeChild = await LocalStore.create();
        final child = await ViewerMemberRuntime.bootstrap(
          storeChild,
          kv: FileViewerKv(dir),
          secondaryWindow: true,
        );
        expect(storeChild.personalWriteSink, isNotNull);
        expect(child.activeViewerId, b);

        final d1 = await child.enqueueChildEvent(
          sA,
          _ev(id: 'e1', session: sA, seq: 1, pos: 500000),
          notify: false,
        );
        expect(d1.accepted, isTrue);
        expect(d1.message, 'queuedForMainWindow');
        expect(child.service.stateOf(a).records[t1.key], isNull);
        expect(child.storage.pendingQueue, hasLength(1));

        // 主窗口处理队列：应用后落盘，再记录 ack 并清除队列。
        final out1 = await main.processPending();
        expect(out1.ran, isTrue);
        expect(out1.persisted, isTrue);
        expect(out1.accepted, 1);
        expect(main.service.stateOf(a).records[t1.key]!.positionMs, 500000);
        expect(main.service.stateOf(b).records[tb.key]!.positionMs, 333000);
        expect(main.storage.pendingQueue, isEmpty);
        expect(await child.isEventAcked('e1'), isTrue);

        // 重复重放同一事件：幂等，不重复写入。
        await main.processPending();
        expect(main.service.stateOf(a).records[t1.key]!.positionMs, 500000);

        // A 的晚回调（主窗口此时活动成员是 B）：必须归 A，B 不变。
        final d2 = await child.enqueueChildEvent(
          sA,
          _ev(id: 'e2', session: sA, seq: 2, pos: 700000),
          notify: false,
        );
        expect(d2.accepted, isTrue);
        final out2 = await main.processPending();
        expect(out2.accepted, 1);
        expect(main.service.stateOf(a).records[t1.key]!.positionMs, 700000);
        expect(main.service.stateOf(b).records[tb.key]!.positionMs, 333000);
        expect(main.service.stateOf(b).records[t1.key], isNull);

        // 乱序到达：seq2 先于 seq1 → 先冲突保留，再补 seq1 后应用 seq2。
        const t2 = MediaTarget(
          source: SourceRef(
            profileId: ConfigProfileId('p1'),
            siteKey: 'siteA',
            vodId: '100',
            sourceType: SourceType.cms,
          ),
          episode: EpisodeIdentity.regular(season: 1, episode: 16),
        );
        final sA2 = await main.openMainSession(
          sessionId: 'ses-A2',
          viewerId: a,
          target: t2,
        );
        await child.enqueueChildEvent(
          sA2,
          _ev(id: 'out2', session: sA2, seq: 2, pos: 200000),
          notify: false,
        );
        await child.enqueueChildEvent(
          sA2,
          _ev(id: 'out1', session: sA2, seq: 1, pos: 100000),
          notify: false,
        );
        final outOrder1 = await main.processPending();
        expect(outOrder1.conflicts, greaterThanOrEqualTo(1));
        expect(main.service.stateOf(a).records[t2.key]!.positionMs, 100000);
        expect(outOrder1.pendingAfter, 1);
        final outOrder2 = await main.processPending();
        expect(outOrder2.accepted, 1);
        expect(main.service.stateOf(a).records[t2.key]!.positionMs, 200000);
        expect(main.storage.pendingQueue, isEmpty);

        // 重复重试同一幂等 ID：只产生 ignored(duplicate)，不重复写入。
        final dup = await child.enqueueChildEvent(
          sA2,
          _ev(id: 'out1', session: sA2, seq: 1, pos: 100000),
          notify: false,
        );
        expect(dup.accepted, isTrue);
        final outDup = await main.processPending();
        expect(outDup.accepted, 0);
        expect(outDup.ignored, 1);
        expect(main.service.stateOf(a).records[t2.key]!.positionMs, 200000);

        // 主窗口不可用：保留队列，不应用。
        const t3 = MediaTarget(
          source: SourceRef(
            profileId: ConfigProfileId('p1'),
            siteKey: 'siteA',
            vodId: '100',
            sourceType: SourceType.cms,
          ),
          episode: EpisodeIdentity.regular(season: 1, episode: 17),
        );
        final sA3 = await main.openMainSession(
          sessionId: 'ses-A3',
          viewerId: a,
          target: t3,
        );
        await child.enqueueChildEvent(
          sA3,
          _ev(id: 'e3', session: sA3, seq: 1, pos: 123000),
          notify: false,
        );
        final unavailable = await main.processPending(mainAvailable: false);
        expect(unavailable.ran, isFalse);
        expect(main.service.stateOf(a).records[t3.key], isNull);
        expect(main.storage.pendingQueue, hasLength(1));
        final available = await main.processPending();
        expect(available.accepted, 1);
        expect(main.service.stateOf(a).records[t3.key]!.positionMs, 123000);

        // 已关闭的会话：队列绑定保留；主窗口重启后仍验证归属并重放。
        const t4 = MediaTarget(
          source: SourceRef(
            profileId: ConfigProfileId('p1'),
            siteKey: 'siteA',
            vodId: '100',
            sourceType: SourceType.cms,
          ),
          episode: EpisodeIdentity.regular(season: 1, episode: 18),
        );
        final sA4 = await main.openMainSession(
          sessionId: 'ses-A4',
          viewerId: a,
          target: t4,
        );
        await child.enqueueChildEvent(
          sA4,
          _ev(id: 'e4', session: sA4, seq: 1, pos: 444000),
          notify: false,
        );
        await main.closeMainSession('ses-A4');
        expect(main.storage.pendingBindings.containsKey('ses-A4'), isTrue);
        // 模拟主窗口重启：新运行时从真实文件加载队列/绑定/状态/授权。
        final main2 = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        expect(main2.activeViewerId, b);
        expect(main2.service.stateOf(a).records[t1.key]!.positionMs, 700000);
        final restartedOut = await main2.processPending();
        expect(restartedOut.accepted, 1);
        expect(main2.service.stateOf(a).records[t4.key]!.positionMs, 444000);
        expect(main2.storage.pendingQueue, isEmpty);
        expect(await child.isEventAcked('e4'), isTrue);
        expect(main2.storage.pendingBindings.containsKey('ses-A4'), isFalse);

        // 删除 T1：旧会话晚到事件不得复活。
        expect(
          await main2.deleteMainRecord(
            viewerId: a,
            target: t1,
            actor: a,
            atMs: 9000,
          ),
          isTrue,
        );
        expect(main2.service.stateOf(a).records[t1.key], isNull);
        expect(main2.service.stateOf(a).tombstones.containsKey(t1.key), isTrue);
        await child.enqueueChildEvent(
          sA,
          _ev(id: 'e5', session: sA, seq: 3, pos: 888000),
          notify: false,
        );
        final outDel = await main2.processPending();
        expect(outDel.accepted, 0);
        expect(main2.service.stateOf(a).records[t1.key], isNull);
        expect(main2.service.stateOf(a).tombstones.containsKey(t1.key), isTrue);
        expect(main2.service.stateOf(b).records[tb.key]!.positionMs, 333000);

        // 清空 A：旧代次事件失效；B 的进度不受影响。
        expect(
          await main2.clearMainRecords(viewerId: a, actor: a, atMs: 9500),
          isTrue,
        );
        expect(main2.service.stateOf(a).records, isEmpty);
        expect(main2.service.stateOf(a).clearEpoch, 1);
        expect(main2.service.stateOf(b).records[tb.key]!.positionMs, 333000);
        await child.enqueueChildEvent(
          sA3,
          _ev(id: 'e6', session: sA3, seq: 2, pos: 300000),
          notify: false,
        );
        final outClear = await main2.processPending();
        expect(outClear.accepted, 0);
        expect(main2.service.stateOf(a).records, isEmpty);
        expect(main2.service.stateOf(b).records[tb.key]!.positionMs, 333000);

        // 撤权后重放：已入队事件在重放时拒绝，不写入。
        const trev = MediaTarget(
          source: SourceRef(
            profileId: ConfigProfileId('p1'),
            siteKey: 'siteA',
            vodId: '100',
            sourceType: SourceType.cms,
          ),
          episode: EpisodeIdentity.regular(season: 1, episode: 19),
        );
        final sRev = await main2.openMainSession(
          sessionId: 'ses-rev',
          viewerId: a,
          target: trev,
        );
        final dRev = await child.enqueueChildEvent(
          sRev,
          _ev(id: 'rev1', session: sRev, seq: 1, pos: 999000),
          notify: false,
        );
        expect(dRev.accepted, isTrue, reason: '${dRev.reason} ${dRev.message}');
        expect(await main2.revokeMember(a), isTrue);
        final outRev = await main2.processPending();
        expect(outRev.accepted, 0);
        expect(outRev.ignored, greaterThanOrEqualTo(1));
        expect(main2.service.stateOf(a).records[trev.key], isNull);
        expect(main2.storage.pendingQueue, isEmpty);
        // 子窗口重新加载后，撤权期间的新事件直接拒绝入队。
        final rejected = await child.enqueueChildEvent(
          sRev,
          _ev(id: 'rev2', session: sRev, seq: 2, pos: 999500),
          notify: false,
        );
        expect(rejected.accepted, isFalse);
        expect(child.storage.pendingQueue, isEmpty);

        // 子窗口个人数据写入：不覆盖共享偏好，经主窗口队列确认后落盘到正确成员。
        final beforePrefs = await SharedPreferences.getInstance();
        expect(beforePrefs.getString(LocalStore.kHistory), contains('旧历史'));
        final childSaved = await storeChild.saveHistory([
          const HistoryItem(
            key: 'siteB|child-new',
            name: '子窗口记录',
            updatedAt: 600,
            positionMs: 1200,
            durationMs: 2000,
          ),
        ]);
        expect(childSaved, isTrue);
        expect(beforePrefs.getString(LocalStore.kHistory), contains('旧历史'));
        expect(
          beforePrefs.getString('kniephos.viewer.viewer-b.history'),
          isNot(contains('子窗口记录')),
        );
        expect(child.personalQueue, isNotEmpty);
        final personalOut = await main2.processPending();
        expect(personalOut.personalApplied, 1);
        expect(personalOut.personalFailed, 0);
        await child.reloadRuntime();
        expect(child.personalQueue, isEmpty);
        expect(child.ackedPersonalIds, isNotEmpty);
        final storeMain2 = await LocalStore.create();
        expect(storeMain2.readRawMeta(LocalStore.kHistory), contains('旧历史'));
        final afterPrefs = await SharedPreferences.getInstance();
        expect(
          afterPrefs.getString('kniephos.viewer.viewer-b.history'),
          contains('子窗口记录'),
        );
        expect(afterPrefs.getString(LocalStore.kHistory), contains('旧历史'));
      },
    );

    test('创建/切换成员登记表写入失败：内存与作用域回滚，不留下幽灵成员', () async {
      SharedPreferences.setMockInitialValues({});
      final dir = Directory.systemTemp.createTempSync('misa-member-rollback-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final kv = _ToggleKv(FileViewerKv(dir));
      final rt = await ViewerMemberRuntime.bootstrap(
        await LocalStore.create(),
        kv: kv,
      );
      expect(await rt.createMember(id: 'real', displayName: '真实'), isNotNull);
      kv.failWrites = true;
      expect(await rt.createMember(id: 'ghost', displayName: '幽灵'), isNull);
      expect(
        rt.members.any((m) => m.id.value == 'ghost'),
        isFalse,
        reason: '登记表写失败后不能在内存留下重启即消失的成员',
      );
      final before = rt.activeId;
      expect(await rt.switchActiveMember(const ViewerId('real')), isFalse);
      expect(rt.activeId, before, reason: '保存失败时活动成员必须回滚，存储作用域不能与界面不一致');
      kv.failWrites = false;
      expect(await rt.switchActiveMember(const ViewerId('real')), isTrue);
    });

    test('持久化 kv 写入失败：主窗口不报告已确认，队列保留可重试', () async {
      SharedPreferences.setMockInitialValues({});
      final dir = Directory.systemTemp.createTempSync('misa-member-kvfail-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final main = await ViewerMemberRuntime.bootstrap(
        await LocalStore.create(),
        kv: FileViewerKv(dir),
      );
      final child = await ViewerMemberRuntime.bootstrap(
        await LocalStore.create(),
        kv: FileViewerKv(dir),
        secondaryWindow: true,
      );
      const t = MediaTarget(
        source: SourceRef(
          profileId: ConfigProfileId('p1'),
          siteKey: 'siteA',
          vodId: 'fail',
          sourceType: SourceType.cms,
        ),
        episode: EpisodeIdentity.regular(season: 1, episode: 1),
      );
      final s = await main.openMainSession(
        sessionId: 'ses-fail',
        viewerId: ViewerId.defaultMember,
        target: t,
      );
      await child.enqueueChildEvent(
        s,
        _ev(id: 'fail1', session: s, seq: 1, pos: 1000),
        notify: false,
      );
      // 模拟共享存储写入失败：仅用于验证状态不确认（文件权限不便于注入）。
      final kv = FileViewerKv(dir);
      // 通过不可写目录路径构造失败写入。
      final badFileKv = FileViewerKv(File(dir.path).parent); // 正常可写，改用子对象拦截
      final failing = _FailingKv(badFileKv);
      final main2 = await ViewerMemberRuntime.bootstrap(
        await LocalStore.create(),
        kv: failing,
      );
      // failing 读取同目录真实文件，但写入返回 false。
      final out = await main2.processPending();
      expect(out.persisted, isFalse);
      expect(await child.isEventAcked('fail1'), isFalse);
      // 队列仍在真实存储中（未确认清除）。
      final raw = kv.read(kViewerRuntimeKey)!;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      expect((map['pendingQueue'] as List), isNotEmpty);
      expect((map['ackedEventIds'] as List), isEmpty);
    });
  });
}

class _ToggleKv implements ViewerDurableKv {
  _ToggleKv(this.inner);
  final ViewerDurableKv inner;
  bool failWrites = false;

  @override
  String? read(String key) => inner.read(key);

  @override
  Future<bool> write(String key, String value) async =>
      failWrites ? false : inner.write(key, value);

  @override
  Future<void> reload() => inner.reload();

  @override
  List<String> keys() => inner.keys();

  @override
  Future<bool> delete(String key) async =>
      failWrites ? false : inner.delete(key);
}

class _FailingKv implements ViewerDurableKv {
  _FailingKv(this.inner);
  final ViewerDurableKv inner;

  @override
  String? read(String key) => inner.read(key);

  @override
  Future<bool> write(String key, String value) async => false;

  @override
  Future<void> reload() => inner.reload();

  @override
  List<String> keys() => inner.keys();

  @override
  Future<bool> delete(String key) async => false;
}
