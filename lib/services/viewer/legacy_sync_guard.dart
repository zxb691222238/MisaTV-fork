// 01C-1 旧端同步包（v2）兼容守卫（纯 Dart；尚未接入真实同步路径）。
//
// 目的：
// - 新成员同步包与旧端可写的 v2 资源分开，旧端写回不会覆盖/读到成员数据；
// - 两台设备即使都有 viewer-default，没有显式配对也不自动合并；
// - 远端未知成员保留待处理，等待预览映射；
// - 旧包缺少可靠删除版本时，与本地墓碑冲突的条目隔离待确认。
import '../../models/viewer_identity.dart';
import '../sync/history_sync.dart';
import '../sync/sync_bundle.dart';

/// 同步资源容器（模拟远端目录：v2 旧包与成员包分文件存放）。
class SyncResourceStore {
  SyncResourceStore([Map<String, String>? initial]) : resources = {...?initial};

  final Map<String, String> resources;
}

/// 旧端只能读写自己的 v2 资源；成员包位于独立资源，旧端不能读写。
class LegacySyncResourcePolicy {
  const LegacySyncResourcePolicy._();

  static const String legacyResource = 'sync.json';

  static String memberResource({
    required String pairingId,
    required ViewerId viewerId,
  }) => 'members/$pairingId/${viewerId.value}.json';

  static bool isLegacyWritableResource(String resource) =>
      resource == legacyResource;

  static String? readByLegacyClient(SyncResourceStore store, String resource) {
    if (!isLegacyWritableResource(resource)) return null;
    return store.resources[resource];
  }

  static bool writeByLegacyClient(
    SyncResourceStore store,
    String resource,
    String content,
  ) {
    if (!isLegacyWritableResource(resource)) return false;
    store.resources[resource] = content;
    return true;
  }
}

/// 显式设备成员配对：把远端设备的成员映射到本地成员。
class ViewerPairing {
  const ViewerPairing({
    required this.pairingId,
    required this.localDeviceId,
    required this.localViewerId,
    required this.remoteDeviceId,
    required this.remoteViewerId,
  });

  final String pairingId;
  final String localDeviceId;
  final ViewerId localViewerId;
  final String remoteDeviceId;
  final ViewerId remoteViewerId;
}

class PairingResolution {
  const PairingResolution({
    required this.paired,
    this.localViewerId,
    this.pairingId,
    required this.pendingUnknown,
  });

  final bool paired;
  final ViewerId? localViewerId;
  final String? pairingId;

  /// 未识别/未配对成员保留待处理（预览映射），不直接落到本地默认成员。
  final bool pendingUnknown;
}

class ViewerPairingRegistry {
  ViewerPairingRegistry([Iterable<ViewerPairing> pairings = const []]) {
    for (final pairing in pairings) {
      _pairings.add(pairing);
    }
  }

  final List<ViewerPairing> _pairings = [];

  void addPairing(ViewerPairing pairing) {
    _pairings.add(pairing);
  }

  /// 只有显式配对的设备+成员映射才解析；ID 文本相等（例如都叫 viewer-default）
  /// 绝不作为自动认亲依据。
  PairingResolution resolveIncoming({
    required String localDeviceId,
    required String remoteDeviceId,
    required ViewerId remoteViewerId,
  }) {
    for (final pairing in _pairings) {
      if (pairing.localDeviceId == localDeviceId &&
          pairing.remoteDeviceId == remoteDeviceId &&
          pairing.remoteViewerId == remoteViewerId) {
        return PairingResolution(
          paired: true,
          localViewerId: pairing.localViewerId,
          pairingId: pairing.pairingId,
          pendingUnknown: false,
        );
      }
    }
    return const PairingResolution(paired: false, pendingUnknown: true);
  }
}

enum LegacyConflictReason {
  missingDeleteVersion,
  versionNotNewerThanTombstone,
  missingItemVersionForClear,
  notNewerThanClearVersion,
  conflictsWithOwnTombstone,
  conflictsWithOwnClear,
}

class LegacyIntakeResult {
  const LegacyIntakeResult({
    required this.acceptedKeys,
    required this.quarantinedKeys,
    required this.conflictReasons,
  });

  final List<String> acceptedKeys;
  final List<String> quarantinedKeys;
  final Map<String, LegacyConflictReason> conflictReasons;
}

/// 旧 v2 包历史条目入场：逐条检查归属版本、单条删除与全量清空版本；
/// 与本地删除墓碑 / 清空版本或包内自身删除/清空冲突且证据不足的条目隔离待确认。
LegacyIntakeResult intakeLegacyV2History({
  required SyncBundle bundle,
  required Map<String, String> localDeletedVersions,
  String? localClearVersion,
}) {
  final accepted = <String>[];
  final quarantined = <String>[];
  final reasons = <String, LegacyConflictReason>{};
  final localClear = localClearVersion?.trim();
  final hasLocalClear = localClear != null && localClear.isNotEmpty;
  final ownClear = bundle.history.clearVersion?.trim();
  final hasOwnClear = ownClear != null && ownClear.isNotEmpty;
  for (final item in bundle.history.items) {
    final key = item.key;
    final version = bundle.history.itemVersions[key];
    final versionMissing = version == null || version.trim().isEmpty;
    // 包内自带单条删除标记：正文版本不高于删除版本 → 隔离。
    final ownTombstone = bundle.history.deletedVersions[key]?.trim();
    if (ownTombstone != null && ownTombstone.isNotEmpty) {
      if (versionMissing) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.missingDeleteVersion;
        continue;
      }
      if (HistorySyncVersion.compare(version, ownTombstone) <= 0) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.conflictsWithOwnTombstone;
        continue;
      }
    }
    // 包内自带全量清空版本：正文不高于清空版本 → 隔离。
    if (hasOwnClear) {
      if (versionMissing) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.missingDeleteVersion;
        continue;
      }
      if (HistorySyncVersion.compare(version, ownClear) <= 0) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.conflictsWithOwnClear;
        continue;
      }
    }
    final tombstone = localDeletedVersions[key];
    if (tombstone != null) {
      if (versionMissing) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.missingDeleteVersion;
        continue;
      }
      if (HistorySyncVersion.compare(version, tombstone) <= 0) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.versionNotNewerThanTombstone;
        continue;
      }
    }
    // 本地全量清空版本同样必须检查；旧 v2 条目缺少可靠版本时一律隔离。
    if (hasLocalClear) {
      if (versionMissing) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.missingItemVersionForClear;
        continue;
      }
      if (HistorySyncVersion.compare(version, localClear) <= 0) {
        quarantined.add(key);
        reasons[key] = LegacyConflictReason.notNewerThanClearVersion;
        continue;
      }
    }
    accepted.add(key);
  }
  return LegacyIntakeResult(
    acceptedKeys: accepted,
    quarantinedKeys: quarantined,
    conflictReasons: reasons,
  );
}
