import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/viewer/migration_drill.dart';

LegacySourceData _tombstoneLegacy() => const LegacySourceData(
  sourceVersion: 2,
  records: [
    LegacyMigrationRecord(
      legacyKey: 'site|before-delete',
      name: '删除前',
      updatedAtMs: 900,
      positionMs: 1,
      durationMs: 10,
    ),
    LegacyMigrationRecord(
      legacyKey: 'site|same-time',
      name: '同时间证据不足',
      updatedAtMs: 1000,
      positionMs: 2,
      durationMs: 10,
    ),
    LegacyMigrationRecord(
      legacyKey: 'site|rewatched',
      name: '删除后重看',
      updatedAtMs: 1100,
      positionMs: 3,
      durationMs: 10,
    ),
  ],
  tombstones: [
    LegacyTombstone(legacyKey: 'site|before-delete', deletedAtMs: 1000),
    LegacyTombstone(legacyKey: 'site|same-time', deletedAtMs: 1000),
    LegacyTombstone(legacyKey: 'site|rewatched', deletedAtMs: 1000),
  ],
);

Map<String, dynamic> _snapshot(int count) {
  final history = <Map<String, dynamic>>[];
  final favorites = <Map<String, dynamic>>[];
  final search = <String>[];
  final skips = <String, dynamic>{};
  final subtitles = <String, Map<String, String>>{};
  final deleted = <String, String>{};
  // 整库清空时间：2000；清空后重播记录 3000；边界 2000 隔离待确认；清空前 1500 删除。
  const clearVersion = '0000000000002000|local:clear';
  for (var i = 0; i < count; i++) {
    history.add({
      'key': 'site|h-$i',
      'name': '历史 $i',
      'updatedAt': 3000 + i,
      'positionMs': i * 1000,
      'durationMs': 2700000,
    });
  }
  if (count > 4) {
    history.addAll([
      {
        'key': 'site|cleared-old',
        'name': '清空前',
        'updatedAt': 1500,
        'positionMs': 1,
        'durationMs': 10,
      },
      {
        'key': 'site|cleared-boundary',
        'name': '清空边界',
        'updatedAt': 2000,
        'positionMs': 1,
        'durationMs': 10,
      },
    ]);
    deleted['site|cleared-old'] = '0000000000001500|local:del';
    deleted['site|deleted-only'] = '0000000000002100|local:del';
    for (var i = 0; i < count ~/ 4; i++) {
      favorites.add({
        'key': 'site|f-$i',
        'name': '收藏 $i',
        'createdAt': 4000 + i,
        'updatedAt': 4000 + i,
      });
    }
    for (var i = 0; i < count ~/ 10; i++) {
      search.add('关键词$i');
      skips['res-$i|第1集'] = {'intro': 10 + i, 'outro': 20 + i, 'at': 5000 + i};
      subtitles['res-$i'] = {'第1集': 'zh-Hans'};
    }
  }
  // 删除标记晚于清空：同一条删除后重播记录保留（仅非空库样本）。
  if (count > 0) {
    history.add({
      'key': 'site|deleted-then-rewatch',
      'name': '删除后重播',
      'updatedAt': 2500,
      'positionMs': 99,
      'durationMs': 100,
    });
    deleted['site|deleted-then-rewatch'] = '0000000000002200|local:del';
  }
  return {
    'history': history,
    'favorites': favorites,
    'searchHistory': search,
    'skipSegments': skips,
    'subtitleChoices': subtitles,
    'historyTombstones': {'deleted': deleted, 'clear': clearVersion},
    'driveAccounts': [
      {'provider': 'quark', 'cookie': 'snapshot-cookie-must-not-copy'},
    ],
  };
}

String? _findDart() {
  final candidates = <String>[];
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    candidates.add('$flutterRoot/bin/cache/dart-sdk/bin/dart.exe');
    candidates.add('$flutterRoot/bin/cache/dart-sdk/bin/dart');
    candidates.add('$flutterRoot/bin/dart.bat');
  }
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    candidates.add(
      '${dir.path}${Platform.pathSeparator}bin${Platform.pathSeparator}cache'
      '${Platform.pathSeparator}dart-sdk${Platform.pathSeparator}bin'
      '${Platform.pathSeparator}dart.exe',
    );
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  for (final c in candidates) {
    if (File(c).existsSync()) return c;
  }
  return null;
}

