import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/viewer/migration_drill.dart';

LegacySourceData _legacy({
  int count = 3,
  int tombstoneCount = 1,
  int tombstonedRecordCount = 1,
  int sourceVersion = 1,
  String namePrefix = '合成记录',
}) {
  final records = <LegacyMigrationRecord>[];
  for (var i = 0; i < count; i++) {
    records.add(
      LegacyMigrationRecord(
        legacyKey: 'site-alpha|vod-$i',
        name: '$namePrefix $i',
        updatedAtMs: 1700000000000 + i,
        positionMs: (i % 7) * 10000,
        durationMs: 2700000,
      ),
    );
  }
  final tombstones = <LegacyTombstone>[];
  for (var j = 0; j < tombstoneCount; j++) {
    final key = 'site-alpha|deleted-$j';
    tombstones.add(
      LegacyTombstone(legacyKey: key, deletedAtMs: 1600000000000 + j),
    );
    if (j < tombstonedRecordCount) {
      records.add(
        LegacyMigrationRecord(
          legacyKey: key,
          name: '已删除记录 $j',
          updatedAtMs: 1500000000000 + j,
          positionMs: 1000,
          durationMs: 2000,
        ),
      );
    }
  }
  return LegacySourceData(
    sourceVersion: sourceVersion,
    records: records,
    tombstones: tombstones,
    nonPersonal: const {
      'driveCookie': 'synthetic-cookie-not-real',
      'token': 'synthetic-token-not-real',
      'deviceSettings': {'theme': 'dark'},
    },
  );
}

void _expectLiveMatches(
  List<MigratedRecord> migrated,
  LegacySourceData legacy,
) {
  final expected = legacy.liveRecords
    ..sort((a, b) => a.legacyKey.compareTo(b.legacyKey));
  final actual = migrated.toList()
    ..sort((a, b) => a.legacyKey.compareTo(b.legacyKey));
  expect(actual.length, expected.length);
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i].legacyKey, expected[i].legacyKey);
    expect(actual[i].name, expected[i].name);
    expect(actual[i].updatedAtMs, expected[i].updatedAtMs);
    expect(actual[i].positionMs, expected[i].positionMs);
    expect(actual[i].durationMs, expected[i].durationMs);
  }
}

void _expectTombstonesMatch(
  List<MigratedTombstone> migrated,
  LegacySourceData legacy,
) {
  final expected = legacy.tombstones.toList()
    ..sort((a, b) => a.legacyKey.compareTo(b.legacyKey));
  final actual = migrated.toList()
    ..sort((a, b) => a.legacyKey.compareTo(b.legacyKey));
  expect(actual.length, expected.length);
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i].legacyKey, expected[i].legacyKey);
    expect(actual[i].deletedAtMs, expected[i].deletedAtMs);
  }
}

