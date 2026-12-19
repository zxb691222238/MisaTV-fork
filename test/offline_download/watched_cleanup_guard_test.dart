// MISA-06-01 B：完播清理保护（默认关闭、版本歧义、未完成/保留/外部/在播、
// 占用登记与释放后按原身份复核、只清预期一份、重启结果）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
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
  String? versionId = 'v1',
  bool retained = false,
  VideoDownloadStatus status = VideoDownloadStatus.completed,
  DownloadVerification verification = DownloadVerification.verified,
  DownloadOwnership ownership = DownloadOwnership.member,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
}) => VideoDownloadRecord(
  id: id,
  title: '离线-$id',
  url: 'https://a.example.com/$id.mp4',
  sourceUrl: 'https://a.example.com/$id.mp4',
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

class _Fx {
  _Fx({
    required this.root,
    required this.downloads,
    required this.store,
    required this.settingsStore,
    required this.manager,
    required this.files,
    required this.state,
  });

  final Directory root;
  final Directory downloads;
  final LocalStore store;
  final DownloadSettingsStore settingsStore;
  final VideoDownloadManager manager;
  final Map<String, File> files;
  final _State state;

  Future<void> dispose() async {
    manager.dispose();
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }
}

class _State {
  String current = 'jia';
  bool allow = true;
  final Set<String> inUse = <String>{};
  final Set<String> shared = <String>{};
}

Future<_Fx> _fx(
  List<VideoDownloadRecord> Function(Map<String, File> files, String dir)
  buildRecords,
) async {
  SharedPreferences.setMockInitialValues({});
  final root = await Directory.systemTemp.createTemp('misa_watched_');
  final downloads = Directory(p.join(root.path, 'downloads'));
  await downloads.create(recursive: true);
  final store = await LocalStore.create();
  final settingsStore = DownloadSettingsStore();
  final files = <String, File>{};
  final state = _State();
  final records = <VideoDownloadRecord>[];
  // 生成文件：由 buildRecords 通过 helper 写入。
  Future<List<int>> write(String name, int seed) async {
    final data = List<int>.generate(60 + seed, (i) => (i + seed * 7) % 251);
    final file = File(p.join(downloads.path, name));
    await file.writeAsBytes(data);
    files[name] = file;
    return data;
  }

  final bytes = <String, List<int>>{};
  for (var i = 0; i < 8; i++) {
    bytes['$i'] = await write('file_$i.mp4', i + 1);
  }
  records.addAll(buildRecords(files, downloads.path));
  await store.saveVideoDownloadRecords(records);
  final manager = VideoDownloadManager(
    store,
    settingsStore: settingsStore,
    managedRootsProvider: () => [downloads.path],
    inUsePathsProvider: () => Set<String>.from(state.inUse),
    sharedPathsProvider: () => Set<String>.from(state.shared),
    currentMemberIdProvider: () => state.current,
    allowsDownloadOperationProvider: (_) => state.allow,
  )..loadIfNeeded();
  return _Fx(
    root: root,
    downloads: downloads,
    store: store,
    settingsStore: settingsStore,
    manager: manager,
    files: files,
    state: state,
  );
}

List<int> _bytesOf(String name, int seed) =>
    List<int>.generate(60 + seed, (i) => (i + seed * 7) % 251);

void main() {
  test('同剧同集多版本未指定版本时不自动删除；指定版本只清该版本', () async {
    final fx = await _fx((files, dir) {
      final b1 = _bytesOf('file_0.mp4', 1);
      final b2 = _bytesOf('file_1.mp4', 2);
      return [
        _rec(
          id: 'v1',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: b1,
          versionId: 'v1',
        ),
        _rec(
          id: 'v2',
          filePath: files['file_1.mp4']!.path,
          dir: dir,
          bytes: b2,
          versionId: 'v2',
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );

    final ambiguous = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      actingMemberId: 'jia',
    );
    expect(ambiguous.ran, isFalse);
    expect(ambiguous.skippedReason, 'ambiguousTarget');
    expect(ambiguous.deletedFiles, 0);
    expect(ambiguous.outcomes.length, 2);
    expect(
      ambiguous.outcomes.every(
        (o) => o.reason == DownloadDeleteBlockReason.ambiguousTarget,
      ),
      isTrue,
    );
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(fx.files['file_1.mp4']!.existsSync(), isTrue);
    expect(fx.manager.byId('v1'), isNotNull);
    expect(fx.manager.byId('v2'), isNotNull);

    final picked = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(picked.ran, isTrue);
    expect(picked.deletedFiles, 1);
    expect(picked.reclaimedBytes, _bytesOf('file_0.mp4', 1).length);
    expect(fx.files['file_0.mp4']!.existsSync(), isFalse);
    expect(fx.manager.byId('v1'), isNull);
    expect(fx.files['file_1.mp4']!.existsSync(), isTrue);
    expect(fx.manager.byId('v2'), isNotNull);
  });

  test('同一版本存在多份可清理副本时也按歧义跳过', () async {
    final fx = await _fx((files, dir) {
      final b = _bytesOf('file_0.mp4', 1);
      return [
        _rec(
          id: 'copy1',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: b,
          versionId: 'v1',
        ),
        _rec(
          id: 'copy2',
          filePath: files['file_1.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_1.mp4', 2),
          versionId: 'v1',
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    final result = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(result.skippedReason, 'ambiguousTarget');
    expect(result.deletedFiles, 0);
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(fx.files['file_1.mp4']!.existsSync(), isTrue);
  });

  test('保留/未完成/未校验/外部原片/未归属均跳过；不同集不动', () async {
    final fx = await _fx((files, dir) {
      final b0 = _bytesOf('file_0.mp4', 1);
      return [
        _rec(
          id: 'retained',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: b0,
          retained: true,
        ),
        _rec(
          id: 'paused',
          filePath: files['file_1.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_1.mp4', 2),
          status: VideoDownloadStatus.paused,
        ),
        _rec(
          id: 'unverified',
          filePath: files['file_2.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_2.mp4', 3),
          verification: DownloadVerification.unverified,
        ),
        _rec(
          id: 'failedVerify',
          filePath: files['file_3.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_3.mp4', 4),
          verification: DownloadVerification.failed,
        ),
        _rec(
          id: 'external',
          filePath: files['file_4.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_4.mp4', 5),
          kind: DownloadResourceKind.externalOriginal,
        ),
        _rec(
          id: 'legacy',
          filePath: files['file_5.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_5.mp4', 6),
          ownership: DownloadOwnership.legacyUnowned,
        ),
        _rec(
          id: 'otherEp',
          filePath: files['file_6.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_6.mp4', 7),
          token: 'S-E18',
        ),
        _rec(
          id: 'otherMember',
          filePath: files['file_7.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_7.mp4', 8),
          member: 'ming',
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    final result = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(result.ran, isTrue);
    expect(result.deletedFiles, 0);
    final reasons = {for (final o in result.outcomes) o.recordId: o.reason};
    expect(reasons['retained'], DownloadDeleteBlockReason.protectedRetained);
    expect(reasons['paused'], DownloadDeleteBlockReason.notCompleted);
    expect(reasons['unverified'], DownloadDeleteBlockReason.notCompleted);
    expect(reasons['failedVerify'], DownloadDeleteBlockReason.notCompleted);
    expect(reasons['external'], DownloadDeleteBlockReason.externalOriginal);
    expect(reasons.containsKey('legacy'), isFalse);
    expect(reasons.containsKey('otherEp'), isFalse);
    expect(reasons.containsKey('otherMember'), isFalse);
    for (final name in fx.files.keys) {
      expect(fx.files[name]!.existsSync(), isTrue, reason: name);
    }
    expect(fx.manager.byId('legacy'), isNotNull);
    expect(fx.manager.byId('otherEp'), isNotNull);
    expect(fx.manager.byId('otherMember'), isNotNull);
  });

  test('共享引用路径跳过且不登记占用', () async {
    final fx = await _fx((files, dir) {
      return [
        _rec(
          id: 'ep17',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_0.mp4', 1),
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    fx.state.shared.add(fx.files['file_0.mp4']!.path);
    final result = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(result.ran, isTrue);
    expect(result.deletedFiles, 0);
    expect(result.heldCount, 0);
    expect(
      result.outcomes.single.reason,
      DownloadDeleteBlockReason.sharedReference,
    );
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(fx.manager.byId('ep17'), isNotNull);
    expect(fx.manager.pendingWatchedCleanups(), isEmpty);
  });

  test('权限收回与切档拒绝执行；占用时登记待复核，释放后按原身份只清一份', () async {
    final fx = await _fx((files, dir) {
      return [
        _rec(
          id: 'ep17',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_0.mp4', 1),
        ),
        _rec(
          id: 'ep18',
          filePath: files['file_1.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_1.mp4', 2),
          token: 'S-E18',
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    final ep17Bytes = _bytesOf('file_0.mp4', 1);
    final ep18Bytes = _bytesOf('file_1.mp4', 2);

    // 权限收回：不执行、不登记。
    fx.state.allow = false;
    final denied = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(denied.ran, isFalse);
    expect(denied.skippedReason, 'permissionDenied');
    expect(fx.manager.pendingWatchedCleanups(), isEmpty);
    fx.state.allow = true;

    // 完播时文件仍在播放/占用：跳过并登记原身份。
    fx.state.inUse.add(fx.files['file_0.mp4']!.path);
    final held = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(held.ran, isTrue);
    expect(held.deletedFiles, 0);
    expect(held.heldCount, 1);
    expect(held.outcomes.single.reason, DownloadDeleteBlockReason.inUse);
    expect(held.outcomes.single.retryable, isTrue);
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(fx.files['file_0.mp4']!.readAsBytesSync(), ep17Bytes);
    expect(fx.manager.byId('ep17'), isNotNull);

    // 仍占用时重试：保留登记，attempts 递增，文件不变。
    final stillHeld = await fx.manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(stillHeld.deletedFiles, 0);
    expect(stillHeld.holds.single.attempts, 1);
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(
      fx.manager.pendingWatchedCleanups(memberId: 'jia').single.attempts,
      1,
    );

    // 播放退出/释放后复核：只清 ep17 一份，其他集与记录不变。
    fx.state.inUse.clear();
    final released = await fx.manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(released.deletedRecords, 1);
    expect(released.deletedFiles, 1);
    expect(released.reclaimedBytes, ep17Bytes.length);
    expect(released.outcomes.single.deletedFile, isTrue);
    expect(fx.manager.pendingWatchedCleanups(), isEmpty);
    expect(fx.files['file_0.mp4']!.existsSync(), isFalse);
    expect(fx.manager.byId('ep17'), isNull);
    expect(fx.files['file_1.mp4']!.existsSync(), isTrue);
    expect(fx.files['file_1.mp4']!.readAsBytesSync(), ep18Bytes);
    expect(fx.manager.byId('ep18'), isNotNull);

    // 再次重试：无可执行项，不重复删除。
    final again = await fx.manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(again.deletedFiles, 0);
    expect(fx.files['file_1.mp4']!.existsSync(), isTrue);
  });

  test('待复核期间身份/版本/保留变化或关闭设置时不按旧登记删除', () async {
    final fx = await _fx((files, dir) {
      return [
        _rec(
          id: 'ep17',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_0.mp4', 1),
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    fx.state.inUse.add(fx.files['file_0.mp4']!.path);
    final held = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(held.heldCount, 1);
    fx.state.inUse.clear();

    // 关闭设置：不执行，保留登记。
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: false),
    );
    final disabled = await fx.manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(disabled.enabled, isFalse);
    expect(disabled.skippedReason, 'disabled');
    expect(fx.manager.pendingWatchedCleanups(), isNotEmpty);
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );

    // 记录被改为保留：移除登记，不删除。
    fx.manager.byId('ep17')!.retained = true;
    final retained = await fx.manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(retained.deletedFiles, 0);
    expect(
      retained.outcomes.single.reason,
      DownloadDeleteBlockReason.protectedRetained,
    );
    expect(fx.manager.pendingWatchedCleanups(), isEmpty);
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);

    // 再次登记后版本变化：身份不匹配，不删除。
    fx.manager.byId('ep17')!.retained = false;
    fx.state.inUse.add(fx.files['file_0.mp4']!.path);
    await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    fx.state.inUse.clear();
    fx.manager.byId('ep17')!.versionId = 'v2';
    final changed = await fx.manager.retryPendingWatchedCleanups(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(changed.deletedFiles, 0);
    expect(
      changed.outcomes.single.reason,
      DownloadDeleteBlockReason.fileChanged,
    );
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(fx.manager.byId('ep17'), isNotNull);
  });

  test('重启后不自动删除旧待复核：登记持久化保留，文件不变，显式复核才清理', () async {
    final fx = await _fx((files, dir) {
      return [
        _rec(
          id: 'ep17',
          filePath: files['file_0.mp4']!.path,
          dir: dir,
          bytes: _bytesOf('file_0.mp4', 1),
        ),
      ];
    });
    addTearDown(fx.dispose);
    await fx.settingsStore.save(
      'jia',
      const DownloadSettings(autoCleanWatched: true),
    );
    fx.state.inUse.add(fx.files['file_0.mp4']!.path);
    final held = await fx.manager.cleanWatchedForMember(
      memberId: 'jia',
      workId: 'sourceA|vod1',
      episodeToken: 'S-E17',
      versionId: 'v1',
      actingMemberId: 'jia',
    );
    expect(held.heldCount, 1);
    final digestBefore = fx.files['file_0.mp4']!.readAsBytesSync();

    // 模拟进程重启：新管理器从同一存储加载持久化登记，不自动删文件。
    final restarted = VideoDownloadManager(
      fx.store,
      settingsStore: fx.settingsStore,
      managedRootsProvider: () => [fx.downloads.path],
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
    )..loadIfNeeded();
    addTearDown(restarted.dispose);
    await restarted.ensureWatchedCleanupsLoaded();
    expect(restarted.pendingWatchedCleanups(), hasLength(1));
    expect(restarted.byId('ep17'), isNotNull);
    expect(fx.files['file_0.mp4']!.existsSync(), isTrue);
    expect(fx.files['file_0.mp4']!.readAsBytesSync(), digestBefore);

    // 重启后显式恢复复核（文件已释放）：按当前状态清理一份。
    final reClean = await restarted.resumePendingWatchedCleanupsOnRestart(
      memberId: 'jia',
      actingMemberId: 'jia',
    );
    expect(reClean.deletedFiles, 1);
    expect(reClean.reclaimedBytes, digestBefore.length);
    expect(restarted.pendingWatchedCleanups(), isEmpty);
    expect(fx.files['file_0.mp4']!.existsSync(), isFalse);
    expect(restarted.byId('ep17'), isNull);
  });
}
