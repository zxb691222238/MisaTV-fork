import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/sync/history_sync.dart';
import 'package:kniephos/services/sync/sync_bundle.dart';
import 'package:kniephos/services/viewer/legacy_sync_guard.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:kniephos/services/viewer/progress_service.dart';

const _a = ViewerId('viewer-a');
const _b = ViewerId('viewer-b');

MediaTarget _target({String site = 'site-a', String vod = '1001'}) =>
    MediaTarget(
      source: SourceRef(
        profileId: const ConfigProfileId('sub-main'),
        siteKey: site,
        vodId: vod,
        sourceType: SourceType.cms,
      ),
      episode: const EpisodeIdentity.regular(season: 1, episode: 16),
    );

PendingProgressEvent _event(
  PlaybackSession session, {
  required String id,
  required int seq,
  required int positionMs,
}) => PendingProgressEvent(
  idempotencyId: id,
  sessionId: session.sessionId,
  viewerId: session.viewerId,
  target: session.target,
  clearEpoch: session.clearEpoch,
  recordGeneration: session.recordGeneration,
  seq: seq,
  positionMs: positionMs,
  durationMs: 2700000,
);

void main() {
  group('01C-2 C 会话归属、待确认重放与同步包边界', () {
    test('同时开 A/B 合法会话：A 参数配自洽 B 事件：直接提交与流转均拒绝，两边状态和回传列表不变', () {
      final auth = AuthorizationRegistry()
        ..authorize(_a, credentialRef: 'ref-a')
        ..authorize(_b, credentialRef: 'ref-b');
      final service = ViewerProgressService(auth: auth);
      service.registerLocalViewer(_a);
      service.registerLocalViewer(_b);
      final targetA = _target(site: 'site-a', vod: '1');
      final targetB = _target(site: 'site-b', vod: '2');
      final sessionA = service.openSession(
        sessionId: 'A-1',
        viewerId: _a,
        target: targetA,
      );
      final sessionB = service.openSession(
        sessionId: 'B-1',
        viewerId: _b,
        target: targetB,
      );
      final b1 = service.submitEvent(
        sessionB,
        _event(sessionB, id: 'b-1', seq: 1, positionMs: 100),
      );
      expect(b1.accepted, isTrue);
      final stateABefore = service.stateOf(_a);
      final stateBBefore = service.stateOf(_b);
      final deliveriesBefore = List<Map<String, dynamic>>.from(
        service.storage.transferDeliveries,
      );

      // B 事件字段完全自洽，但调用方传的是 A 会话。
      final forged = _event(sessionB, id: 'b-2', seq: 2, positionMs: 999);
      final direct = service.submitEvent(sessionA, forged);
      expect(direct.outcome, ProgressOutcome.conflict);
      expect(direct.reason, MergeReason.sessionBindingMismatch);
      // 流转同样拒绝，不记入回传列表。
      final transfer = service.transferSession(
        session: sessionA,
        recipient: _a,
        explicitlyBound: true,
        event: forged,
      );
      expect(transfer.delivered, isFalse);
      expect(transfer.persisted, isFalse);
      expect(transfer.reason, MergeReason.sessionBindingMismatch);
      expect(
        service.storage.transferDeliveries.length,
        deliveriesBefore.length,
      );
      // 两边状态完全不变。
      expect(service.stateOf(_a).records, stateABefore.records);
      expect(service.stateOf(_b).records, stateBBefore.records);
      expect(service.stateOf(_b).records[targetB.key]!.positionMs, 100);
      expect(service.stateOf(_a).records, isEmpty);
    });

    test('子窗口入队后关闭再重启：最小绑定可重放；撤权/删除/清空/新会话接管均复查并拒绝', () {
      final auth = AuthorizationRegistry()
        ..authorize(_a, credentialRef: 'ref-a');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      service.registerLocalViewer(_a);
      final target = _target();

      // 入队 → 关闭会话 → 重启（新服务实例，同一存储）→ 重放成功。
      final child = service.registerChildSession(
        sessionId: 'child-restart',
        viewerId: _a,
        target: target,
      );
      expect(
        service
            .enqueueChildIncrement(
              child,
              _event(child, id: 'c-1', seq: 1, positionMs: 100000),
            )
            .accepted,
        isTrue,
      );
      service.closeSession(child);
      expect(storage.childSessions, isEmpty);
      expect(storage.pendingBindings.containsKey('child-restart'), isTrue);
      final restarted = ViewerProgressService(storage: storage, auth: auth);
      final replayed = restarted.replayPendingQueue(acknowledge: true);
      expect(replayed.accepted, 1);
      expect(replayed.pendingAfter, 0);
      expect(restarted.stateOf(_a).records[target.key]!.positionMs, 100000);
      expect(storage.pendingBindings, isEmpty);

      // 撤权后禁止新入队；入队后撤权的事件在重放时丢弃且不改状态。
      final child2 = restarted.registerChildSession(
        sessionId: 'child-revoke',
        viewerId: _a,
        target: _target(vod: '2'),
      );
      expect(
        restarted
            .enqueueChildIncrement(
              child2,
              _event(child2, id: 'c-2', seq: 1, positionMs: 120000),
            )
            .accepted,
        isTrue,
      );
      auth.revoke(_a);
      final denied = restarted.registerChildSession(
        sessionId: 'child-revoked-new',
        viewerId: _a,
        target: _target(vod: '3'),
      );
      final deniedEnqueue = restarted.enqueueChildIncrement(
        denied,
        _event(denied, id: 'c-denied', seq: 1, positionMs: 1000),
      );
      expect(deniedEnqueue.outcome, ProgressOutcome.ignored);
      expect(
        deniedEnqueue.reason,
        anyOf(MergeReason.sessionRevoked, MergeReason.unauthorized),
      );
      expect(storage.pendingQueue.length, 1, reason: '只保留撤权前入队的那条');
      final restart2 = ViewerProgressService(storage: storage, auth: auth);
      final replayedRevoked = restart2.replayPendingQueue();
      expect(replayedRevoked.ignored, 1);
      expect(replayedRevoked.pendingAfter, 0);
      expect(
        restart2.stateOf(_a).records.containsKey(_target(vod: '2').key),
        isFalse,
      );

      // 重新授权：入队后删除记录 → 重放丢弃。
      auth.authorize(_a, credentialRef: 'ref-a2');
      final targetDelete = _target(vod: '4');
      final child3 = restart2.registerChildSession(
        sessionId: 'child-delete',
        viewerId: _a,
        target: targetDelete,
      );
      restart2.enqueueChildIncrement(
        child3,
        _event(child3, id: 'c-del', seq: 1, positionMs: 130000),
      );
      final del = restart2.deleteRecord(
        viewerId: _a,
        target: targetDelete,
        actor: _a,
      );
      expect(del.ok, isTrue);
      final replayedDelete = ViewerProgressService(
        storage: storage,
        auth: auth,
      ).replayPendingQueue();
      expect(replayedDelete.ignored, 1);
      expect(replayedDelete.pendingAfter, 0);
      expect(
        restart2.stateOf(_a).records.containsKey(targetDelete.key),
        isFalse,
      );

      // 入队后清空成员记录 → 重放丢弃。
      final targetClear = _target(vod: '5');
      final child4 = restart2.registerChildSession(
        sessionId: 'child-clear',
        viewerId: _a,
        target: targetClear,
      );
      restart2.enqueueChildIncrement(
        child4,
        _event(child4, id: 'c-clear', seq: 1, positionMs: 140000),
      );
      final clear = restart2.clearRecords(viewerId: _a, actor: _a);
      expect(clear.ok, isTrue);
      final replayedClear = ViewerProgressService(
        storage: storage,
        auth: auth,
      ).replayPendingQueue();
      expect(replayedClear.ignored, 1);
      expect(
        replayedClear.decisions.single.reason,
        MergeReason.clearedStaleEpoch,
      );
      expect(restart2.stateOf(_a).records, isEmpty);

      // 新会话接管同一目标：旧子窗口待确认事件作废，新会话进度保留。
      final targetTakeover = _target(vod: '6');
      final child5 = restart2.registerChildSession(
        sessionId: 'child-old',
        viewerId: _a,
        target: targetTakeover,
      );
      restart2.enqueueChildIncrement(
        child5,
        _event(child5, id: 'c-old', seq: 1, positionMs: 150000),
      );
      final newSession = restart2.openSession(
        sessionId: 'main-new',
        viewerId: _a,
        target: targetTakeover,
      );
      final newSubmit = restart2.submitEvent(
        newSession,
        _event(newSession, id: 'new-1', seq: 1, positionMs: 250000),
      );
      expect(newSubmit.accepted, isTrue);
      final replayedTakeover = ViewerProgressService(
        storage: storage,
        auth: auth,
      ).replayPendingQueue();
      expect(replayedTakeover.ignored, 1);
      expect(
        replayedTakeover.decisions.single.reason,
        MergeReason.sessionSuperseded,
      );
      expect(
        restart2.stateOf(_a).records[targetTakeover.key]!.positionMs,
        250000,
      );
    });

    test('永久无效项隔离不阻塞下一条；缺号重试有界后隔离', () {
      final auth = AuthorizationRegistry()
        ..authorize(_a, credentialRef: 'ref-a');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      service.registerLocalViewer(_a);
      final target = _target();
      final child = service.registerChildSession(
        sessionId: 'child-mix',
        viewerId: _a,
        target: target,
      );
      service.enqueueChildIncrement(
        child,
        _event(child, id: 'valid-1', seq: 1, positionMs: 111000),
      );
      // 插入绑定不匹配的永久无效项（同 sessionId，但目标字段不一致）。
      final badEvent = PendingProgressEvent(
        idempotencyId: 'bad-binding',
        sessionId: child.sessionId,
        viewerId: _a,
        target: _target(vod: 'other'),
        clearEpoch: child.clearEpoch,
        recordGeneration: child.recordGeneration,
        seq: 1,
        positionMs: 1,
        durationMs: 10,
      );
      storage.pendingQueue.insert(0, badEvent.toJson());
      final summary = service.replayPendingQueue();
      expect(summary.quarantined, 1);
      expect(summary.accepted, 1);
      expect(summary.pendingAfter, 0);
      expect(storage.quarantined.length, 1);
      expect(service.stateOf(_a).records[target.key]!.positionMs, 111000);

      // 缺号重试有界：seq=3 无 seq=1/2 时最多重试 3 次后隔离，不无限重排。
      final storage2 = InMemoryViewerStorage();
      final service2 = ViewerProgressService(storage: storage2, auth: auth);
      final targetGap = _target(vod: 'gap');
      final childGap = service2.registerChildSession(
        sessionId: 'child-gap',
        viewerId: _a,
        target: targetGap,
      );
      service2.enqueueChildIncrement(
        childGap,
        _event(childGap, id: 'gap-3', seq: 3, positionMs: 300000),
      );
      final targetOk = _target(vod: 'ok');
      final childOk = service2.registerChildSession(
        sessionId: 'child-ok',
        viewerId: _a,
        target: targetOk,
      );
      service2.enqueueChildIncrement(
        childOk,
        _event(childOk, id: 'ok-1', seq: 1, positionMs: 50000),
      );
      final r1 = service2.replayPendingQueue();
      expect(r1.accepted, 1);
      expect(r1.pendingAfter, 1);
      final r2 = service2.replayPendingQueue();
      expect(r2.pendingAfter, 1);
      final r3 = service2.replayPendingQueue();
      expect(r3.pendingAfter, 0);
      expect(storage2.quarantined, isNotEmpty);
      expect(service2.stateOf(_a).records[targetOk.key]!.positionMs, 50000);
    });

    test('同步包：900→回拖120→纯删除→重放旧包不复活→明确重播可达；跨会话冲突不猜', () {
      final authA = AuthorizationRegistry()
        ..authorize(_a, credentialRef: 'ref');
      final authB = AuthorizationRegistry()
        ..authorize(_a, credentialRef: 'ref');
      final serviceA = ViewerProgressService(auth: authA);
      final serviceB = ViewerProgressService(auth: authB);
      serviceA.registerLocalViewer(_a);
      serviceB.registerLocalViewer(_a);
      final target = _target();
      final sessionA = serviceA.openSession(
        sessionId: 'A-sync',
        viewerId: _a,
        target: target,
      );
      expect(
        serviceA
            .submitEvent(
              sessionA,
              _event(sessionA, id: 'a1', seq: 1, positionMs: 900000),
            )
            .accepted,
        isTrue,
      );
      // 两端先同步 900 秒。
      final bundle900 = serviceA.exportBundle(_a);
      final sync1 = serviceB.importBundle(
        bundle: bundle900,
        localViewerId: _a,
        pairedExplicitly: true,
      );
      expect(sync1.appliedRecords, 1);
      expect(serviceB.stateOf(_a).records[target.key]!.positionMs, 900000);

      // A 回拖到 120 秒（同写入会话更高序号），B 接收较新合法进度。
      expect(
        serviceA
            .submitEvent(
              sessionA,
              _event(sessionA, id: 'a2', seq: 2, positionMs: 120000),
            )
            .accepted,
        isTrue,
      );
      final bundle120 = serviceA.exportBundle(_a);
      final sync2 = serviceB.importBundle(
        bundle: bundle120,
        localViewerId: _a,
        pairedExplicitly: true,
      );
      expect(sync2.appliedRecords, 1);
      expect(sync2.rejectedRecords, 0);
      expect(serviceB.stateOf(_a).records[target.key]!.positionMs, 120000);
      expect(serviceB.stateOf(_a).records[target.key]!.lastSeq, 2);

      // A 删除记录：纯删除包（无记录正文，仅更新墓碑）。
      final deleted = serviceA.deleteRecord(
        viewerId: _a,
        target: target,
        actor: _a,
      );
      expect(deleted.ok, isTrue);
      final pureDelete = serviceA.exportBundle(_a);
      expect(pureDelete.records, isEmpty);
      expect(pureDelete.tombstones, hasLength(1));
      final syncDelete = serviceB.importBundle(
        bundle: pureDelete,
        localViewerId: _a,
        pairedExplicitly: true,
      );
      expect(syncDelete.applied, isTrue);
      expect(syncDelete.appliedTombstones, 1);
      expect(syncDelete.appliedRecords, 0);
      expect(serviceB.stateOf(_a).records.containsKey(target.key), isFalse);
      expect(serviceB.stateOf(_a).tombstones[target.key]!.recordGeneration, 1);

      // 重放旧包（900 与 120）：删除生效，旧记录不复活。
      for (final old in [bundle900, bundle120]) {
        final replay = serviceB.importBundle(
          bundle: old,
          localViewerId: _a,
          pairedExplicitly: true,
        );
        expect(replay.appliedRecords, 0);
        expect(replay.applied, isFalse);
        expect(replay.rejectedRecords, 1);
        expect(
          replay.reasons.single,
          anyOf(MergeReason.deletedTombstone, MergeReason.staleGeneration),
        );
        expect(serviceB.stateOf(_a).records.containsKey(target.key), isFalse);
      }

      // A 明确重新播放：同代新会话新记录可同步到达 B。
      final replaySession = serviceA.openSession(
        sessionId: 'A-replay',
        viewerId: _a,
        target: target,
        explicitReplay: true,
      );
      expect(replaySession.recordGeneration, 1);
      expect(
        serviceA
            .submitEvent(
              replaySession,
              _event(replaySession, id: 'r1', seq: 1, positionMs: 300000),
            )
            .accepted,
        isTrue,
      );
      final bundleReplay = serviceA.exportBundle(_a);
      expect(bundleReplay.records, hasLength(1));
      final syncReplay = serviceB.importBundle(
        bundle: bundleReplay,
        localViewerId: _a,
        pairedExplicitly: true,
      );
      expect(syncReplay.appliedRecords, 1);
      expect(serviceB.stateOf(_a).records[target.key]!.positionMs, 300000);
      expect(serviceB.stateOf(_a).records[target.key]!.recordGeneration, 1);
      // 旧包再次重放仍不复活。
      final oldAgain = serviceB.importBundle(
        bundle: bundle900,
        localViewerId: _a,
        pairedExplicitly: true,
      );
      expect(oldAgain.appliedRecords, 0);
      expect(serviceB.stateOf(_a).records[target.key]!.positionMs, 300000);

      // 跨会话冲突（不同写入会话、同代更高序号）：拒绝且不猜测覆盖本地。
      final rogueBundle = ViewerSyncBundle(
        viewerId: _a,
        clearEpoch: 0,
        records: [
          ProgressRecord(
            viewerId: _a,
            target: target,
            positionMs: 777000,
            durationMs: 2700000,
            recordGeneration: 1,
            lastSeq: 99,
            writerSessionId: 'rogue-session',
            updatedAtMs: 1234,
            clearEpoch: 0,
          ),
        ],
      );
      final conflict = serviceB.importBundle(
        bundle: rogueBundle,
        localViewerId: _a,
        pairedExplicitly: true,
      );
      expect(conflict.appliedRecords, 0);
      expect(conflict.rejectedRecords, 1);
      expect(conflict.reasons, contains(MergeReason.concurrentWriterConflict));
      expect(serviceB.stateOf(_a).records[target.key]!.positionMs, 300000);
      expect(
        serviceB.stateOf(_a).records[target.key]!.writerSessionId,
        'A-replay',
      );
    });

    test('importBundle 依据设备+成员实际配对解析；未来清空代次待确认；逐条验证归属与删除标记', () {
      final auth = AuthorizationRegistry()
        ..authorize(_a, credentialRef: 'ref-a');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      const localViewer = ViewerId('viewer-local');
      const remoteViewer = ViewerId('viewer-remote');
      service.registerLocalViewer(localViewer);
      final target = _target();
      final registry = ViewerPairingRegistry([
        const ViewerPairing(
          pairingId: 'pair-1',
          localDeviceId: 'dev-local',
          localViewerId: localViewer,
          remoteDeviceId: 'dev-remote',
          remoteViewerId: remoteViewer,
        ),
      ]);
      ProgressRecord remoteRecord({
        required ViewerId viewer,
        int pos = 400000,
        String writer = 'remote-session',
        int gen = 0,
        int seq = 1,
      }) => ProgressRecord(
        viewerId: viewer,
        target: target,
        positionMs: pos,
        durationMs: 2700000,
        recordGeneration: gen,
        lastSeq: seq,
        writerSessionId: writer,
        updatedAtMs: 1000,
        clearEpoch: 0,
      );

      final remoteBundle = ViewerSyncBundle(
        viewerId: remoteViewer,
        clearEpoch: 0,
        records: [remoteRecord(viewer: remoteViewer)],
      );
      // 仅凭 pairedExplicitly=true 但设备/成员未真正配对 → 不合并。
      final unresolved = service.importBundle(
        bundle: remoteBundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-other',
      );
      expect(unresolved.applied, isFalse);
      expect(unresolved.pendingUnknown, isTrue);
      expect(unresolved.reasons, contains(MergeReason.notPaired));
      expect(service.stateOf(localViewer).records, isEmpty);

      // 实际配对：远端 R 明确配到不同 ID 本地 L → 导入落到 L，R 不产生本地状态。
      final mapped = service.importBundle(
        bundle: remoteBundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
      );
      expect(mapped.applied, isTrue);
      expect(mapped.appliedRecords, 1);
      final localRec = service.stateOf(localViewer).records[target.key]!;
      expect(localRec.positionMs, 400000);
      expect(localRec.viewerId, localViewer);
      expect(service.stateOf(remoteViewer).records, isEmpty);

      // 逐条归属：远端包里混入 viewerId 不属于该成员记录的条目被拒绝。
      final mixedOwnership = ViewerSyncBundle(
        viewerId: remoteViewer,
        clearEpoch: 0,
        records: [
          remoteRecord(viewer: remoteViewer, pos: 450000, seq: 2),
          remoteRecord(viewer: _b, pos: 999000),
        ],
      );
      final mixed = service.importBundle(
        bundle: mixedOwnership,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
      );
      expect(mixed.reasons, contains(MergeReason.wrongViewer));
      expect(
        service.stateOf(localViewer).records[target.key]!.positionMs,
        450000,
      );

      // 未来清空代次：待确认，不自动应用。
      final futureClear = ViewerSyncBundle(
        viewerId: remoteViewer,
        clearEpoch: 2,
        records: [remoteRecord(viewer: remoteViewer, pos: 500000)],
      );
      final future = service.importBundle(
        bundle: futureClear,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
      );
      expect(future.applied, isFalse);
      expect(future.pendingConfirmation, isTrue);
      expect(future.reasons, contains(MergeReason.futureBundleClearEpoch));
      expect(
        service.stateOf(localViewer).records[target.key]!.positionMs,
        450000,
      );

      // 删除标记：纯墓碑包删除本地记录。
      final deleteBundle = ViewerSyncBundle(
        viewerId: remoteViewer,
        clearEpoch: 0,
        tombstones: [
          RecordTombstone(
            targetKey: target.key,
            recordGeneration: 1,
            deletedAtMs: 2000,
            deletedBySessionId: 'delete:viewer-remote',
            clearEpoch: 0,
          ),
        ],
      );
      final deleted = service.importBundle(
        bundle: deleteBundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
      );
      expect(deleted.applied, isTrue);
      expect(deleted.appliedTombstones, 1);
      expect(
        service.stateOf(localViewer).records.containsKey(target.key),
        isFalse,
      );
    });

    test('旧 v2 兼容守卫：单条删除与全量清空版本均检查，包内自身清空/删除也隔离', () {
      final itemA = HistoryItem(
        key: 'site|v-older',
        name: '旧版本',
        updatedAt: 1000,
        positionMs: 1,
      );
      final itemB = HistoryItem(
        key: 'site|v-equal',
        name: '等于清空',
        updatedAt: 5000,
        positionMs: 1,
      );
      final itemC = HistoryItem(
        key: 'site|v-newer',
        name: '清空后重播',
        updatedAt: 6000,
        positionMs: 1,
      );
      final itemD = HistoryItem(
        key: 'site|v-missing',
        name: '缺版本',
        updatedAt: 7000,
        positionMs: 1,
      );
      const clear = '0000000000005000|local:clear';
      final bundle = SyncBundle(
        history: HistorySyncSnapshot(
          items: [itemA, itemB, itemC, itemD],
          itemVersions: {
            itemA.key: '0000000000001000|d:1',
            itemB.key: '0000000000005000|d:2',
            itemC.key: '0000000000006000|d:3',
          },
        ),
      );
      final intake = intakeLegacyV2History(
        bundle: bundle,
        localDeletedVersions: const {},
        localClearVersion: clear,
      );
      expect(intake.acceptedKeys, [itemC.key]);
      expect(intake.quarantinedKeys.toSet(), {itemA.key, itemB.key, itemD.key});
      expect(
        intake.conflictReasons[itemA.key],
        LegacyConflictReason.notNewerThanClearVersion,
      );
      expect(
        intake.conflictReasons[itemB.key],
        LegacyConflictReason.notNewerThanClearVersion,
      );
      expect(
        intake.conflictReasons[itemD.key],
        LegacyConflictReason.missingItemVersionForClear,
      );

      // 本地单条删除版本仍生效（进入清空后仍不高于墓碑 → 隔离）。
      final localTombstone = intakeLegacyV2History(
        bundle: bundle,
        localDeletedVersions: {itemC.key: '0000000000007000|d:del'},
        localClearVersion: clear,
      );
      expect(localTombstone.acceptedKeys, isEmpty);
      expect(
        localTombstone.conflictReasons[itemC.key],
        LegacyConflictReason.versionNotNewerThanTombstone,
      );

      // 包内自身删除/清空版本与正文冲突 → 隔离。
      final ownConflict = SyncBundle(
        history: HistorySyncSnapshot(
          items: [itemA, itemB],
          itemVersions: {
            itemA.key: '0000000000001000|d:1',
            itemB.key: '0000000000003000|d:2',
          },
          deletedVersions: {itemA.key: '0000000000002000|own:del'},
          clearVersion: '0000000000005000|own:clear',
        ),
      );
      final own = intakeLegacyV2History(
        bundle: ownConflict,
        localDeletedVersions: const {},
      );
      expect(own.acceptedKeys, isEmpty);
      expect(
        own.conflictReasons[itemA.key],
        LegacyConflictReason.conflictsWithOwnTombstone,
      );
      expect(
        own.conflictReasons[itemB.key],
        LegacyConflictReason.conflictsWithOwnClear,
      );
    });

    test('隐私脱敏：合成敏感标记不出现在队列/同步包/审计/引用键/隔离区', () {
      const secretToken = 'SECRET-TOKEN-9f3a';
      const sensitiveUrl = 'https://kazumi.example/search?token=$secretToken';
      const sensitivePath = r'C:\Users\alice\private\video.mkv';
      final source = SourceRef(
        profileId: const ConfigProfileId(sensitivePath),
        siteKey: 'site-kazumi',
        vodId: sensitiveUrl,
        sourceType: SourceType.unknown,
      );
      const episode = EpisodeIdentity.regular(season: 1, episode: 16);
      final target = MediaTarget(source: source, episode: episode);

      void expectClean(String text) {
        expect(text.contains(secretToken), isFalse);
        expect(text.contains('kazumi.example'), isFalse);
        expect(text.contains('https://'), isFalse);
        expect(text.contains('alice'), isFalse);
        expect(text.contains('private'), isFalse);
        expect(text.contains('C:\\\\Users'), isFalse);
      }

      expectClean(jsonEncode(source.toJson()));
      expectClean(jsonEncode(target.toJson()));
      expectClean(source.encodeKey());
      expectClean(target.key);
      expectClean(source.toString());
      expectClean(target.toString());

      final event = PendingProgressEvent(
        idempotencyId: 'ev-1',
        sessionId: 'session-1',
        viewerId: _a,
        target: target,
        clearEpoch: 0,
        recordGeneration: 0,
        seq: 1,
        positionMs: 1000,
        durationMs: 2700000,
      );
      expectClean(jsonEncode(event.toJson()));
      expectClean(event.toString());

      final record = ProgressRecord(
        viewerId: _a,
        target: target,
        positionMs: 1000,
        durationMs: 2700000,
        recordGeneration: 0,
        lastSeq: 1,
        writerSessionId: 'session-1',
        updatedAtMs: 100,
        clearEpoch: 0,
      );
      expectClean(jsonEncode(record.toJson()));
      expectClean(record.toString());
      final bundle = ViewerSyncBundle(
        viewerId: _a,
        clearEpoch: 0,
        records: [record],
        tombstones: [
          RecordTombstone(
            targetKey: target.key,
            recordGeneration: 1,
            deletedAtMs: 1,
            deletedBySessionId: 'delete:viewer-a',
            clearEpoch: 0,
          ),
        ],
      );
      expectClean(jsonEncode(bundle.toJson()));

      final assoc = TitleAssociation(
        viewerId: _a,
        canonicalTitleId: 'title-safe',
        source: source,
        episode: episode,
        state: AssociationState.split,
        decidedBy: AssociationEvidence.human,
      );
      expectClean(jsonEncode(assoc.toJson()));
      expectClean(jsonEncode(assoc.toAuditJson()));
      expect(assoc.toAuditJson()['containsAddress'], isFalse);

      // 队列与隔离区：事件入队后文本无敏感值；损坏项隔离不原样复制。
      final auth = AuthorizationRegistry()..authorize(_a, credentialRef: 'ref');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      service.registerLocalViewer(_a);
      final child = service.registerChildSession(
        sessionId: sensitiveUrl,
        viewerId: _a,
        target: target,
      );
      expect(
        service
            .enqueueChildIncrement(
              child,
              _event(child, id: 'ev-$secretToken', seq: 1, positionMs: 1000),
            )
            .accepted,
        isTrue,
      );
      expectClean(jsonEncode(storage.pendingQueue));
      // 队列中的安全引用在当前受控进程内仍能重放到正确目标。
      final replay = service.replayPendingQueue();
      expect(replay.accepted, 1);
      expect(service.stateOf(_a).records[target.key]!.positionMs, 1000);

      storage.pendingQueue.add({
        'idempotencyId': 'bad-$secretToken',
        'sessionId': sensitiveUrl,
        'viewerId': sensitivePath,
        'target': {
          'source': {
            'profileId': sensitivePath,
            'siteKey': 'site-kazumi',
            'vodId': sensitiveUrl,
          },
          'episode': {'kind': 'regular', 'season': 1, 'episode': 16},
        },
        'seq': 'oops',
      });
      final badReplay = service.replayPendingQueue();
      expect(badReplay.quarantined, 1);
      expectClean(jsonEncode(storage.quarantined));
      expect(storage.quarantined.single.keys.toSet(), {
        'quarantined',
        'reason',
        'idRef',
        'sessionRef',
        'fieldCount',
      });
      // 同步包导出（状态级）同样无敏感值。
      expectClean(jsonEncode(service.exportBundle(_a).toJson()));
    });
  });
}