void main() {
  group('C08 迁移对账、墓碑与幂等', () {
    test('C08 空库迁移并重复迁移无新增', () {
      const legacy = LegacySourceData(
        sourceVersion: 1,
        nonPersonal: {'driveCookie': 'synthetic-cookie-not-real'},
      );
      final store = InMemoryMigrationStore();
      final drill = MigrationDrill(store);
      final first = drill.run(legacy);
      expect(first.success, isTrue);
      expect(first.alreadyMigrated, isFalse);
      expect(first.switched, isTrue);
      expect(first.failurePoint, MigrationFailurePoint.none);
      expect(first.recordCount, 0);
      expect(first.tombstoneCount, 0);
      expect(first.createdRecords, 0);
      expect(first.candidateBytes, greaterThan(0));
      expect(first.activeGenerationBefore, isNull);
      expect(first.activeGenerationAfter, 1);
      expect(store.read(MigrationDrill.pointerPath), isNotNull);
      final candidate = Map<String, dynamic>.from(
        jsonDecode(store.read(MigrationDrill.generationPath(1))!) as Map,
      );
      expect(
        candidate.keys.toSet().difference(kViewerDataCandidateKeys),
        isEmpty,
      );
      expect(candidate['counts'], {'records': 0, 'tombstones': 0});
      expect(candidate['viewerId'], ViewerId.defaultMember.value);
      expect(candidate['sourceDigest'], legacy.digest);

      final second = MigrationDrill(store).run(legacy);
      expect(second.success, isTrue);
      expect(second.alreadyMigrated, isTrue);
      expect(second.createdRecords, 0);
      expect(second.activeGenerationAfter, 1);
      expect(second.activeGenerationBefore, 1);
      final generationFiles = store.entries.keys
          .where((k) => k.startsWith('viewer-data/gen-') && k.endsWith('.json'))
          .length;
      expect(generationFiles, 2); // gen-1.json + gen-1.recovery.json，无新增代
      // ignore: avoid_print
      print(
        'C08 empty bytes=${first.candidateBytes} elapsedUs=${first.elapsedMicros}',
      );
    });

    test('C08 200/500/2000 条样本重复迁移可对账，保留墓碑与旧时间并记录耗时大小', () {
      final metrics = <String>[];
      for (final count in [200, 500, 2000]) {
        final tombstoneCount = count ~/ 20;
        final tombstonedRecords = count ~/ 40;
        final legacy = _legacy(
          count: count,
          tombstoneCount: tombstoneCount,
          tombstonedRecordCount: tombstonedRecords,
          sourceVersion: 7,
        );
        final store = InMemoryMigrationStore();
        final drill = MigrationDrill(store);
        final result = drill.run(legacy);
        expect(result.success, isTrue, reason: 'size=$count');
        expect(result.alreadyMigrated, isFalse);
        expect(result.switched, isTrue);
        expect(result.recordCount, count);
        expect(result.tombstoneCount, tombstoneCount);
        expect(result.createdRecords, count);
        expect(result.failureReason, isNull);
        expect(result.elapsedMicros, greaterThan(0));
        expect(result.candidateBytes, greaterThan(0));
        expect(result.activeGenerationAfter, 1);

        final raw = store.read(MigrationDrill.generationPath(1))!;
        expect(raw.contains('synthetic-cookie-not-real'), isFalse);
        expect(raw.contains('synthetic-token-not-real'), isFalse);
        final candidate = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        expect(
          candidate.keys.toSet().difference(kViewerDataCandidateKeys),
          isEmpty,
        );
        expect(candidate['viewerId'], ViewerId.defaultMember.value);
        expect(candidate['sourceDigest'], legacy.digest);
        expect(candidate['sourceVersion'], 7);
        final counts = Map<String, dynamic>.from(candidate['counts'] as Map);
        expect(counts['records'], count);
        expect(counts['tombstones'], tombstoneCount);

        final records = (candidate['records'] as List)
            .map(MigratedRecord.tryFromJson)
            .whereType<MigratedRecord>()
            .toList();
        final tombstones = (candidate['tombstones'] as List)
            .map(MigratedTombstone.tryFromJson)
            .whereType<MigratedTombstone>()
            .toList();
        expect(records.length, count);
        expect(tombstones.length, tombstoneCount);
        _expectLiveMatches(records, legacy);
        _expectTombstonesMatch(tombstones, legacy);

        // 身份/关键字段/旧时间：墓碑键不出现在 live 记录，旧时间戳原样保留。
        final deletedKeys = tombstones.map((e) => e.legacyKey).toSet();
        for (final record in records) {
          expect(deletedKeys.contains(record.legacyKey), isFalse);
          final expectedEventKey = sha256
              .convert(
                utf8.encode(
                  '${legacy.digest}|${ViewerId.defaultMember.value}|${record.legacyKey}',
                ),
              )
              .toString();
          expect(record.eventKey, expectedEventKey);
          expect(record.updatedAtMs, greaterThanOrEqualTo(1700000000000));
        }
        final recordKeys = records.map((e) => e.legacyKey).toSet();
        expect(recordKeys.length, count);
        for (var j = 0; j < tombstoneCount; j++) {
          expect(recordKeys.contains('site-alpha|deleted-$j'), isFalse);
          expect(
            tombstones[j].deletedAtMs,
            greaterThanOrEqualTo(1600000000000),
          );
        }

        // 重复迁移：无新增代、无新增记录。
        final second = MigrationDrill(store).run(legacy);
        expect(second.success, isTrue);
        expect(second.alreadyMigrated, isTrue);
        expect(second.createdRecords, 0);
        expect(second.activeGenerationAfter, 1);
        expect(second.recordCount, count);
        expect(second.tombstoneCount, tombstoneCount);
        expect(second.eventKeys, result.eventKeys);
        final generationFilesAfter = store.entries.keys
            .where(
              (k) => k.startsWith('viewer-data/gen-') && k.endsWith('.json'),
            )
            .length;
        expect(generationFilesAfter, 2);

        metrics.add(
          'size=$count futures=${legacy.records.length} live=$count '
          'tombstones=$tombstoneCount bytes=${result.candidateBytes} '
          'elapsedUs=${result.elapsedMicros}',
        );
      }
      // ignore: avoid_print
      print('C08 metrics: ${metrics.join(' | ')}');
    });

    test('C08 同一 key 新旧内容不共用事件 ID；已有新数据后旧源摘要变化不覆盖', () {
      final store = InMemoryMigrationStore();
      final drill = MigrationDrill(store);
      final legacyV1 = LegacySourceData(
        sourceVersion: 1,
        records: const [
          LegacyMigrationRecord(
            legacyKey: 'site|x|y',
            name: '旧内容',
            updatedAtMs: 1000,
            positionMs: 100,
            durationMs: 2700000,
          ),
        ],
      );
      final first = drill.run(legacyV1);
      expect(first.success, isTrue);
      expect(first.createdRecords, 1);
      expect(first.eventKeys.length, 1);

      // 已有有效新代数据后，旧源摘要变化不得重新覆盖或新建代。
      final legacyV2 = LegacySourceData(
        sourceVersion: 2,
        records: const [
          LegacyMigrationRecord(
            legacyKey: 'site|x|y',
            name: '新内容',
            updatedAtMs: 2000,
            positionMs: 200,
            durationMs: 2700000,
          ),
        ],
      );
      final second = MigrationDrill(store).run(legacyV2);
      expect(second.success, isTrue);
      expect(second.alreadyMigrated, isTrue);
      expect(second.switched, isFalse);
      expect(second.createdRecords, 0);
      expect(second.activeGenerationAfter, 1);
      expect(second.sourceChangedIgnored, isTrue);
      expect(second.failureReason, 'sourceDigestChangedIgnored');
      expect(second.eventKeys, first.eventKeys);
      final active = Map<String, dynamic>.from(
        jsonDecode(store.read(MigrationDrill.generationPath(1))!) as Map,
      );
      final recordV1 = MigratedRecord.tryFromJson(
        (active['records'] as List).single,
      )!;
      expect(recordV1.name, '旧内容');
      expect(recordV1.positionMs, 100);
      expect(recordV1.updatedAtMs, 1000);
      expect(store.read(MigrationDrill.generationPath(2)), isNull);

      // 源版本变化同样被忽略，既有有效数据不被旧源覆盖。
      final legacyV3 = LegacySourceData(
        sourceVersion: 3,
        records: legacyV2.records,
      );
      final third = MigrationDrill(store).run(legacyV3);
      expect(third.success, isTrue);
      expect(third.alreadyMigrated, isTrue);
      expect(third.sourceChangedIgnored, isTrue);
      expect(third.activeGenerationAfter, 1);
      expect(third.createdRecords, 0);
      expect(third.eventKeys, first.eventKeys);
    });
  });

  group('C09 失败处置、重启与恢复', () {
    test('C09 写入中断/返回 false/空间不足/校验失败：不提前生效，只读旧数据并可重试', () {
      for (final failAt in [
        MigrationFailurePoint.writeInterrupted,
        MigrationFailurePoint.writeReturnedFalse,
        MigrationFailurePoint.diskFull,
        MigrationFailurePoint.verifyFailed,
      ]) {
        final legacy = _legacy(
          count: 4,
          tombstoneCount: 2,
          tombstonedRecordCount: 1,
        );
        final store = InMemoryMigrationStore();
        final result = MigrationDrill(store).run(legacy, failAt: failAt);
        expect(result.success, isFalse, reason: failAt.name);
        expect(result.failurePoint, failAt);
        expect(result.switched, isFalse);
        expect(result.activeGenerationAfter, isNull);
        expect(result.memberWritesPaused, isTrue);
        expect(result.failureReason, isNotNull);
        expect(store.read(MigrationDrill.pointerPath), isNull);

        // 重启后（首次切换前失败）：只有已验证旧数据一个可信读源，只读并暂停写入。
        final afterFailure = MigrationDrill(store).readTrusted();
        expect(
          afterFailure.source,
          TrustedReadSource.legacy,
          reason: failAt.name,
        );
        expect(afterFailure.readOnly, isTrue);
        expect(afterFailure.memberWritesPaused, isTrue);
        expect(afterFailure.canRetry, isTrue);
        expect(afterFailure.generation, isNull);
        expect(afterFailure.data, isNotNull);
        expect(afterFailure.sourceDigest, legacy.digest);
        _expectLiveMatches(afterFailure.records, legacy);
        _expectTombstonesMatch(afterFailure.tombstones, legacy);

        // 重试成功且不混读：结果与旧数据对账一致，已删内容不复活。
        final retry = MigrationDrill(store).run(legacy);
        expect(retry.success, isTrue, reason: failAt.name);
        expect(retry.switched, isTrue);
        expect(retry.alreadyMigrated, isFalse);
        expect(retry.createdRecords, legacy.liveRecords.length);
        expect(retry.activeGenerationBefore, isNull);
        expect(retry.activeGenerationAfter, isNotNull);
        final afterRetry = MigrationDrill(store).readTrusted();
        expect(afterRetry.source, TrustedReadSource.generation);
        expect(afterRetry.generation, retry.activeGenerationAfter);
        expect(afterRetry.readOnly, isFalse);
        expect(afterRetry.memberWritesPaused, isFalse);
        expect(afterRetry.records.length, legacy.liveRecords.length);
        expect(afterRetry.tombstones.length, legacy.tombstones.length);
        _expectLiveMatches(afterRetry.records, legacy);
        _expectTombstonesMatch(afterRetry.tombstones, legacy);
        final liveKeys = afterRetry.records.map((e) => e.legacyKey).toSet();
        for (final tombstone in legacy.tombstones) {
          expect(liveKeys.contains(tombstone.legacyKey), isFalse);
        }
      }
    });

    test('C09 指针切换前后重启：切换前只读旧数据，切换后只读新代且不重复迁移', () {
      // 切换前崩溃：候选已写但指针未切。
      final legacy = _legacy(
        count: 5,
        tombstoneCount: 2,
        tombstonedRecordCount: 1,
      );
      final beforeStore = InMemoryMigrationStore();
      final before = MigrationDrill(beforeStore)
          .run(legacy, failAt: MigrationFailurePoint.crashBeforePointerSwitch);
      expect(before.success, isFalse);
      expect(
        before.failurePoint,
        MigrationFailurePoint.crashBeforePointerSwitch,
      );
      expect(before.switched, isFalse);
      expect(before.memberWritesPaused, isTrue);
      expect(beforeStore.read(MigrationDrill.pointerPath), isNull);
      final beforeRead = MigrationDrill(beforeStore).readTrusted();
      expect(beforeRead.source, TrustedReadSource.legacy);
      expect(beforeRead.readOnly, isTrue);
      expect(beforeRead.canRetry, isTrue);
      _expectLiveMatches(beforeRead.records, legacy);

      final retry = MigrationDrill(beforeStore).run(legacy);
      expect(retry.success, isTrue);
      expect(retry.switched, isTrue);
      final afterRetryRead = MigrationDrill(beforeStore).readTrusted();
      expect(afterRetryRead.source, TrustedReadSource.generation);
      expect(afterRetryRead.generation, retry.activeGenerationAfter);
      _expectLiveMatches(afterRetryRead.records, legacy);
      final again = MigrationDrill(beforeStore).run(legacy);
      expect(again.alreadyMigrated, isTrue);
      expect(again.createdRecords, 0);
      expect(again.activeGenerationAfter, retry.activeGenerationAfter);

      // 切换后崩溃：指针已指向新代，重启后只读新代，不重复迁移。
      final afterStore = InMemoryMigrationStore();
      final after = MigrationDrill(afterStore)
          .run(legacy, failAt: MigrationFailurePoint.crashAfterPointerSwitch);
      expect(after.success, isFalse);
      expect(after.failurePoint, MigrationFailurePoint.crashAfterPointerSwitch);
      expect(after.switched, isTrue);
      expect(after.memberWritesPaused, isFalse);
      expect(after.activeGenerationAfter, 1);
      expect(afterStore.read(MigrationDrill.pointerPath), isNotNull);
      final afterRead = MigrationDrill(afterStore).readTrusted();
      expect(afterRead.source, TrustedReadSource.generation);
      expect(afterRead.generation, 1);
      expect(afterRead.records.length, legacy.liveRecords.length);
      _expectLiveMatches(afterRead.records, legacy);
      final rerun = MigrationDrill(afterStore).run(legacy);
      expect(rerun.success, isTrue);
      expect(rerun.alreadyMigrated, isTrue);
      expect(rerun.createdRecords, 0);
      expect(rerun.activeGenerationAfter, 1);
      final rerunRead = MigrationDrill(afterStore).readTrusted();
      expect(rerunRead.source, TrustedReadSource.generation);
      expect(rerunRead.generation, 1);
    });

    test('C09 切换后当前代损坏：优先同代有效副本，不回读旧数据；副本也损坏进入恢复模式', () {
      final legacy = _legacy(
        count: 4,
        tombstoneCount: 2,
        tombstonedRecordCount: 2,
      );
      final store = InMemoryMigrationStore();
      final migration = MigrationDrill(store).run(legacy);
      expect(migration.success, isTrue);
      expect(store.read(MigrationDrill.pointerPath), isNotNull);
      final pointerBefore = store.read(MigrationDrill.pointerPath)!;

      // 当前代损坏。
      store.putRaw(MigrationDrill.generationPath(1), '{"broken": true');
      final readRecovery = MigrationDrill(store).readTrusted();
      expect(readRecovery.source, TrustedReadSource.recoveryCopy);
      expect(readRecovery.generation, 1);
      expect(readRecovery.reason, contains('SameGenerationRecoveryCopy'));
      expect(readRecovery.data, isNotNull);
      expect(readRecovery.records.length, legacy.liveRecords.length);
      expect(readRecovery.tombstones.length, legacy.tombstones.length);
      _expectLiveMatches(readRecovery.records, legacy);
      _expectTombstonesMatch(readRecovery.tombstones, legacy);
      // 已删内容没有随恢复回滚。
      final recoveredKeys = readRecovery.records
          .map((e) => e.legacyKey)
          .toSet();
      for (final tombstone in legacy.tombstones) {
        expect(recoveredKeys.contains(tombstone.legacyKey), isFalse);
      }
      // 旧数据仍在存储中，但恢复读源不是旧数据。
      expect(store.read(MigrationDrill.legacyPath), isNotNull);
      expect(readRecovery.source, isNot(TrustedReadSource.legacy));

      // 重试不新建代、不混读。
      final retry = MigrationDrill(store).run(legacy);
      expect(retry.alreadyMigrated, isTrue);
      expect(retry.createdRecords, 0);
      expect(retry.activeGenerationAfter, 1);
      expect(store.read(MigrationDrill.pointerPath), pointerBefore);
      final readAgain = MigrationDrill(store).readTrusted();
      expect(readAgain.source, TrustedReadSource.recoveryCopy);

      // 恢复副本也损坏：明确进入恢复模式，禁止无提示回读旧数据。
      store.putRaw(MigrationDrill.recoveryPath(1), 'corrupted-recovery');
      final readMode = MigrationDrill(store).readTrusted();
      expect(readMode.source, TrustedReadSource.recoveryMode);
      expect(readMode.generation, 1);
      expect(readMode.data, isNull);
      expect(readMode.readOnly, isTrue);
      expect(readMode.memberWritesPaused, isTrue);
      expect(readMode.reason, 'activeAndRecoveryCopyCorrupted');
      expect(readMode.records, isEmpty);
      expect(store.read(MigrationDrill.legacyPath), isNotNull);
      // 主文件与恢复副本均损坏：重跑也不得报告成功或产生新代，保持恢复模式暂停写入。
      final retryInMode = MigrationDrill(store).run(legacy);
      expect(retryInMode.success, isFalse);
      expect(retryInMode.alreadyMigrated, isFalse);
      expect(
        retryInMode.failurePoint,
        MigrationFailurePoint.activeAndRecoveryCorrupted,
      );
      expect(retryInMode.memberWritesPaused, isTrue);
      expect(retryInMode.createdRecords, 0);
      expect(store.read(MigrationDrill.generationPath(2)), isNull);
      final readModeAgain = MigrationDrill(store).readTrusted();
      expect(readModeAgain.source, TrustedReadSource.recoveryMode);
      expect(readModeAgain.source, isNot(TrustedReadSource.legacy));
      expect(readModeAgain.memberWritesPaused, isTrue);
    });
  });
}
