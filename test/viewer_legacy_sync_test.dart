import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/sync/history_sync.dart';
import 'package:kniephos/services/sync/sync_bundle.dart';
import 'package:kniephos/services/viewer/legacy_sync_guard.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:kniephos/services/viewer/progress_service.dart';

MediaTarget _target({String site = 'site-alpha', String vod = 'vod-9'}) =>
    MediaTarget(
      source: SourceRef(
        profileId: const ConfigProfileId('sub-main'),
        siteKey: site,
        vodId: vod,
        sourceType: SourceType.cms,
      ),
      episode: const EpisodeIdentity.regular(season: 1, episode: 1),
    );

ProgressRecord _record({
  required ViewerId viewer,
  required MediaTarget target,
  required int positionMs,
  required String writerSessionId,
}) => ProgressRecord(
  viewerId: viewer,
  target: target,
  positionMs: positionMs,
  durationMs: 2700000,
  recordGeneration: 0,
  lastSeq: 1,
  writerSessionId: writerSessionId,
  updatedAtMs: 1000,
  clearEpoch: 0,
);

void main() {
  group('C11 设备配对、未知成员与旧端 v2 包隔离', () {
    test('C11 两设备都叫 viewer-default：无显式配对不合并，未知成员待处理，配对后才导入', () {
      final auth = AuthorizationRegistry();
      final service = ViewerProgressService(auth: auth);
      service.registerLocalViewer(ViewerId.defaultMember);
      final remoteTarget = _target();
      final remoteDefaultBundle = ViewerSyncBundle(
        viewerId: ViewerId.defaultMember,
        clearEpoch: 0,
        exportedAtMs: 100,
        records: [
          _record(
            viewer: ViewerId.defaultMember,
            target: remoteTarget,
            positionMs: 500000,
            writerSessionId: 'remote-session-1',
          ),
        ],
      );

      // 无显式配对：即使两设备成员 ID 文本相同，也不跨设备合并。
      final unpaired = service.importBundle(
        bundle: remoteDefaultBundle,
        localViewerId: ViewerId.defaultMember,
        pairedExplicitly: false,
      );
      expect(unpaired.applied, isFalse);
      expect(unpaired.appliedRecords, 0);
      expect(unpaired.reasons, contains(MergeReason.notPaired));
      expect(service.stateOf(ViewerId.defaultMember).records, isEmpty);

      final registry = ViewerPairingRegistry();
      final unresolved = registry.resolveIncoming(
        localDeviceId: 'device-A',
        remoteDeviceId: 'device-B',
        remoteViewerId: ViewerId('viewer-default'),
      );
      expect(unresolved.paired, isFalse);
      expect(unresolved.localViewerId, isNull);
      expect(unresolved.pendingUnknown, isTrue);

      // 显式配对后才解析到本地成员并允许导入。
      registry.addPairing(
        const ViewerPairing(
          pairingId: 'pair-1',
          localDeviceId: 'device-A',
          localViewerId: ViewerId.defaultMember,
          remoteDeviceId: 'device-B',
          remoteViewerId: ViewerId.defaultMember,
        ),
      );
      final resolved = registry.resolveIncoming(
        localDeviceId: 'device-A',
        remoteDeviceId: 'device-B',
        remoteViewerId: ViewerId('viewer-default'),
      );
      expect(resolved.paired, isTrue);
      expect(resolved.localViewerId, ViewerId.defaultMember);
      expect(resolved.pairingId, 'pair-1');
      expect(resolved.pendingUnknown, isFalse);

      final paired = service.importBundle(
        bundle: remoteDefaultBundle,
        localViewerId: ViewerId.defaultMember,
        pairedExplicitly: true,
      );
      expect(paired.applied, isTrue);
      expect(paired.appliedRecords, 1);
      final localRecord = service
          .stateOf(ViewerId.defaultMember)
          .records[remoteTarget.key]!;
      expect(localRecord.positionMs, 500000);
      expect(localRecord.writerSessionId, 'remote-session-1');
      // 重复导入同一成员包保持幂等，不再新增。
      final replay = service.importBundle(
        bundle: remoteDefaultBundle,
        localViewerId: ViewerId.defaultMember,
        pairedExplicitly: true,
      );
      expect(replay.applied, isFalse);
      expect(replay.appliedRecords, 0);
      expect(replay.reasons, contains(MergeReason.duplicateIgnored));

      // 远端未知成员：即使已配对设备，也先保留待处理，不落到本地默认成员。
      final momViewer = ViewerId('viewer-mom');
      final unknownTarget = _target(vod: 'vod-mom');
      final unknownBundle = ViewerSyncBundle(
        viewerId: momViewer,
        clearEpoch: 0,
        exportedAtMs: 200,
        records: [
          _record(
            viewer: momViewer,
            target: unknownTarget,
            positionMs: 333000,
            writerSessionId: 'remote-session-mom',
          ),
        ],
      );
      final unknown = service.importBundle(
        bundle: unknownBundle,
        localViewerId: ViewerId.defaultMember,
        pairedExplicitly: true,
      );
      expect(unknown.applied, isFalse);
      expect(unknown.pendingUnknown, isTrue);
      expect(unknown.reasons, contains(MergeReason.unknownViewer));
      expect(service.storage.pendingUnknownMemberBundles.length, 1);
      expect(
        service.storage.pendingUnknownMemberBundles.single.viewerId,
        momViewer,
      );
      expect(
        service
            .stateOf(ViewerId.defaultMember)
            .records
            .containsKey(unknownTarget.key),
        isFalse,
      );
      expect(service.stateOf(ViewerId.defaultMember).records.length, 1);

      // 本地显式登记/映射该远端成员后可正常导入。
      service.registerLocalViewer(momViewer);
      final mapped = service.importBundle(
        bundle: unknownBundle,
        localViewerId: momViewer,
        pairedExplicitly: true,
      );
      expect(mapped.applied, isTrue);
      expect(mapped.appliedRecords, 1);
      expect(
        service.stateOf(momViewer).records[unknownTarget.key]!.positionMs,
        333000,
      );
      expect(
        service
            .stateOf(ViewerId.defaultMember)
            .records
            .containsKey(unknownTarget.key),
        isFalse,
      );
    });

    test('C11 旧端读写 v2 包不能读写成员资源，写回不覆盖完整成员数据', () {
      const updatedAt = 1700000000000;
      final oldItem = HistoryItem(
        key: 'site-alpha|vod-1',
        name: '旧端历史',
        updatedAt: updatedAt,
        sourceKey: 'site-alpha',
        vodId: 'vod-1',
        positionMs: 60000,
        durationMs: 2700000,
      );
      final v2Map = <String, dynamic>{
        'schemaVersion': 2,
        'exportedAt': 111,
        'deviceName': 'old-peer',
        'history': {
          'schemaVersion': 1,
          'items': [oldItem.toJson()],
          'itemVersions': {
            'site-alpha|vod-1': HistorySyncVersion.of(
              updatedAt: updatedAt,
              eventId: 'old:1',
            ),
          },
          'deletedVersions': <String, String>{},
        },
        'favorites': <dynamic>[],
        'skips': <String, dynamic>{},
        'profileNames': <String, dynamic>{},
        'members': {
          'pair-1/viewer-default': 'SHOULD_NOT_SURVIVE_OLD_ROUNDTRIP',
        },
      };
      // 真实旧解析器/写出器：fromJson 不保留未知字段，写回会丢新字段。
      final oldRead = SyncBundle.fromJson(v2Map);
      final oldWritten = oldRead.toJson();
      expect(oldWritten['schemaVersion'], SyncBundle.schemaVersion);
      expect(oldWritten.containsKey('members'), isFalse);
      final reread = SyncBundle.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(oldWritten)) as Map),
      );
      expect(reread.history.items.single.key, 'site-alpha|vod-1');
      expect(reread.history.items.single.positionMs, 60000);

      // 新成员数据写入独立资源，与旧端 v2 资源分开。
      final auth = AuthorizationRegistry()
        ..authorize(ViewerId.defaultMember, credentialRef: 'ref-default');
      final service = ViewerProgressService(auth: auth);
      final target = _target();
      final session = service.openSession(
        sessionId: 'member-session-1',
        viewerId: ViewerId.defaultMember,
        target: target,
      );
      final event = PendingProgressEvent(
        idempotencyId: 'member-ev-1',
        sessionId: session.sessionId,
        viewerId: session.viewerId,
        target: target,
        clearEpoch: session.clearEpoch,
        recordGeneration: session.recordGeneration,
        seq: 1,
        positionMs: 120000,
        durationMs: 2700000,
      );
      expect(service.submitEvent(session, event).accepted, isTrue);
      final memberBundle = service.exportBundle(
        ViewerId.defaultMember,
        exportedAtMs: 222,
      );
      final memberResource = LegacySyncResourcePolicy.memberResource(
        pairingId: 'pair-1',
        viewerId: ViewerId.defaultMember,
      );
      expect(memberResource, isNot(LegacySyncResourcePolicy.legacyResource));
      final store = SyncResourceStore({
        LegacySyncResourcePolicy.legacyResource: jsonEncode(v2Map),
        memberResource: jsonEncode(memberBundle.toJson()),
      });
      final memberBefore = store.resources[memberResource]!;
      final legacyBefore = LegacySyncResourcePolicy.readByLegacyClient(
        store,
        LegacySyncResourcePolicy.legacyResource,
      )!;
      expect(legacyBefore, isNotNull);

      // 旧端只能读自己的 v2 包，改完写回自己的资源。
      final oldClientRead = SyncBundle.fromJson(
        Map<String, dynamic>.from(jsonDecode(legacyBefore) as Map),
      );
      final oldClientWrite = oldClientRead.toJson();
      (oldClientWrite['favorites'] as List).add(
        FavoriteItem(
          key: 'old-peer|fav-1',
          name: '旧端新增收藏',
          createdAt: 1,
          updatedAt: 2,
        ).toJson(),
      );
      expect(
        LegacySyncResourcePolicy.writeByLegacyClient(
          store,
          LegacySyncResourcePolicy.legacyResource,
          jsonEncode(oldClientWrite),
        ),
        isTrue,
      );
      // 旧端写回后成员资源原样保持不变；旧包里也不会出现成员字段。
      expect(store.resources[memberResource], memberBefore);
      expect(
        store.resources[LegacySyncResourcePolicy.legacyResource]!,
        isNot(contains('viewer-default')),
      );
      expect(
        store.resources[LegacySyncResourcePolicy.legacyResource]!,
        isNot(contains('member-ev-1')),
      );

      // 旧端不能读写其他成员资源。
      expect(
        LegacySyncResourcePolicy.readByLegacyClient(store, memberResource),
        isNull,
      );
      expect(
        LegacySyncResourcePolicy.writeByLegacyClient(
          store,
          memberResource,
          '{}',
        ),
        isFalse,
      );
      expect(store.resources[memberResource], memberBefore);

      // 新端仍可读取完整成员数据（未受旧端往返影响）。
      final parsedMember = ViewerSyncBundle.tryFromJson(
        jsonDecode(store.resources[memberResource]!),
      );
      expect(parsedMember, isNotNull);
      expect(parsedMember!.viewerId, ViewerId.defaultMember);
      expect(parsedMember.records.single.positionMs, 120000);
      expect(parsedMember.records.single.target, target);
    });

    test('C11 旧 v2 包缺少可靠删除版本时冲突项隔离待确认，不复活已删内容', () {
      const updatedAt = 1700000000000;
      final deletedKey = 'site-alpha|vod-1';
      final otherKey = 'site-beta|vod-2';
      final item = HistoryItem(
        key: deletedKey,
        name: '已删旧条目',
        updatedAt: updatedAt,
        sourceKey: 'site-alpha',
        vodId: 'vod-1',
        positionMs: 60000,
        durationMs: 2700000,
      );
      final otherItem = HistoryItem(
        key: otherKey,
        name: '未冲突条目',
        updatedAt: updatedAt,
        sourceKey: 'site-beta',
        vodId: 'vod-2',
        positionMs: 30000,
        durationMs: 2700000,
      );
      final tombstone = HistorySyncVersion.of(
        updatedAt: updatedAt + 1000,
        eventId: 'local:delete',
      );
      final localDeleted = {deletedKey: tombstone};

      // 旧包完全没有该 key 的 itemVersions（缺少可靠删除版本）→ 隔离待确认。
      final noVersion = SyncBundle(history: HistorySyncSnapshot(items: [item]));
      final intakeMissing = intakeLegacyV2History(
        bundle: noVersion,
        localDeletedVersions: localDeleted,
      );
      expect(intakeMissing.acceptedKeys, isEmpty);
      expect(intakeMissing.quarantinedKeys, [deletedKey]);
      expect(
        intakeMissing.conflictReasons[deletedKey],
        LegacyConflictReason.missingDeleteVersion,
      );

      // 旧包版本不比本地墓碑新 → 隔离，不复活。
      final olderVersion = SyncBundle(
        history: HistorySyncSnapshot(
          items: [item],
          itemVersions: {
            deletedKey: HistorySyncVersion.of(
              updatedAt: updatedAt,
              eventId: 'old:1',
            ),
          },
        ),
      );
      final intakeOlder = intakeLegacyV2History(
        bundle: olderVersion,
        localDeletedVersions: localDeleted,
      );
      expect(intakeOlder.acceptedKeys, isEmpty);
      expect(intakeOlder.quarantinedKeys, [deletedKey]);
      expect(
        intakeOlder.conflictReasons[deletedKey],
        LegacyConflictReason.versionNotNewerThanTombstone,
      );

      // 混包：冲突项隔离，不冲突项仍可通过；新于墓碑的版本可通过。
      final mixed = SyncBundle(
        history: HistorySyncSnapshot(
          items: [item, otherItem],
          itemVersions: {
            deletedKey: HistorySyncVersion.of(
              updatedAt: updatedAt + 2000,
              eventId: 'old:2',
            ),
          },
        ),
      );
      final intakeMixed = intakeLegacyV2History(
        bundle: mixed,
        localDeletedVersions: localDeleted,
      );
      expect(intakeMixed.acceptedKeys, containsAll([deletedKey, otherKey]));
      expect(intakeMixed.quarantinedKeys, isEmpty);

      final conflictOnly = SyncBundle(
        history: HistorySyncSnapshot(
          items: [item, otherItem],
          itemVersions: {
            deletedKey: HistorySyncVersion.of(
              updatedAt: updatedAt,
              eventId: 'old:1',
            ),
          },
        ),
      );
      final intakeConflictOnly = intakeLegacyV2History(
        bundle: conflictOnly,
        localDeletedVersions: localDeleted,
      );
      expect(intakeConflictOnly.acceptedKeys, [otherKey]);
      expect(intakeConflictOnly.quarantinedKeys, [deletedKey]);
      expect(
        intakeConflictOnly.conflictReasons[deletedKey],
        LegacyConflictReason.versionNotNewerThanTombstone,
      );
    });
  });
}
