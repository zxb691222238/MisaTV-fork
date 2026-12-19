// MISA-06-02 B2 证据：完播延迟清理的重启处理与保护场景。
// 实测回收前后文件与字节，覆盖另一个成员、保留项、正在播放、私人原片、
// 转离线（缓存转离线副本）与归属不明（旧任务/无归属）；无法确认占用或
// 归属时保留文件与登记。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

VideoDownloadRecord _rec({
  required String id,
  required String filePath,
  required String dir,
  required List<int> bytes,
  String member = 'jia',
  String work = 'sourceA|vod1',
  String token = 'S-E17',
  String versionId = 'v1',
  bool retained = false,
  VideoDownloadStatus status = VideoDownloadStatus.completed,
  DownloadVerification verification = DownloadVerification.verified,
  DownloadOwnership ownership = DownloadOwnership.member,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
  String stage = '',
}) => VideoDownloadRecord(
  id: id,
  title: '离线-$id',
  url: 'https://a.example.com/$id.mp4',
  sourceUrl: 'https://a.example.com/$id.mp4',
  stage: stage,
  status: status,
  verification: verification,
  contentSha256: verification == DownloadVerification.verified
      ? sha256Hex(bytes)
      : '',
  verifiedBytes: verification == DownloadVerification.verified
      ? bytes.length
      : 0,
  verifiedAt: verification == DownloadVerification.verified ? 1 : 0,
  resourceKind: kind,
  memberId: member,
  ownership: ownership,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: work,
  episodeToken: token,
  versionId: versionId,
  sourceKey: 'sourceA',
  vodId: 'vod1',
  retained: retained,
  filePath: filePath,
  directory: dir,
  receivedBytes: bytes.length,
  totalBytes: bytes.length,
  persistSource: false,
  createdAt: 10,
  updatedAt: 10,
);

