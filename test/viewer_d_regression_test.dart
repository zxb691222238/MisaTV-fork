import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/viewer/legacy_sync_guard.dart';
import 'package:kniephos/services/viewer/migration_drill.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:kniephos/services/viewer/progress_service.dart';

const _viewerA = ViewerId('viewer-a');
const _viewerB = ViewerId('viewer-b');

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
  group('D1 跨进程安全引用稳定与表淘汰', () {
    test('A 序列化 → 空注册表 B/C 三轮读取：引用/目标键/去重/删除匹配不漂移，缺映射提示重新定位', () {
      debugResetViewerSafeRefRegistries();
      const secret = 'SECRET-D1-TOKEN?x=1';
      final source = SourceRef(
        profileId: const ConfigProfileId('sub-$secret'),
        siteKey: 'site-|-$secret',
        vodId: 'https://kazumi.example/?token=$secret',
        sourceType: SourceType.unknown,
      );
      const episode = EpisodeIdentity.regular(season: 1, episode: 16);
      final target = MediaTarget(source: source, episode: episode);
      final targetKeyOriginal = target.key;
      final sourceJson = jsonEncode(source.toJson());
      final targetJson = jsonEncode(target.toJson());

      final event = PendingProgressEvent(
        idempotencyId: 'id-$secret',
        sessionId: 'session-$secret',
        viewerId: _viewerA,
        target: target,
        clearEpoch: 0,
        recordGeneration: 0,
        seq: 1,
        positionMs: 123456,
        durationMs: 2700000,
      );
      final eventJson = jsonEncode(event.toJson());
      final record = ProgressRecord(
        viewerId: _viewerA,
        target: target,
        positionMs: 123456,
        durationMs: 2700000,
        recordGeneration: 0,
        lastSeq: 1,
        writerSessionId: 'session-$secret',
        updatedAtMs: 100,
        clearEpoch: 0,
      );
      final tombstone = RecordTombstone(
        targetKey: targetKeyOriginal,
        recordGeneration: 1,
        deletedAtMs: 200,
        deletedBySessionId: 'session-$secret',
        clearEpoch: 0,
      );
      final tombJson = jsonEncode(tombstone.toJson());
      final bundle = ViewerSyncBundle(
        viewerId: _viewerA,
        clearEpoch: 0,
        records: [record],
        tombstones: [tombstone],
      );
      final bundleJson = jsonEncode(bundle.toJson());
      for (final text in [
        sourceJson,
        targetJson,
        eventJson,
        tombJson,
        bundleJson,
      ]) {
        expect(text.contains(secret), isFalse);
        expect(text.contains('kazumi'), isFalse);
        expect(text.contains('https://'), isFalse);
      }
      final originalSessionIdRef =
          (jsonDecode(eventJson) as Map)['sessionId'] as String;
      final originalIdRef =
          (jsonDecode(eventJson) as Map)['idempotencyId'] as String;
      final tombRef = (jsonDecode(tombJson) as Map)['deletionToken'] as String;
      final expectedEncodedSourceKey = source.encodeKey();

      // 模拟进程 B：清空内存注册表后反复解码/重编码三轮。
      debugResetViewerSafeRefRegistries();
      var currentSourceJson = sourceJson;
      var currentTargetJson = targetJson;
      var currentEventJson = eventJson;
      var currentBundleJson = bundleJson;
      for (var round = 0; round < 3; round++) {
        final decodedSource = SourceRef.tryFromJson(
          jsonDecode(currentSourceJson),
        )!;
        expect(decodedSource.needsRelocation, isTrue);
        expect(decodedSource.safeRef, source.safeRef);
        final decodedTarget = MediaTarget.tryFromJson(
          jsonDecode(currentTargetJson),
        )!;
        expect(decodedTarget.key, targetKeyOriginal);
        final decodedEvent = PendingProgressEvent.tryFromJson(
          jsonDecode(currentEventJson),
        )!;
        expect(decodedEvent.idempotencyId, originalIdRef);
        expect(decodedEvent.sessionId, originalSessionIdRef);
        expect(decodedEvent.target.key, targetKeyOriginal);
        final decodedBundle = ViewerSyncBundle.tryFromJson(
          jsonDecode(currentBundleJson),
        )!;
        expect(decodedBundle.records.single.target.key, targetKeyOriginal);
        expect(decodedBundle.tombstones.single.targetKey, targetKeyOriginal);
        expect(decodedBundle.tombstones.single.token, tombRef);
        expect(
          decodedBundle.records.single.writerSessionId,
          originalSessionIdRef,
        );
        // 重编码再解码引用不变（不二次摘要）。
        final reSourceJson = jsonEncode(decodedSource.toJson());
        final reTargetJson = jsonEncode(decodedTarget.toJson());
        final reEventJson = jsonEncode(decodedEvent.toJson());
        final reBundleJson = jsonEncode(decodedBundle.toJson());
        expect(reSourceJson, currentSourceJson, reason: 'round=$round');
        expect(reTargetJson, currentTargetJson, reason: 'round=$round');
        expect(reEventJson, currentEventJson, reason: 'round=$round');
        expect(reBundleJson, currentBundleJson, reason: 'round=$round');
        expect(decodedSource.encodeKey(), expectedEncodedSourceKey);
        currentSourceJson = reSourceJson;
        currentTargetJson = reTargetJson;
        currentEventJson = reEventJson;
        currentBundleJson = reBundleJson;
      }

      // 用 B 解码出的不透明目标/事件仍可去重与匹配删除。
      final decodedEvent = PendingProgressEvent.tryFromJson(
        jsonDecode(eventJson),
      )!;
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'r');
      final service = ViewerProgressService(auth: auth);
      service.registerLocalViewer(_viewerA);
      // 用解码出的不透明目标与会话 ID 创建会话（受控本地映射缺失但仍稳定匹配）。
      final session = service.openSession(
        sessionId: decodedEvent.sessionId,
        viewerId: _viewerA,
        target: decodedEvent.target,
      );
      expect(session.target.key, targetKeyOriginal);
      final first = service.submitEvent(
        session,
        PendingProgressEvent(
          idempotencyId: decodedEvent.idempotencyId,
          sessionId: session.sessionId,
          viewerId: session.viewerId,
          target: session.target,
          clearEpoch: session.clearEpoch,
          recordGeneration: session.recordGeneration,
          seq: 1,
          positionMs: 123456,
          durationMs: 2700000,
        ),
      );
      expect(first.accepted, isTrue);
      final duplicate = service.submitEvent(
        session,
        PendingProgressEvent(
          idempotencyId: decodedEvent.idempotencyId,
          sessionId: session.sessionId,
          viewerId: session.viewerId,
          target: session.target,
          clearEpoch: session.clearEpoch,
          recordGeneration: session.recordGeneration,
          seq: 1,
          positionMs: 123456,
          durationMs: 2700000,
        ),
      );
      expect(duplicate.outcome, ProgressOutcome.ignored);
      expect(duplicate.reason, MergeReason.duplicateIgnored);
      expect(
        service.stateOf(_viewerA).records[targetKeyOriginal]!.positionMs,
        123456,
      );

      // 跨进程删除匹配：解码的墓碑目标键等于原目标键，能删除按原键存储的记录。
      final decodedBundle = ViewerSyncBundle.tryFromJson(
        jsonDecode(bundleJson),
      )!;
      expect(decodedBundle.tombstones.single.targetKey, targetKeyOriginal);
      final stateAfterDelete = deleteProgressRecordState(
        state: service.stateOf(_viewerA),
        target: target,
        deletedBySessionId: 'delete:session',
      );
      expect(stateAfterDelete.records.containsKey(targetKeyOriginal), isFalse);
      expect(
        stateAfterDelete.tombstones[targetKeyOriginal]!.recordGeneration,
        1,
      );
    });

    test('安全引用表淘汰后：旧引用保持不透明稳定，ID 不二次摘要', () {
      debugResetViewerSafeRefRegistries();
      final first = SourceRef(
        profileId: const ConfigProfileId('p'),
        siteKey: 'site-old',
        vodId: 'vod-old',
      );
      final firstRef = first.safeRef;
      final firstTarget = MediaTarget(
        source: first,
        episode: const EpisodeIdentity.regular(season: 1, episode: 1),
      );
      final firstKey = firstTarget.key;
      final encodedKey = first.encodeKey();
      final encodedTarget = jsonEncode(firstTarget.toJson());
      // 压入超过注册表容量的来源，触发淘汰。
      for (var i = 0; i < 4200; i++) {
        SourceRef(
          profileId: const ConfigProfileId('p'),
          siteKey: 'site-$i',
          vodId: 'vod-$i',
        ).encodeKey();
      }
      final decoded = SourceRef.tryDecodeKey(encodedKey)!;
      expect(decoded.needsRelocation, isTrue);
      expect(decoded.safeRef, firstRef);
      expect(decoded.encodeKey(), encodedKey);
      final decodedTarget = MediaTarget.tryFromJson(jsonDecode(encodedTarget))!;
      expect(decodedTarget.key, firstKey);
      expect(jsonEncode(decodedTarget.toJson()), encodedTarget);

      final idRef = registerSafeId('ses', 'raw-session-id');
      for (var i = 0; i < 8300; i++) {
        registerSafeId('ses', 'other-session-$i');
      }
      // 淘汰后解析得到原安全引用本身，再注册不二次摘要。
      expect(resolveSafeId(idRef), idRef);
      expect(registerSafeId('ses', idRef), idRef);
      expect(registerSafeId('ev', 'ev-${'a' * 32}'), 'ev-${'a' * 32}');
    });
  });

  group('D2 删除/重播因果凭据与同步包混合拒绝', () {
    test('明确重播后重复删除包不清新进度（含重启）；真正的新删除生效；伪造同代新会话不复活', () {
      final authA = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'r');
      final authB = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'r');
      final serviceA = ViewerProgressService(auth: authA);
      final storageB = InMemoryViewerStorage();
      final serviceB = ViewerProgressService(storage: storageB, auth: authB);
      serviceA.registerLocalViewer(_viewerA);
      serviceB.registerLocalViewer(_viewerA);
      final target = _target();
      final session = serviceA.openSession(
        sessionId: 'A-s',
        viewerId: _viewerA,
        target: target,
      );
      serviceA.submitEvent(
        session,
        _event(session, id: 'a1', seq: 1, positionMs: 900000),
      );
      serviceB.importBundle(
        bundle: serviceA.exportBundle(_viewerA),
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      // 删除 → 同步 → 明确重播到 300s → 同步。
      expect(
        serviceA
            .deleteRecord(viewerId: _viewerA, target: target, actor: _viewerA)
            .ok,
        isTrue,
      );
      serviceB.importBundle(
        bundle: serviceA.exportBundle(_viewerA),
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      final deleteBundle = serviceA.exportBundle(_viewerA);
      expect(deleteBundle.records, isEmpty);
      expect(deleteBundle.tombstones, hasLength(1));
      final deleteTombToken = deleteBundle.tombstones.single.token;

      final replaySession = serviceA.openSession(
        sessionId: 'A-replay',
        viewerId: _viewerA,
        target: target,
        explicitReplay: true,
      );
      serviceA.submitEvent(
        replaySession,
        _event(replaySession, id: 'r1', seq: 1, positionMs: 300000),
      );
      final replayBundle = serviceA.exportBundle(_viewerA);
      expect(replayBundle.records.single.explicitReplayOf, deleteTombToken);
      final importedReplay = serviceB.importBundle(
        bundle: replayBundle,
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      expect(importedReplay.appliedRecords, 1);
      expect(
        serviceB.stateOf(_viewerA).records[target.key]!.positionMs,
        300000,
      );

      // 重复发送同一条删除消息（同一墓碑 token）不得清掉明确重播后的新进度。
      for (var i = 0; i < 2; i++) {
        final dup = serviceB.importBundle(
          bundle: deleteBundle,
          localViewerId: _viewerA,
          pairedExplicitly: true,
        );
        expect(dup.appliedTombstones, 0);
        expect(
          serviceB.stateOf(_viewerA).records[target.key]!.positionMs,
          300000,
        );
      }
      // 重启（新服务实例共享隔离存储）后重放同一删除包仍不清进度。
      final restarted = ViewerProgressService(storage: storageB, auth: authB);
      final dupAfterRestart = restarted.importBundle(
        bundle: deleteBundle,
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      expect(dupAfterRestart.appliedTombstones, 0);
      expect(
        restarted.stateOf(_viewerA).records[target.key]!.positionMs,
        300000,
      );

      // 伪造：同代墓碑存在时，只换写入会话 ID 但没有正确因果凭据的记录不得复活。
      final forged = ViewerSyncBundle(
        viewerId: _viewerA,
        clearEpoch: 0,
        records: [
          ProgressRecord(
            viewerId: _viewerA,
            target: target,
            positionMs: 888000,
            durationMs: 2700000,
            recordGeneration: 1,
            lastSeq: 1,
            writerSessionId: 'forged-new-session',
            updatedAtMs: 999,
            clearEpoch: 0,
          ),
          ProgressRecord(
            viewerId: _viewerA,
            target: target,
            positionMs: 777000,
            durationMs: 2700000,
            recordGeneration: 1,
            lastSeq: 2,
            writerSessionId: 'forged-new-session-2',
            updatedAtMs: 1000,
            clearEpoch: 0,
            explicitReplayOf: 'tomb-wrong-token',
          ),
        ],
      );
      final forgedResult = restarted.importBundle(
        bundle: forged,
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      expect(forgedResult.appliedRecords, 0);
      expect(
        forgedResult.reasons,
        contains(MergeReason.concurrentWriterConflict),
      );
      expect(
        restarted.stateOf(_viewerA).records[target.key]!.positionMs,
        300000,
      );

      // 网页端/新进程只收到墓碑且本地无记录时，伪造记录被 deletedTombstone 拒绝。
      final storageEmpty = InMemoryViewerStorage();
      final serviceEmpty = ViewerProgressService(
        storage: storageEmpty,
        auth: authB,
      );
      serviceEmpty.registerLocalViewer(_viewerA);
      final tombstoneOnly = ViewerSyncBundle(
        viewerId: _viewerA,
        clearEpoch: 0,
        tombstones: deleteBundle.tombstones,
      );
      serviceEmpty.importBundle(
        bundle: tombstoneOnly,
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      final forgedOnly = serviceEmpty.importBundle(
        bundle: ViewerSyncBundle(
          viewerId: _viewerA,
          clearEpoch: 0,
          records: [forged.records.first],
        ),
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      expect(forgedOnly.appliedRecords, 0);
      expect(forgedOnly.reasons, contains(MergeReason.deletedTombstone));
      expect(
        serviceEmpty.stateOf(_viewerA).records.containsKey(target.key),
        isFalse,
      );

      // 真正的新删除（代次提升）应生效。
      final realDelete = serviceA.deleteRecord(
        viewerId: _viewerA,
        target: target,
        actor: _viewerA,
      );
      expect(realDelete.ok, isTrue);
      final newDeleteBundle = serviceA.exportBundle(_viewerA);
      expect(newDeleteBundle.records, isEmpty);
      expect(
        newDeleteBundle.tombstones.single.recordGeneration,
        greaterThan(deleteBundle.tombstones.single.recordGeneration),
      );
      final deleteResult = restarted.importBundle(
        bundle: newDeleteBundle,
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      expect(deleteResult.appliedTombstones, 1);
      expect(
        restarted.stateOf(_viewerA).records.containsKey(target.key),
        isFalse,
      );
      expect(
        restarted.stateOf(_viewerA).writerSessions.containsKey(target.key),
        isFalse,
      );
    });

    test('同步包混入错误成员/清空代次/空目标/跨会话冲突：逐条拒绝且不改记录或写入权', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'r-a')
        ..authorize(_viewerB, credentialRef: 'r-b');
      final service = ViewerProgressService(auth: auth);
      service.registerLocalViewer(_viewerA);
      service.registerLocalViewer(_viewerB);
      final targetLocal = _target(vod: 'local-1');
      final targetKeep = _target(vod: 'keep-1');
      final localSession = service.openSession(
        sessionId: 'local-session',
        viewerId: _viewerA,
        target: targetLocal,
      );
      service.submitEvent(
        localSession,
        _event(localSession, id: 'l1', seq: 1, positionMs: 900000),
      );
      final keepSession = service.openSession(
        sessionId: 'keep-session',
        viewerId: _viewerA,
        target: targetKeep,
      );
      service.submitEvent(
        keepSession,
        _event(keepSession, id: 'k1', seq: 1, positionMs: 500000),
      );
      final beforeLocal = service.stateOf(_viewerA).records[targetLocal.key]!;
      final beforeKeep = service.stateOf(_viewerA).records[targetKeep.key]!;

      final mixed = ViewerSyncBundle(
        viewerId: _viewerA,
        clearEpoch: 0,
        records: [
          // 合法远端记录
          ProgressRecord(
            viewerId: _viewerA,
            target: _target(vod: 'valid-new'),
            positionMs: 300000,
            durationMs: 2700000,
            recordGeneration: 0,
            lastSeq: 1,
            writerSessionId: 'remote-valid',
            updatedAtMs: 100,
            clearEpoch: 0,
          ),
          // 错误成员
          ProgressRecord(
            viewerId: _viewerB,
            target: _target(vod: 'wrong-member'),
            positionMs: 300000,
            durationMs: 2700000,
            recordGeneration: 0,
            lastSeq: 1,
            writerSessionId: 'w1',
            updatedAtMs: 100,
            clearEpoch: 0,
          ),
          // 错误清空代次（未来）
          ProgressRecord(
            viewerId: _viewerA,
            target: _target(vod: 'wrong-epoch'),
            positionMs: 300000,
            durationMs: 2700000,
            recordGeneration: 0,
            lastSeq: 1,
            writerSessionId: 'w2',
            updatedAtMs: 100,
            clearEpoch: 1,
          ),
          // 空目标
          ProgressRecord(
            viewerId: _viewerA,
            target: MediaTarget(
              source: const SourceRef(
                profileId: null,
                siteKey: '',
                vodId: '',
                sourceType: SourceType.unknown,
              ),
              episode: const EpisodeIdentity.regular(season: 1, episode: 1),
            ),
            positionMs: 300000,
            durationMs: 2700000,
            recordGeneration: 0,
            lastSeq: 1,
            writerSessionId: 'w3',
            updatedAtMs: 100,
            clearEpoch: 0,
          ),
          // 跨会话冲突（本地同代已有本地写入会话）
          ProgressRecord(
            viewerId: _viewerA,
            target: targetLocal,
            positionMs: 999000,
            durationMs: 2700000,
            recordGeneration: 0,
            lastSeq: 99,
            writerSessionId: 'foreign-session',
            updatedAtMs: 100,
            clearEpoch: 0,
          ),
        ],
        tombstones: [
          // 错误清空代次墓碑：不得删除目标记录或清写入权
          RecordTombstone(
            targetKey: targetKeep.key,
            recordGeneration: 1,
            deletedAtMs: 200,
            deletedBySessionId: 'delete:x',
            clearEpoch: 1,
          ),
          // 空目标墓碑
          RecordTombstone(
            targetKey: '',
            recordGeneration: 1,
            deletedAtMs: 200,
            deletedBySessionId: 'delete:y',
            clearEpoch: 0,
          ),
        ],
      );
      final outcome = service.importBundle(
        bundle: mixed,
        localViewerId: _viewerA,
        pairedExplicitly: true,
      );
      expect(outcome.appliedRecords, 1);
      expect(outcome.appliedTombstones, 0);
      expect(outcome.reasons, contains(MergeReason.wrongViewer));
      expect(outcome.reasons, contains(MergeReason.invalidClearEpoch));
      expect(outcome.reasons, contains(MergeReason.invalidTarget));
      expect(outcome.reasons, contains(MergeReason.concurrentWriterConflict));
      expect(outcome.reasons, contains(MergeReason.invalidTombstone));
      final stateA = service.stateOf(_viewerA);
      // 被拒记录不改变本地记录与写入权。
      expect(
        stateA.records[targetLocal.key]!.positionMs,
        beforeLocal.positionMs,
      );
      expect(
        stateA.writerSessions[targetLocal.key],
        beforeLocal.writerSessionId,
      );
      expect(stateA.records[targetKeep.key]!.positionMs, beforeKeep.positionMs);
      expect(stateA.writerSessions[targetKeep.key], beforeKeep.writerSessionId);
      // 合法记录仍应用。
      expect(stateA.records[_target(vod: 'valid-new').key]!.positionMs, 300000);
      expect(
        stateA.writerSessions[_target(vod: 'valid-new').key],
        'remote-valid',
      );
      // 被拒目标没有写入权或记录。
      expect(
        stateA.records.containsKey(_target(vod: 'wrong-member').key),
        isFalse,
      );
      expect(
        stateA.records.containsKey(_target(vod: 'wrong-epoch').key),
        isFalse,
      );
      // 另一成员状态完全不受影响。
      expect(service.stateOf(_viewerB).records, isEmpty);
      expect(service.stateOf(_viewerB).writerSessions, isEmpty);
    });
  });

  group('D3 远端配对缺省与归属预校验', () {
    ViewerSyncBundle remoteBundle({
      required ViewerId viewer,
      required List<ProgressRecord> records,
      int clearEpoch = 0,
    }) => ViewerSyncBundle(
      viewerId: viewer,
      clearEpoch: clearEpoch,
      records: records,
    );

    ProgressRecord rec({
      required ViewerId viewer,
      required MediaTarget target,
      int pos = 100,
      String writer = 'remote-session',
      int seq = 1,
      int gen = 0,
      int clearEpoch = 0,
    }) => ProgressRecord(
      viewerId: viewer,
      target: target,
      positionMs: pos,
      durationMs: 2700000,
      recordGeneration: gen,
      lastSeq: seq,
      writerSessionId: writer,
      updatedAtMs: 10,
      clearEpoch: clearEpoch,
    );

    test('远端接收缺配对表/设备 ID/成员映射任一项均不合并；本地恢复通道保持独立', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'r-a');
      final service = ViewerProgressService(auth: auth);
      const localViewer = ViewerId('viewer-local');
      const remoteViewer = ViewerId('viewer-remote');
      service.registerLocalViewer(localViewer);
      final target = _target();
      final bundle = remoteBundle(
        viewer: remoteViewer,
        records: [rec(viewer: remoteViewer, target: target)],
      );
      final registry = ViewerPairingRegistry([
        const ViewerPairing(
          pairingId: 'p1',
          localDeviceId: 'dev-local',
          localViewerId: localViewer,
          remoteDeviceId: 'dev-remote',
          remoteViewerId: remoteViewer,
        ),
      ]);
      // 缺配对表。
      final noRegistry = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        channel: BundleImportChannel.remoteReceive,
      );
      expect(noRegistry.applied, isFalse);
      expect(noRegistry.pendingUnknown, isTrue);
      expect(noRegistry.reasons, contains(MergeReason.notPaired));
      // 有表但缺本地设备 ID。
      final noLocalDevice = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        remoteDeviceId: 'dev-remote',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(noLocalDevice.applied, isFalse);
      expect(noLocalDevice.pendingUnknown, isTrue);
      // 缺远端设备 ID。
      final noRemoteDevice = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(noRemoteDevice.applied, isFalse);
      expect(noRemoteDevice.pendingUnknown, isTrue);
      // 远端成员不在配对表中。
      final unpairedMember = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote-other',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(unpairedMember.applied, isFalse);
      expect(unpairedMember.pendingUnknown, isTrue);
      expect(service.stateOf(localViewer).records, isEmpty);

      // 配对到未在本地登记的成员映射：待确认，不合并。
      final registryUnknownLocal = ViewerPairingRegistry([
        const ViewerPairing(
          pairingId: 'p2',
          localDeviceId: 'dev-local',
          localViewerId: ViewerId('unregistered-local'),
          remoteDeviceId: 'dev-remote',
          remoteViewerId: remoteViewer,
        ),
      ]);
      final unknownLocal = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registryUnknownLocal,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(unknownLocal.applied, isFalse);
      expect(unknownLocal.pendingUnknown, isTrue);
      expect(unknownLocal.reasons, contains(MergeReason.unknownViewer));

      // 本地恢复通道：旧版本地恢复显式配对路径仍可工作（独立入口）。
      final localRestore = service.importBundle(
        bundle: remoteBundle(
          viewer: localViewer,
          records: [
            rec(
              viewer: localViewer,
              target: _target(vod: 'local-restore'),
            ),
          ],
        ),
        localViewerId: localViewer,
        pairedExplicitly: true,
      );
      expect(localRestore.appliedRecords, 1);

      // 真实远端接收完整上下文：成功映射到本地成员。
      final ok = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(ok.applied, isTrue);
      expect(ok.appliedRecords, 1);
      expect(service.stateOf(localViewer).records[target.key]!.positionMs, 100);
    });

    test('远端包混入本地目标成员 ID 或其他成员记录：预校验拒绝，绝不映射进本地状态或覆盖写入权', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'r-a')
        ..authorize(_viewerB, credentialRef: 'r-b');
      const localViewer = ViewerId('viewer-local');
      const remoteViewer = ViewerId('viewer-remote');
      auth.authorize(localViewer, credentialRef: 'r-local');
      final service = ViewerProgressService(auth: auth);
      service.registerLocalViewer(localViewer);
      final registry = ViewerPairingRegistry([
        const ViewerPairing(
          pairingId: 'p1',
          localDeviceId: 'dev-local',
          localViewerId: localViewer,
          remoteDeviceId: 'dev-remote',
          remoteViewerId: remoteViewer,
        ),
      ]);
      final target = _target();
      // 本地已有一条由本地会话写入的记录（用于验证不被注入覆盖）。
      final localSession = service.openSession(
        sessionId: 'local-writer',
        viewerId: localViewer,
        target: target,
      );
      service.submitEvent(
        localSession,
        _event(localSession, id: 'l1', seq: 1, positionMs: 900000),
      );
      final bundle = remoteBundle(
        viewer: remoteViewer,
        records: [
          // 合法远端记录（新目标）
          rec(
            viewer: remoteViewer,
            target: _target(vod: 'remote-valid'),
            pos: 100,
          ),
          // 注入：viewerId 恰好带本地目标成员 ID，目标与本地记录相同且更高序号
          rec(
            viewer: localViewer,
            target: target,
            pos: 999000,
            writer: 'injected',
            seq: 99,
          ),
          // 注入：其他成员
          rec(
            viewer: _viewerB,
            target: _target(vod: 'third'),
            pos: 300,
          ),
        ],
      );
      final before = service.stateOf(localViewer).records[target.key]!;
      final beforeWriter = service
          .stateOf(localViewer)
          .writerSessions[target.key];
      final outcome = service.importBundle(
        bundle: bundle,
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(outcome.appliedRecords, 1);
      expect(outcome.rejectedRecords, 2);
      expect(
        outcome.reasons.where((r) => r == MergeReason.wrongViewer).length,
        2,
      );
      final state = service.stateOf(localViewer);
      expect(state.records[target.key]!.positionMs, before.positionMs);
      expect(
        state.records[target.key]!.writerSessionId,
        before.writerSessionId,
      );
      expect(state.writerSessions[target.key], beforeWriter);
      expect(state.records.containsKey(_target(vod: 'third').key), isFalse);
      expect(state.records[_target(vod: 'remote-valid').key]!.positionMs, 100);
      // 只含注入记录的包：不应用任何写入。
      final onlyInjected = service.importBundle(
        bundle: remoteBundle(
          viewer: remoteViewer,
          records: [
            rec(
              viewer: localViewer,
              target: target,
              pos: 111000,
              writer: 'injected-2',
              seq: 100,
            ),
          ],
        ),
        localViewerId: localViewer,
        pairedExplicitly: true,
        pairings: registry,
        localDeviceId: 'dev-local',
        remoteDeviceId: 'dev-remote',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(onlyInjected.applied, isFalse);
      expect(onlyInjected.rejectedRecords, 1);
      expect(
        service.stateOf(localViewer).records[target.key]!.positionMs,
        before.positionMs,
      );
    });
  });

  group('D4 迁移业务字段/完整版本/提交失败/读取错误', () {
    test('真实 LocalStore 快照完整业务字段往返：备注/集号/线路/片段/字幕/删除顺序/同毫秒版本/分隔符键，凭据不入包', () {
      final snapshot = <String, dynamic>{
        'history': [
          {
            'key': 'site|weird|key%20',
            'name': '剧 第3集',
            'updatedAt': 1700000000000,
            'positionMs': 123456,
            'durationMs': 2700000,
            'episodeIndex': 2,
            'flag': '线路|A',
            'episodeName': '第3集',
            'remark': '备注|含分隔符',
            'syncVersion': '0000000000001700|dev:live',
          },
          {
            'key': 'same-ms-rewatch',
            'name': '同毫秒重看',
            'updatedAt': 1600,
            'positionMs': 10,
            'durationMs': 20,
            'syncVersion': '0000000000001600|dev:z',
          },
          {
            'key': 'same-ms-equal',
            'name': '同毫秒等同',
            'updatedAt': 1600,
            'positionMs': 11,
            'durationMs': 20,
            'syncVersion': '0000000000001600|dev:a',
          },
          {
            'key': 'same-ms-old',
            'name': '同毫秒更旧',
            'updatedAt': 1600,
            'positionMs': 12,
            'durationMs': 20,
            'syncVersion': '0000000000001000|dev:z',
          },
        ],
        'favorites': [
          {
            'key': 'fav|1',
            'name': '收藏',
            'note': '收藏备注',
            'createdAt': 111,
            'updatedAt': 222,
            'sourceKey': 'site',
            'extra': '保留字段',
          },
        ],
        'searchHistory': ['关键词|带分隔符', '第二词'],
        'skipSegments': {
          'res|1|第1集': {'intro': 100, 'outro': 200, 'at': 3, 'source': '手动'},
        },
        'subtitleChoices': {
          'res|1': {'第1集': 'zh-Hans'},
        },
        'historyTombstones': {
          'deleted': {
            'same-ms-rewatch': '0000000000001600|dev:a',
            'same-ms-equal': '0000000000001600|dev:a',
            'same-ms-old': '0000000000001600|dev:a',
            'site|deleted': '0000000000001500|dev:x',
          },
        },
        'driveAccounts': [
          {'provider': 'quark', 'cookie': 'snapshot-cookie-must-not-copy'},
        ],
      };
      final legacy = LocalStoreSnapshotAdapter.fromLocalStoreSnapshot(snapshot);
      // 同毫秒不同事件：版本大的重看保留，相同隔离，更旧删除。
      final liveKeys = legacy.liveRecords.map((e) => e.legacyKey).toSet();
      expect(liveKeys, {
        LocalStoreSnapshotAdapter.historyLegacyKey('site|weird|key%20'),
        LocalStoreSnapshotAdapter.historyLegacyKey('same-ms-rewatch'),
        LocalStoreSnapshotAdapter.favoriteLegacyKey('fav|1'),
        LocalStoreSnapshotAdapter.searchLegacyKey(0),
        LocalStoreSnapshotAdapter.searchLegacyKey(1),
        LocalStoreSnapshotAdapter.skipLegacyKey('res|1|第1集'),
        LocalStoreSnapshotAdapter.subtitleLegacyKey('res|1', '第1集'),
      });
      expect(legacy.quarantinedRecords.map((e) => e.legacyKey), [
        LocalStoreSnapshotAdapter.historyLegacyKey('same-ms-equal'),
      ]);
      final dir = Directory.systemTemp.createTempSync('misa-d4-snapshot-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = FileMigrationStore(dir);
      final result = MigrationDrill(store).run(legacy);
      expect(result.success, isTrue);
      final raw = store.read(MigrationDrill.generationPath(1))!;
      expect(raw.contains('snapshot-cookie-must-not-copy'), isFalse);
      final read = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(read.source, TrustedReadSource.generation);
      final restored = LocalStoreSnapshotAdapter.toLocalStoreSnapshot(
        read.data!,
      );
      // 历史业务字段完整保留（备注/集号/线路/分隔符键），已删/隔离不出现。
      expect(restored['history'], [
        snapshot['history'][0],
        snapshot['history'][1],
      ]);
      expect(restored['favorites'], snapshot['favorites']);
      expect(restored['searchHistory'], snapshot['searchHistory']);
      expect(restored['skipSegments'], snapshot['skipSegments']);
      expect(restored['subtitleChoices'], snapshot['subtitleChoices']);
      // 删除顺序与完整版本串保留。
      final deleted = (restored['historyTombstones'] as Map)['deleted'] as Map;
      expect(deleted.keys.toList(), [
        'same-ms-rewatch',
        'same-ms-equal',
        'same-ms-old',
        'site|deleted',
      ]);
      expect(deleted['same-ms-rewatch'], '0000000000001600|dev:a');
      expect(deleted['site|deleted'], '0000000000001500|dev:x');
    });

    test('提交标记写入失败：不报成功、重启进恢复模式、指针丢失不回读旧键、不覆盖最后可用副本', () {
      final legacy = LegacySourceData(
        sourceVersion: 2,
        records: const [
          LegacyMigrationRecord(
            legacyKey: 'site|r1',
            name: '记录1',
            updatedAtMs: 1000,
            positionMs: 10,
            durationMs: 100,
          ),
        ],
        nonPersonal: const {'driveCookie': 'cookie-must-not-copy'},
      );
      final dir = Directory.systemTemp.createTempSync('misa-d4-commit-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final failingStore = FileMigrationStore(
        dir,
        failWrite: (path) => path == MigrationDrill.commitMarkerPath,
      );
      final failed = MigrationDrill(failingStore).run(legacy);
      expect(failed.success, isFalse);
      expect(
        failed.failurePoint,
        MigrationFailurePoint.commitMarkerWriteFailed,
      );
      expect(failed.memberWritesPaused, isTrue);
      final pointerFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}active.json',
      );
      final intentFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}commit.intent.json',
      );
      final genFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}gen-1.json',
      );
      final markerFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}committed.json',
      );
      expect(pointerFile.existsSync(), isTrue);
      expect(intentFile.existsSync(), isTrue);
      expect(markerFile.existsSync(), isFalse);
      final lastGoodGen = genFile.readAsStringSync();
      final legacyFile = File(
        '${dir.path}${Platform.pathSeparator}legacy'
        '${Platform.pathSeparator}viewer-data.json',
      );
      final legacyBefore = legacyFile.readAsStringSync();

      final readAfter = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(readAfter.source, TrustedReadSource.recoveryMode);
      expect(readAfter.reason, 'commitIncomplete');
      expect(readAfter.readOnly, isTrue);
      expect(readAfter.memberWritesPaused, isTrue);
      expect(readAfter.records, isEmpty);
      expect(readAfter.data, isNull);

      // 指针随后丢失：仍停在恢复模式，不回读旧键。
      pointerFile.deleteSync();
      final readLost = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(readLost.source, TrustedReadSource.recoveryMode);
      expect(readLost.reason, 'pointerMissingAfterCommit');
      expect(readLost.readOnly, isTrue);
      expect(readLost.memberWritesPaused, isTrue);
      expect(readLost.records, isEmpty);

      // 重启再跑：不报告成功、不新建代、不覆盖最后可用副本与旧源。
      final rerun = MigrationDrill(FileMigrationStore(dir)).run(legacy);
      expect(rerun.success, isFalse);
      expect(
        rerun.failurePoint,
        MigrationFailurePoint.pointerDamagedAfterCommit,
      );
      expect(rerun.memberWritesPaused, isTrue);
      expect(
        File(
          '${dir.path}${Platform.pathSeparator}viewer-data'
          '${Platform.pathSeparator}gen-2.json',
        ).existsSync(),
        isFalse,
      );
      expect(genFile.readAsStringSync(), lastGoodGen);
      expect(legacyFile.readAsStringSync(), legacyBefore);
      expect(
        File(
          '${dir.path}${Platform.pathSeparator}viewer-data'
          '${Platform.pathSeparator}gen-1.recovery.json',
        ).existsSync(),
        isTrue,
      );
    });

    test('读取失败与缺失/损坏分开报告；提交意图写失败不切换指针', () {
      final legacy = LegacySourceData(
        sourceVersion: 1,
        records: const [
          LegacyMigrationRecord(
            legacyKey: 'site|r1',
            name: '记录1',
            updatedAtMs: 1000,
            positionMs: 10,
            durationMs: 100,
          ),
        ],
      );
      final dir = Directory.systemTemp.createTempSync('misa-d4-read-');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(
        MigrationDrill(FileMigrationStore(dir)).run(legacy).success,
        isTrue,
      );

      // 指针读取失败（不是缺失/损坏）。
      final pointerReadFail = FileMigrationStore(
        dir,
        failRead: (path) => path == MigrationDrill.pointerPath,
      );
      final readPointerError = MigrationDrill(pointerReadFail).readTrusted();
      expect(readPointerError.source, TrustedReadSource.recoveryMode);
      expect(readPointerError.reason, 'pointerReadError');
      expect(readPointerError.memberWritesPaused, isTrue);
      final rerunPointerError = MigrationDrill(pointerReadFail).run(legacy);
      expect(rerunPointerError.success, isFalse);
      expect(rerunPointerError.failurePoint, MigrationFailurePoint.readError);
      expect(rerunPointerError.failureReason, 'pointerReadError');

      // 主文件读取失败 → 回退同代副本；主副本都读取失败 → 恢复模式读取错误。
      final activeReadFail = FileMigrationStore(
        dir,
        failRead: (path) => path == MigrationDrill.generationPath(1),
      );
      final readActiveError = MigrationDrill(activeReadFail).readTrusted();
      expect(readActiveError.source, TrustedReadSource.recoveryCopy);

      final bothReadFail = FileMigrationStore(
        dir,
        failRead: (path) =>
            path == MigrationDrill.generationPath(1) ||
            path == MigrationDrill.recoveryPath(1),
      );
      final readBothError = MigrationDrill(bothReadFail).readTrusted();
      expect(readBothError.source, TrustedReadSource.recoveryMode);
      expect(readBothError.reason, 'activeAndRecoveryReadError');
      expect(readBothError.memberWritesPaused, isTrue);

      // 内存存储：旧数据读取失败与缺失不同。
      final mem = InMemoryMigrationStore();
      mem.entries[MigrationDrill.legacyPath] = canonicalJson(
        legacy.toPersonalJson(),
      );
      mem.failReadPaths.add(MigrationDrill.legacyPath);
      final legacyReadError = MigrationDrill(mem).readTrusted();
      expect(legacyReadError.source, TrustedReadSource.recoveryMode);
      expect(legacyReadError.reason, 'legacyReadError');

      // 提交意图写入失败：不写指针、不报成功。
      final dir2 = Directory.systemTemp.createTempSync('misa-d4-intent-');
      addTearDown(() => dir2.deleteSync(recursive: true));
      final intentFailStore = FileMigrationStore(
        dir2,
        failWrite: (path) => path == MigrationDrill.commitIntentPath,
      );
      final intentFail = MigrationDrill(intentFailStore).run(legacy);
      expect(intentFail.success, isFalse);
      expect(intentFail.failurePoint, MigrationFailurePoint.writeReturnedFalse);
      expect(intentFail.failureReason, 'commitIntentWriteFailed');
      expect(intentFailStore.read(MigrationDrill.pointerPath), isNull);
      expect(intentFailStore.read(MigrationDrill.commitMarkerPath), isNull);
      final readNoPointer = MigrationDrill(FileMigrationStore(dir2))
          .readTrusted();
      expect(readNoPointer.source, TrustedReadSource.legacy);
      expect(readNoPointer.reason, 'candidatePendingPointerNotSwitched');
      expect(readNoPointer.canRetry, isTrue);
    });
  });
}
