// 01C-2 独立进程迁移/恢复演练脚本（真实文件 + 新进程读取）。
//
// 用法：dart run tool/viewer_migration_recovery.dart <migrate|recover> <dir>
// 只输出一行 JSON，便于测试进程解析；不访问真实用户数据或远端。
import 'dart:convert';
import 'dart:io';

import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/viewer/migration_drill.dart';

LegacySourceData _syntheticLegacy() {
  final records = <LegacyMigrationRecord>[
    for (var i = 0; i < 24; i++)
      LegacyMigrationRecord(
        legacyKey: 'site-alpha|vod-$i',
        name: '合成记录 $i',
        updatedAtMs: 1700000000000 + i * 1000,
        positionMs: i * 1000,
        durationMs: 2700000,
      ),
    // 删除后重新观看：更新时间晚于删除标记，应保留。
    LegacyMigrationRecord(
      legacyKey: 'site-alpha|rewatched',
      name: '删除后重看',
      updatedAtMs: 1800000500000,
      positionMs: 42000,
      durationMs: 2700000,
    ),
    // 删除前旧记录：应被墓碑过滤。
    const LegacyMigrationRecord(
      legacyKey: 'site-alpha|deleted-old',
      name: '删除前旧记录',
      updatedAtMs: 1500000000000,
      positionMs: 1000,
      durationMs: 2700000,
    ),
    // 与删除时间相同：证据不足，隔离待确认。
    const LegacyMigrationRecord(
      legacyKey: 'site-alpha|ambiguous',
      name: '边界待确认',
      updatedAtMs: 1600000000000,
      positionMs: 2000,
      durationMs: 2700000,
    ),
  ];
  return LegacySourceData(
    sourceVersion: 3,
    records: records,
    tombstones: const [
      LegacyTombstone(
        legacyKey: 'site-alpha|deleted-old',
        deletedAtMs: 1600000000000,
      ),
      LegacyTombstone(
        legacyKey: 'site-alpha|ambiguous',
        deletedAtMs: 1600000000000,
      ),
      LegacyTombstone(
        legacyKey: 'site-alpha|rewatched',
        deletedAtMs: 1800000000000,
      ),
    ],
    nonPersonal: const {'driveCookie': 'synthetic-cookie-must-not-copy'},
  );
}

Map<String, dynamic> _summary(TrustedReadResult read) => {
  'source': read.source.name,
  'generation': read.generation,
  'reason': read.reason,
  'readOnly': read.readOnly,
  'memberWritesPaused': read.memberWritesPaused,
  'canRetry': read.canRetry,
  'records': read.records.map((e) => e.legacyKey).toList()..sort(),
  'tombstones': read.tombstones.map((e) => e.legacyKey).toList()..sort(),
  'quarantined': read.quarantinedRecords.map((e) => e.legacyKey).toList()
    ..sort(),
  'sourceDigest': read.sourceDigest,
};

void main(List<String> args) {
  if (args.length < 2) {
    stderr.writeln(
      'usage: viewer_migration_recovery.dart <migrate|recover> <dir>',
    );
    exitCode = 2;
    return;
  }
  final mode = args[0];
  final dir = Directory(args[1]);
  final store = FileMigrationStore(dir);
  final drill = MigrationDrill(store, viewerId: ViewerId.defaultMember);
  if (mode == 'migrate') {
    final legacy = _syntheticLegacy();
    final result = drill.run(legacy);
    stdout.writeln(
      jsonEncode({
        'mode': mode,
        'success': result.success,
        'alreadyMigrated': result.alreadyMigrated,
        'switched': result.switched,
        'failurePoint': result.failurePoint.name,
        'failureReason': result.failureReason,
        'memberWritesPaused': result.memberWritesPaused,
        'activeGeneration': result.activeGenerationAfter,
        'recordCount': result.recordCount,
        'tombstoneCount': result.tombstoneCount,
        'quarantinedCount': result.quarantinedCount,
        'sourceDigest': result.sourceDigest,
        'expectedLive': (legacy.liveRecords.map((e) => e.legacyKey).toList()
          ..sort()),
        'expectedQuarantined':
            (legacy.quarantinedRecords.map((e) => e.legacyKey).toList()
              ..sort()),
      }),
    );
    if (!result.success) exitCode = 1;
    return;
  }
  if (mode == 'recover') {
    final read = drill.readTrusted();
    stdout.writeln(jsonEncode(_summary(read)));
    return;
  }
  stderr.writeln('unknown mode: $mode');
  exitCode = 2;
}