void main() {
  test('generate watched-cleanup restart evidence', () async {
    final outDir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
    if (outDir == null || outDir.isEmpty) return;
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp(
      'misa_watched_restart_ev_',
    );
    final downloads = Directory(p.join(root.path, 'downloads'));
    await downloads.create(recursive: true);
    final store = await LocalStore.create();
    final settingsStore = DownloadSettingsStore();

    final files = <String, File>{};
    final bytes = <String, List<int>>{};
    Future<void> make(String key, String name, int seed) async {
      final data = List<int>.generate(
        180 + seed * 7,
        (i) => (i * 13 + seed * 5) % 251,
      );
      final file = File(p.join(downloads.path, name));
      await file.writeAsBytes(data);
      files[key] = file;
      bytes[key] = data;
    }

    await make('otherMember', 'other_member.mp4', 1);
    await make('retained', 'retained.mp4', 2);
    await make('inUse', 'in_use.mp4', 3);
    await make('external', 'external_original.mp4', 4);
    await make('converted', 'converted_cache.mp4', 5);
    await make('streamCache', 'stream_cache.mp4', 6);
    await make('legacyUnknown', 'legacy_unknown.mp4', 7);
    await make('legacyUnowned', 'legacy_unowned.mp4', 8);

    final records = <VideoDownloadRecord>[
      // 另一个成员的同剧同集离线副本：不属于当前成员，不参与本次清理。
      _rec(
        id: 'other-member',
        filePath: files['otherMember']!.path,
        dir: downloads.path,
        bytes: bytes['otherMember']!,
        member: 'ming',
      ),
      // 保留项：用户手动保留，不自动清理。
      _rec(
        id: 'retained',
        filePath: files['retained']!.path,
        dir: downloads.path,
        bytes: bytes['retained']!,
        retained: true,
      ),
      // 正在播放：完播时被占用，登记待复核。
      _rec(
        id: 'in-use',
        filePath: files['inUse']!.path,
        dir: downloads.path,
        bytes: bytes['inUse']!,
      ),
      // 私人原片（外部原片）：只读来源，任何清理都不能删除。
      _rec(
        id: 'external',
        filePath: files['external']!.path,
        dir: downloads.path,
        bytes: bytes['external']!,
        kind: DownloadResourceKind.externalOriginal,
      ),
      // 转离线（缓存转离线副本）：受托管但默认保留，不自动清理。
      _rec(
        id: 'converted',
        filePath: files['converted']!.path,
        dir: downloads.path,
        bytes: bytes['converted']!,
        retained: true,
        stage: '已转为离线副本',
      ),
      // 流式缓存：非托管离线副本，不参与完播自动清理。
      _rec(
        id: 'stream-cache',
        filePath: files['streamCache']!.path,
        dir: downloads.path,
        bytes: bytes['streamCache']!,
        kind: DownloadResourceKind.streamCache,
      ),
      // 归属当前成员但来源不明的旧任务：非离线副本，不自动清理。
      _rec(
        id: 'legacy-unknown',
        filePath: files['legacyUnknown']!.path,
        dir: downloads.path,
        bytes: bytes['legacyUnknown']!,
        kind: DownloadResourceKind.legacyUnknown,
      ),
      // 归属不明的旧任务（无归属）：不参与本次清理。
      _rec(
        id: 'legacy-unowned',
        filePath: files['legacyUnowned']!.path,
        dir: downloads.path,
        bytes: bytes['legacyUnowned']!,
        ownership: DownloadOwnership.legacyUnowned,
        kind: DownloadResourceKind.legacyUnknown,
      ),
    ];
    await store.saveVideoDownloadRecords(records);

    Map<String, dynamic> snapshotFiles() => <String, dynamic>{
      for (final entry in files.entries)
        entry.key: <String, dynamic>{
          'exists': entry.value.existsSync(),
          'bytes': entry.value.existsSync() ? entry.value.lengthSync() : 0,
          'sha256': entry.value.existsSync()
              ? sha256Hex(entry.value.readAsBytesSync())
              : '',
        },
    };
    bool unchanged(
      Map<String, dynamic> before,
      Map<String, dynamic> after,
      String key,
    ) {
      final b = before[key] as Map<String, dynamic>;
      final a = after[key] as Map<String, dynamic>;
      return a['exists'] == true &&
          a['bytes'] == b['bytes'] &&
          a['sha256'] == b['sha256'];
    }

    final inUse = <String>{files['inUse']!.path};
    VideoDownloadManager build() => VideoDownloadManager(
      store,
      settingsStore: settingsStore,
      managedRootsProvider: () => [downloads.path],
      inUsePathsProvider: () => Set<String>.from(inUse),
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
    )..loadIfNeeded();

    await settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    final before = snapshotFiles();
    final holdsFile = File(p.join(downloads.path, '.misa_watched_holds.json'));
    final holdsFileExistedBefore = holdsFile.existsSync();

    final manager = build();
    final clean = await manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    final afterClean = snapshotFiles();
    final holdsPersisted = holdsFile.existsSync();
    Map<String, dynamic>? holdsOnDisk;
    if (holdsPersisted) {
      final decoded = jsonDecode(holdsFile.readAsStringSync());
      if (decoded is Map) {
        holdsOnDisk = <String, dynamic>{
          'topKeys': decoded.keys.toList(),
          'holds': [
            for (final item in (decoded['holds'] as List? ?? const []))
              if (item is Map)
                <String, dynamic>{
                  'recordId': item['recordId'],
                  'memberId': item['memberId'],
                  'episodeToken': item['episodeToken'],
                  'reason': item['reason'],
                  'keys': item.keys.toList(),
                },
          ],
        };
      }
    }
    final cleanReasons = <String, String>{
      for (final outcome in clean.outcomes)
        outcome.recordId: outcome.reason.name,
    };
    final cleanRecordIds = [for (final r in manager.records) r.id];
    manager.dispose();

    // 模拟进程重启：新管理器从同一存储与持久化登记恢复，不自动删除旧待复核。
    final restarted = build();
    await restarted.ensureWatchedCleanupsLoaded();
    final restartHolds = [
      for (final hold in restarted.pendingWatchedCleanups()) hold.toJson(),
    ];
    final afterRestart = snapshotFiles();

    // 重启后文件仍在播放：保留登记，文件与字节不变。
    final stillHeld = await restarted.resumePendingWatchedCleanupsOnRestart(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    final afterStillInUse = snapshotFiles();
    final holdsAfterStillInUse = [
      for (final hold in restarted.pendingWatchedCleanups()) hold.toJson(),
    ];

    // 释放占用后显式恢复复核：只清 in-use 一份，其他文件与字节不变。
    inUse.clear();
    final released = await restarted.resumePendingWatchedCleanupsOnRestart(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    final afterReleased = snapshotFiles();
    final remainingRecords = [for (final r in restarted.records) r.id];
    final holdsAfterReleased = restarted.pendingWatchedCleanups().length;
    restarted.dispose();

    final otherKeys = <String>[
      'otherMember',
      'retained',
      'external',
      'converted',
      'streamCache',
      'legacyUnknown',
      'legacyUnowned',
    ];
    final checks = <String, bool>{
      'defaultEnabledForTest': clean.enabled,
      'otherMemberUntouched':
          unchanged(before, afterClean, 'otherMember') &&
          cleanRecordIds.contains('other-member') &&
          !cleanReasons.containsKey('other-member'),
      'retainedUntouched':
          unchanged(before, afterClean, 'retained') &&
          cleanReasons['retained'] == 'protectedRetained',
      'inUseHeldNotDeleted':
          unchanged(before, afterClean, 'inUse') &&
          clean.heldCount == 1 &&
          clean.deletedFiles == 0 &&
          cleanReasons['in-use'] == 'inUse',
      'externalOriginalUntouched':
          unchanged(before, afterClean, 'external') &&
          cleanReasons['external'] == 'externalOriginal',
      'convertedCacheCopyUntouched':
          unchanged(before, afterClean, 'converted') &&
          cleanReasons['converted'] == 'protectedRetained',
      'streamCacheUntouched':
          unchanged(before, afterClean, 'streamCache') &&
          cleanReasons['stream-cache'] == 'notManagedCopy',
      'legacyUnknownUntouched':
          unchanged(before, afterClean, 'legacyUnknown') &&
          cleanReasons['legacy-unknown'] == 'notManagedCopy',
      'legacyUnownedUntouched':
          unchanged(before, afterClean, 'legacyUnowned') &&
          cleanRecordIds.contains('legacy-unowned') &&
          !cleanReasons.containsKey('legacy-unowned'),
      'holdsFileOnlyIdentityFields':
          !holdsFileExistedBefore &&
          holdsPersisted &&
          holdsOnDisk != null &&
          (holdsOnDisk['holds'] as List).length == 1 &&
          ((holdsOnDisk['holds'] as List).single as Map)['recordId'] ==
              'in-use' &&
          ((holdsOnDisk['holds'] as List).single as Map)['keys'].every(
            (k) =>
                !'$k'.toLowerCase().contains('path') &&
                !'$k'.toLowerCase().contains('url'),
          ),
      'restartKeepsAllFilesAndHold':
          restartHolds.length == 1 &&
          restartHolds.single['recordId'] == 'in-use' &&
          otherKeys.every((k) => unchanged(before, afterRestart, k)) &&
          unchanged(before, afterRestart, 'inUse'),
      'restartStillInUseKeepsHold':
          stillHeld.deletedFiles == 0 &&
          stillHeld.heldCount == 1 &&
          stillHeld.holds.single.attempts == 1 &&
          holdsAfterStillInUse.length == 1 &&
          unchanged(before, afterStillInUse, 'inUse'),
      'releasedDeletesOnlyExpected':
          released.deletedRecords == 1 &&
          released.deletedFiles == 1 &&
          released.reclaimedBytes == bytes['inUse']!.length &&
          afterReleased['inUse']['exists'] == false &&
          otherKeys.every((k) => unchanged(before, afterReleased, k)),
      'releasedRecordsAndHoldsCleared':
          holdsAfterReleased == 0 &&
          remainingRecords.length == records.length - 1 &&
          !remainingRecords.contains('in-use'),
    };

    final payload = <String, dynamic>{
      'round': 'MISA-06-02',
      'role': 'B',
      'scenario': 'watched-cleanup-restart-protection',
      'before': before,
      'afterClean': afterClean,
      'afterRestart': afterRestart,
      'afterStillInUse': afterStillInUse,
      'afterReleased': afterReleased,
      'clean': clean.toJson(),
      'cleanReasons': cleanReasons,
      'holdsOnDisk': holdsOnDisk,
      'restartHolds': restartHolds,
      'stillInUseResume': stillHeld.toJson(),
      'holdsAfterStillInUse': holdsAfterStillInUse,
      'releasedResume': released.toJson(),
      'remainingRecords': remainingRecords,
      'reclaimed': <String, dynamic>{
        'expectedInUseBytes': bytes['inUse']!.length,
        'reportedReclaimedBytes': released.reclaimedBytes,
      },
      'checks': checks,
      'allOk': checks.values.every((v) => v),
      'note':
          '真实临时文件与摘要；完播事件与重启由测试直接调用管理器，播放器接线由 A 负责。'
          '转离线指缓存转离线副本（保留）；归属不明含无归属旧任务与来源不明旧任务。',
      'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    final out = Directory(outDir);
    await out.create(recursive: true);
    await File(p.join(out.path, 'watched-cleanup-restart-evidence.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    expect(checks.values.every((v) => v), isTrue, reason: '$checks');
    await root.delete(recursive: true);
  });
}
