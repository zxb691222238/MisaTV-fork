// MISA-06-01 B 证据：完播清理保护（歧义、占用登记与释放后复核、重启结果）。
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
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
}) => VideoDownloadRecord(
  id: id,
  title: '离线-$id',
  url: '',
  sourceUrl: '',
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
  ownership: DownloadOwnership.member,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: work,
  episodeToken: token,
  versionId: versionId,
  retained: retained,
  filePath: filePath,
  directory: dir,
  receivedBytes: bytes.length,
  totalBytes: bytes.length,
  persistSource: false,
  createdAt: 10,
  updatedAt: 10,
);

String _sha(File f) => sha256Hex(f.readAsBytesSync());

void main() {
  test('generate watched-cleanup evidence', () async {
    final outDir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
    if (outDir == null || outDir.isEmpty) return;
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('misa_watched_ev_');
    final downloads = Directory(p.join(root.path, 'downloads'));
    await downloads.create(recursive: true);
    final store = await LocalStore.create();
    final settingsStore = DownloadSettingsStore();
    Future<(File, List<int>)> make(String name, int seed) async {
      final data = List<int>.generate(200 + seed, (i) => (i + seed * 11) % 251);
      final file = File(p.join(downloads.path, name));
      await file.writeAsBytes(data);
      return (file, data);
    }

    final (fV1, bV1) = await make('ep17_v1.mp4', 1);
    final (fV2, bV2) = await make('ep17_v2.mp4', 2);
    final (fRet, bRet) = await make('ep17_retained.mp4', 3);
    final (fPaused, bPaused) = await make('ep17_paused.mp4', 4);
    final (fEp18, bEp18) = await make('ep18.mp4', 5);
    final records = [
      _rec(
        id: 'ep17-v1',
        filePath: fV1.path,
        dir: downloads.path,
        bytes: bV1,
        versionId: 'v1',
      ),
      _rec(
        id: 'ep17-v2',
        filePath: fV2.path,
        dir: downloads.path,
        bytes: bV2,
        versionId: 'v2',
      ),
      _rec(
        id: 'ep17-retained',
        filePath: fRet.path,
        dir: downloads.path,
        bytes: bRet,
        versionId: 'v1',
        retained: true,
      ),
      _rec(
        id: 'ep17-paused',
        filePath: fPaused.path,
        dir: downloads.path,
        bytes: bPaused,
        versionId: 'v1',
        status: VideoDownloadStatus.paused,
      ),
      _rec(
        id: 'ep18',
        filePath: fEp18.path,
        dir: downloads.path,
        bytes: bEp18,
        token: 'S-E18',
        versionId: 'v1',
      ),
    ];
    await store.saveVideoDownloadRecords(records);
    final inUse = <String>{};
    final manager = VideoDownloadManager(
      store,
      settingsStore: settingsStore,
      managedRootsProvider: () => [downloads.path],
      inUsePathsProvider: () => Set<String>.from(inUse),
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
    )..loadIfNeeded();

    final digestsBefore = {
      'ep17_v1': _sha(fV1),
      'ep17_v2': _sha(fV2),
      'ep17_retained': _sha(fRet),
      'ep17_paused': _sha(fPaused),
      'ep18': _sha(fEp18),
    };
    final disabledManager = VideoDownloadManager(
      store,
      settingsStore: DownloadSettingsStore(),
      managedRootsProvider: () => [downloads.path],
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
    )..loadIfNeeded();
    final disabled = await disabledManager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      actingMemberId: 'jia',
    );
    disabledManager.dispose();
    await settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );

    // 未指定版本：v1/v2 多版本歧义，不删除。
    final ambiguous = await manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      actingMemberId: 'jia',
    );
    final ambigNoDelete =
        ambiguous.skippedReason == 'ambiguousTarget' &&
        fV1.existsSync() &&
        fV2.existsSync();

    // 指定 v1 但文件在播：登记待复核。
    inUse.add(fV1.path);
    final held = await manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    final heldWhileInUse = await manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    final v1DigestWhileHeld = _sha(fV1);

    // 释放后复核：只清 ep17-v1 一份。
    inUse.clear();
    final released = await manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    final digestsAfter = {
      'ep17_v1Exists': fV1.existsSync(),
      'ep17_v2': fV2.existsSync() ? _sha(fV2) : 'missing',
      'ep17_retained': fRet.existsSync() ? _sha(fRet) : 'missing',
      'ep17_paused': fPaused.existsSync() ? _sha(fPaused) : 'missing',
      'ep18': fEp18.existsSync() ? _sha(fEp18) : 'missing',
    };
    final remainingRecords = [for (final r in manager.records) r.id];

    // 重启：新管理器从同一存储加载，状态与文件一致，不自动再删。
    final restarted = VideoDownloadManager(
      store,
      settingsStore: settingsStore,
      managedRootsProvider: () => [downloads.path],
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
    )..loadIfNeeded();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final restart = {
      'pendingHolds': restarted.pendingWatchedCleanups().length,
      'records': [for (final r in restarted.records) r.id],
      'files': {
        'ep17_v1Exists': fV1.existsSync(),
        'ep17_v2Exists': fV2.existsSync(),
        'ep17_retainedExists': fRet.existsSync(),
        'ep17_pausedExists': fPaused.existsSync(),
        'ep18Exists': fEp18.existsSync(),
      },
    };
    restarted.dispose();
    manager.dispose();

    final payload = <String, dynamic>{
      'round': 'MISA-06-02',
      'rounds': ['MISA-06-01', 'MISA-06-02'],
      'role': 'B',
      'scenario': 'watched-cleanup-protection',
      'defaultDisabled': disabled.toJson(),
      'ambiguousVersions': ambiguous.toJson(),
      'heldInUse': held.toJson(),
      'heldWhileStillInUse': heldWhileInUse.toJson(),
      'releasedCleanup': released.toJson(),
      'digestsBefore': digestsBefore,
      'digestWhileHeld': {'ep17_v1': v1DigestWhileHeld},
      'digestsAfter': digestsAfter,
      'remainingRecords': remainingRecords,
      'restart': restart,
      'checks': {
        'defaultDisabledNoDelete': disabled.enabled == false,
        'ambiguousNoDelete': ambigNoDelete,
        'heldNoDelete':
            held.heldCount == 1 &&
            v1DigestWhileHeld == digestsBefore['ep17_v1'],
        'releasedDeletedOnlyExpectedOne':
            released.deletedRecords == 1 &&
            released.deletedFiles == 1 &&
            !fV1.existsSync(),
        'releasedBytesMatch': released.reclaimedBytes == bV1.length,
        'otherVersionDigestUnchanged':
            digestsAfter['ep17_v2'] == digestsBefore['ep17_v2'],
        'retainedDigestUnchanged':
            digestsAfter['ep17_retained'] == digestsBefore['ep17_retained'],
        'pausedDigestUnchanged':
            digestsAfter['ep17_paused'] == digestsBefore['ep17_paused'],
        'otherEpisodeDigestUnchanged':
            digestsAfter['ep18'] == digestsBefore['ep18'],
        'restartMatches':
            restart['pendingHolds'] == 0 &&
            !fV1.existsSync() &&
            fV2.existsSync() &&
            fRet.existsSync() &&
            fEp18.existsSync(),
      },
      'note': '真实临时文件与摘要；完播事件由测试直接调用（播放器接线由 A 负责）。',
      'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    final out = Directory(outDir);
    await out.create(recursive: true);
    await File(p.join(out.path, 'watched-cleanup-evidence.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    await root.delete(recursive: true);
  });
}