Future<Map<String, dynamic>> _runChild(String dart, List<String> args) async {
  final result = await Process.run(
    dart,
    args,
    workingDirectory: Directory.current.path,
  );
  final out = '${result.stdout}'.trim();
  if (result.exitCode != 0) {
    fail(
      'child failed exit=${result.exitCode} args=$args\nstdout=$out\nstderr=${result.stderr}',
    );
  }
  final lastLine = out.split(RegExp(r'\r?\n')).last.trim();
  return Map<String, dynamic>.from(jsonDecode(lastLine) as Map);
}

void main() {
  group('01C-2 B 迁移墓碑版本、指针损坏与验真（内存 + 真实文件）', () {
    test('墓碑按版本比较：早于删除丢弃、相同隔离待确认、晚于删除保留重看', () {
      final legacy = _tombstoneLegacy();
      expect(legacy.liveRecords.map((e) => e.legacyKey).toList(), [
        'site|rewatched',
      ]);
      expect(legacy.quarantinedRecords.map((e) => e.legacyKey).toList(), [
        'site|same-time',
      ]);
      final store = InMemoryMigrationStore();
      final result = MigrationDrill(store).run(legacy);
      expect(result.success, isTrue);
      expect(result.recordCount, 1);
      expect(result.quarantinedCount, 1);
      final candidate = Map<String, dynamic>.from(
        jsonDecode(store.read(MigrationDrill.generationPath(1))!) as Map,
      );
      expect((candidate['records'] as List).length, 1);
      expect(
        ((candidate['quarantined'] as List).single as Map)['legacyKey'],
        'site|same-time',
      );
      // 墓碑本身仍保留，不因重看被删除。
      expect((candidate['tombstones'] as List).length, 3);
      final read = MigrationDrill(store).readTrusted();
      expect(read.records.map((e) => e.legacyKey), ['site|rewatched']);
      expect(read.quarantinedRecords.map((e) => e.legacyKey), [
        'site|same-time',
      ]);
    });

    test('整库清空后重播：清空时间比较 + 隔离待确认，语义随摘要保留', () {
      const legacy = LegacySourceData(
        sourceVersion: 2,
        records: [
          LegacyMigrationRecord(
            legacyKey: 'site|old',
            name: '清空前',
            updatedAtMs: 100,
            positionMs: 1,
            durationMs: 10,
          ),
          LegacyMigrationRecord(
            legacyKey: 'site|boundary',
            name: '清空边界',
            updatedAtMs: 200,
            positionMs: 1,
            durationMs: 10,
          ),
          LegacyMigrationRecord(
            legacyKey: 'site|replayed',
            name: '清空后重播',
            updatedAtMs: 300,
            positionMs: 2,
            durationMs: 10,
          ),
        ],
        clearAtMs: 200,
      );
      expect(legacy.liveRecords.map((e) => e.legacyKey), ['site|replayed']);
      expect(legacy.quarantinedRecords.map((e) => e.legacyKey), [
        'site|boundary',
      ]);
      final dir = Directory.systemTemp.createTempSync('misa-clear-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = FileMigrationStore(dir);
      final result = MigrationDrill(store).run(legacy);
      expect(result.success, isTrue);
      expect(result.recordCount, 1);
      expect(result.quarantinedCount, 1);
      expect(result.sourceDigest, legacy.digest);
      // 新实例/新存储对象从真实目录读取仍保留清空语义与隔离项。
      final read = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(read.source, TrustedReadSource.generation);
      expect(read.records.map((e) => e.legacyKey), ['site|replayed']);
      expect(read.quarantinedRecords.map((e) => e.legacyKey), [
        'site|boundary',
      ]);
      // 清空语义改变（比如去掉 clearAtMs）→ 摘要变化，不覆盖既有有效数据。
      const withoutClear = LegacySourceData(
        sourceVersion: 2,
        records: [
          LegacyMigrationRecord(
            legacyKey: 'site|old',
            name: '清空前',
            updatedAtMs: 100,
            positionMs: 1,
            durationMs: 10,
          ),
        ],
      );
      final rerun = MigrationDrill(FileMigrationStore(dir)).run(withoutClear);
      expect(rerun.success, isTrue);
      expect(rerun.alreadyMigrated, isTrue);
      expect(rerun.sourceChangedIgnored, isTrue);
      expect(rerun.activeGenerationAfter, result.activeGenerationAfter);
    });

    test('区分从未切换 / 切换前中断 / 切换后指针截断、删除、篡改：不回读旧键、不启用未提交候选', () {
      final legacy = _tombstoneLegacy();
      // 从未切换：只有旧数据，只读旧键，reason=notMigratedYet。
      final freshStore = InMemoryMigrationStore();
      freshStore.putRaw(
        MigrationDrill.legacyPath,
        canonicalJson(legacy.toPersonalJson()),
      );
      final never = MigrationDrill(freshStore).readTrusted();
      expect(never.source, TrustedReadSource.legacy);
      expect(never.reason, 'notMigratedYet');
      expect(never.readOnly, isTrue);
      expect(never.canRetry, isTrue);
      expect(never.records.map((e) => e.legacyKey), ['site|rewatched']);

      // 切换前中断：候选已写、无指针（也无提交证据），仍只读旧键并明确原因。
      final beforeStore = InMemoryMigrationStore();
      final crashed = MigrationDrill(beforeStore)
          .run(legacy, failAt: MigrationFailurePoint.crashBeforePointerSwitch);
      expect(crashed.success, isFalse);
      final before = MigrationDrill(beforeStore).readTrusted();
      expect(before.source, TrustedReadSource.legacy);
      expect(before.reason, 'candidatePendingPointerNotSwitched');
      expect(before.canRetry, isTrue);
      expect(before.generation, isNull);
      expect(before.data != null, isTrue);
      // 不自动启用候选代。
      expect(before.records.map((e) => e.legacyKey), ['site|rewatched']);

      // 成功切换后：分别截断 / 删除 / 篡改生效指针。
      void verifyDamaged(
        InMemoryMigrationStore store,
        void Function() damage,
        String expectedReason,
      ) {
        final ok = MigrationDrill(store).run(legacy);
        expect(ok.success, isTrue);
        expect(ok.switched, isTrue);
        damage();
        final read = MigrationDrill(store).readTrusted();
        expect(
          read.source,
          TrustedReadSource.recoveryMode,
          reason: expectedReason,
        );
        expect(read.reason, expectedReason);
        expect(read.data, isNull);
        expect(read.readOnly, isTrue);
        expect(read.memberWritesPaused, isTrue);
        expect(read.records, isEmpty);
        // 再次 run 不得覆盖或新建代、不得报告成功。
        final rerun = MigrationDrill(store).run(legacy);
        expect(rerun.success, isFalse, reason: expectedReason);
        expect(rerun.memberWritesPaused, isTrue);
        expect(store.read(MigrationDrill.generationPath(2)), isNull);
        // 仍不静默回读旧键。
        final readAgain = MigrationDrill(store).readTrusted();
        expect(readAgain.source, TrustedReadSource.recoveryMode);
      }

      final truncateStore = InMemoryMigrationStore();
      verifyDamaged(
        truncateStore,
        () =>
            truncateStore.putRaw(MigrationDrill.pointerPath, '{"generation":'),
        'pointerCorruptedAfterCommit',
      );
      final deleteStore = InMemoryMigrationStore();
      verifyDamaged(
        deleteStore,
        () => deleteStore.remove(MigrationDrill.pointerPath),
        'pointerMissingAfterCommit',
      );
      final tamperStore = InMemoryMigrationStore();
      verifyDamaged(tamperStore, () {
        final pointer = Map<String, dynamic>.from(
          jsonDecode(tamperStore.read(MigrationDrill.pointerPath)!) as Map,
        );
        pointer['digest'] = '0' * 64;
        tamperStore.putRaw(MigrationDrill.pointerPath, canonicalJson(pointer));
      }, 'pointerTampered');
    });

    test('真实文件存储：主文件损坏→副本恢复；主副本均坏→恢复模式不报成功；旧源摘要变化不覆盖', () {
      final dir = Directory.systemTemp.createTempSync('misa-file-recover-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = FileMigrationStore(dir);
      final legacy = _tombstoneLegacy();
      final first = MigrationDrill(store).run(legacy);
      expect(first.success, isTrue);
      final genFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}gen-1.json',
      );
      final recoveryFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}gen-1.recovery.json',
      );
      expect(genFile.existsSync(), isTrue);
      expect(recoveryFile.existsSync(), isTrue);
      expect(genFile.readAsStringSync().contains('synthetic-cookie'), isFalse);

      // 主文件损坏：run 不新建代，报告已迁移且走同代恢复副本。
      genFile.writeAsStringSync('{"broken": true');
      final rerun = MigrationDrill(FileMigrationStore(dir)).run(legacy);
      expect(rerun.success, isTrue);
      expect(rerun.alreadyMigrated, isTrue);
      expect(rerun.recoveredFromRecoveryCopy, isTrue);
      expect(rerun.createdRecords, 0);
      expect(rerun.activeGenerationAfter, 1);
      final readCopy = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(readCopy.source, TrustedReadSource.recoveryCopy);
      expect(readCopy.records.map((e) => e.legacyKey), ['site|rewatched']);

      // 副本也损坏：保持恢复模式暂停写入，run 必须失败。
      recoveryFile.writeAsStringSync('corrupted-recovery');
      final mode = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(mode.source, TrustedReadSource.recoveryMode);
      expect(mode.memberWritesPaused, isTrue);
      expect(mode.reason, 'activeAndRecoveryCopyCorrupted');
      final failed = MigrationDrill(FileMigrationStore(dir)).run(legacy);
      expect(failed.success, isFalse);
      expect(
        failed.failurePoint,
        MigrationFailurePoint.activeAndRecoveryCorrupted,
      );
      expect(failed.memberWritesPaused, isTrue);
      expect(
        File(
          '${dir.path}${Platform.pathSeparator}viewer-data'
          '${Platform.pathSeparator}gen-2.json',
        ).existsSync(),
        isFalse,
      );
    });

    test('真实文件 I/O 注入失败与内存故障分开：候选/指针写失败→不切换、不报成功', () {
      final dir = Directory.systemTemp.createTempSync('misa-io-fail-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final legacy = _tombstoneLegacy();

      // 候选文件写失败（截断部分写入）。
      final candidateFailStore = FileMigrationStore(
        dir,
        failWrite: (path) => path == MigrationDrill.generationPath(1),
        truncateOnFail: true,
      );
      final result = MigrationDrill(candidateFailStore).run(legacy);
      expect(result.success, isFalse);
      expect(result.failurePoint, MigrationFailurePoint.writeReturnedFalse);
      expect(result.failureReason, contains('writeCandidateFailed'));
      expect(result.memberWritesPaused, isTrue);
      expect(FileMigrationStore(dir).read(MigrationDrill.pointerPath), isNull);
      final read = MigrationDrill(FileMigrationStore(dir)).readTrusted();
      expect(read.source, TrustedReadSource.legacy);
      expect(read.reason, 'candidatePendingPointerNotSwitched');
      expect(read.canRetry, isTrue);

      // 清理后测指针写失败：候选有效但未切换指针。
      final dir2 = Directory.systemTemp.createTempSync('misa-io-fail2-');
      addTearDown(() => dir2.deleteSync(recursive: true));
      final pointerFailStore = FileMigrationStore(
        dir2,
        failWrite: (path) => path == MigrationDrill.pointerPath,
      );
      final result2 = MigrationDrill(pointerFailStore).run(legacy);
      expect(result2.success, isFalse);
      expect(result2.failurePoint, MigrationFailurePoint.writeReturnedFalse);
      expect(result2.failureReason, 'pointerWriteFailed');
      expect(FileMigrationStore(dir2).read(MigrationDrill.pointerPath), isNull);
      expect(
        FileMigrationStore(dir2).read(MigrationDrill.commitMarkerPath),
        isNull,
      );
      final read2 = MigrationDrill(FileMigrationStore(dir2)).readTrusted();
      expect(read2.source, TrustedReadSource.legacy);
      expect(read2.reason, 'candidatePendingPointerNotSwitched');
    });
  });

  group('01C-2 B LocalStore 快照对账与独立进程真实目录恢复', () {
    test('合成 LocalStore 快照（历史/收藏/搜索/片段/字幕记忆/删除标记）0/200/500/2000 条真实文件迁移对账', () {
      final metrics = <String>[];
      for (final count in [0, 200, 500, 2000]) {
        final snapshot = _snapshot(count);
        final legacy = LocalStoreSnapshotAdapter.fromLocalStoreSnapshot(
          snapshot,
          sourceVersion: 5,
          nonPersonal: {'driveCookie': 'snapshot-cookie-must-not-copy'},
        );
        final tombstones =
            (snapshot['historyTombstones'] as Map)['deleted'] as Map;
        final clear = (snapshot['historyTombstones'] as Map)['clear'] as String;
        final clearAt = int.parse(clear.split('|').first);
        final expectedLive = legacy.liveRecords.length;
        final expectedQuarantined = legacy.quarantinedRecords.length;
        // 清理前旧历史按清空时间过滤；边界同时间隔离；删除后重播保留。
        final liveKeys = legacy.liveRecords.map((e) => e.legacyKey).toSet();
        expect(
          liveKeys.contains(
            LocalStoreSnapshotAdapter.historyLegacyKey('site|cleared-old'),
          ),
          isFalse,
        );
        expect(
          liveKeys.contains(
            LocalStoreSnapshotAdapter.historyLegacyKey('site|deleted-only'),
          ),
          isFalse,
        );
        expect(
          liveKeys.contains(
            LocalStoreSnapshotAdapter.historyLegacyKey('site|cleared-boundary'),
          ),
          isFalse,
        );
        if (count > 0) {
          expect(
            liveKeys.contains(
              LocalStoreSnapshotAdapter.historyLegacyKey(
                'site|deleted-then-rewatch',
              ),
            ),
            isTrue,
          );
        }
        if (count > 4) {
          expect(expectedQuarantined, greaterThanOrEqualTo(1));
        }
        final dir = Directory.systemTemp.createTempSync('misa-snap-$count-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final store = FileMigrationStore(dir);
        final result = MigrationDrill(store).run(legacy);
        expect(result.success, isTrue, reason: 'size=$count');
        expect(result.switched, isTrue);
        expect(result.recordCount, expectedLive);
        expect(result.tombstoneCount, tombstones.length);
        expect(result.quarantinedCount, expectedQuarantined);
        expect(clearAt, 2000);
        final candidateRaw = store.read(MigrationDrill.generationPath(1))!;
        expect(candidateRaw.contains('snapshot-cookie-must-not-copy'), isFalse);
        final read = MigrationDrill(FileMigrationStore(dir)).readTrusted();
        expect(read.source, TrustedReadSource.generation);
        expect(read.records.length, expectedLive);
        final readKeys = read.records.map((e) => e.legacyKey).toSet();
        // 各类别都在白名单候选中出现且数量正确。
        if (count > 4) {
          int categoryCount(String category) => readKeys
              .where(
                (k) => LocalStoreSnapshotAdapter.categoryOfKey(k) == category,
              )
              .length;
          expect(
            categoryCount('history'),
            count + 1, // count 条正常 + 删除后重播 1 条
          );
          expect(categoryCount('favorite'), count ~/ 4);
          expect(categoryCount('search'), count ~/ 10);
          expect(categoryCount('skip'), count ~/ 10);
          expect(categoryCount('subtitle'), count ~/ 10);
        }
        // 重复迁移不新增代。
        final again = MigrationDrill(FileMigrationStore(dir)).run(legacy);
        expect(again.success, isTrue);
        expect(again.alreadyMigrated, isTrue);
        expect(again.createdRecords, 0);
        metrics.add(
          'size=$count records=$expectedLive tombstones=${tombstones.length} '
          'quarantined=$expectedQuarantined bytes=${result.candidateBytes} '
          'elapsedUs=${result.elapsedMicros}',
        );
      }
      // ignore: avoid_print
      print('01C-2 snapshot metrics: ${metrics.join(' | ')}');
    });

    test('独立进程：子进程关闭后新进程从真实目录恢复；主文件/指针损坏跨进程仍按规则进入恢复模式', () async {
      final dart = _findDart();
      expect(dart, isNotNull, reason: '需要可用的 dart 可执行文件以验证独立进程恢复');
      final script = File('tool/viewer_migration_recovery.dart');
      expect(script.existsSync(), isTrue);

      // 进程 1：真实文件迁移后退出。
      final dir = Directory.systemTemp.createTempSync('misa-proc-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final migrated = await _runChild(dart!, [
        script.path,
        'migrate',
        dir.path,
      ]);
      expect(migrated['success'], isTrue);
      expect(migrated['switched'], isTrue);
      expect(migrated['activeGeneration'], 1);
      expect(migrated['recordCount'], 25);
      expect(migrated['quarantinedCount'], 1);
      final expectedLive = List<String>.from(migrated['expectedLive'] as List);
      final genFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}gen-1.json',
      );
      final pointerFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}active.json',
      );
      expect(genFile.existsSync(), isTrue);
      expect(pointerFile.existsSync(), isTrue);
      expect(genFile.readAsStringSync().contains('synthetic-cookie'), isFalse);

      // 进程 2（全新进程，不共享内存）：从真实目录恢复。
      final recovered = await _runChild(dart, [
        script.path,
        'recover',
        dir.path,
      ]);
      expect(recovered['source'], 'generation');
      expect(recovered['generation'], 1);
      expect(recovered['readOnly'], false);
      expect(recovered['memberWritesPaused'], false);
      expect((recovered['records'] as List).cast<String>(), expectedLive);
      expect((recovered['quarantined'] as List).cast<String>(), [
        'site-alpha|ambiguous',
      ]);

      // 损坏主文件：新进程从同代恢复副本读取。
      genFile.writeAsStringSync('{"broken": true');
      final copyRecovered = await _runChild(dart, [
        script.path,
        'recover',
        dir.path,
      ]);
      expect(copyRecovered['source'], 'recoveryCopy');
      expect(copyRecovered['generation'], 1);
      expect((copyRecovered['records'] as List).cast<String>(), expectedLive);

      // 再损坏恢复副本：新进程进入恢复模式、暂停写入、不回读旧数据。
      final recoveryFile = File(
        '${dir.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}gen-1.recovery.json',
      );
      recoveryFile.writeAsStringSync('corrupted-recovery');
      final mode = await _runChild(dart, [script.path, 'recover', dir.path]);
      expect(mode['source'], 'recoveryMode');
      expect(mode['readOnly'], true);
      expect(mode['memberWritesPaused'], true);
      expect(mode['reason'], 'activeAndRecoveryCopyCorrupted');
      expect((mode['records'] as List), isEmpty);

      // 另一目录：成功迁移后删除生效指针，新进程不静默回读旧键。
      final dir2 = Directory.systemTemp.createTempSync('misa-proc2-');
      addTearDown(() => dir2.deleteSync(recursive: true));
      final migrated2 = await _runChild(dart, [
        script.path,
        'migrate',
        dir2.path,
      ]);
      expect(migrated2['success'], isTrue);
      File(
        '${dir2.path}${Platform.pathSeparator}viewer-data'
        '${Platform.pathSeparator}active.json',
      ).deleteSync();
      final missing = await _runChild(dart, [
        script.path,
        'recover',
        dir2.path,
      ]);
      expect(missing['source'], 'recoveryMode');
      expect(missing['reason'], 'pointerMissingAfterCommit');
      expect(missing['readOnly'], true);
      expect(missing['memberWritesPaused'], true);
      expect((missing['records'] as List), isEmpty);
    });
  });
}
