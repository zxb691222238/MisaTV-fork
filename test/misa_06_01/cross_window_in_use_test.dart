// MISA-06-01 A3：独立窗口写入的在播路径必须被主窗口的删除守卫看到。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/playback/playback_in_use.dart';
import 'package:kniephos/services/playback/playback_in_use_storage_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

VideoDownloadRecord _record(String id, String path) => VideoDownloadRecord(
  id: id,
  title: id,
  url: '',
  sourceUrl: '',
  filePath: path,
  status: VideoDownloadStatus.completed,
  schemaVersion: 2,
  ownership: DownloadOwnership.member,
  memberId: 'viewer-a',
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: 'site|show',
  episodeToken: 'S-E17',
  sourceKey: 'site',
  vodId: 'show',
  resourceKind: DownloadResourceKind.offlineCopy,
  persistSource: false,
  createdAt: 1,
  updatedAt: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlaybackInUseRegistry.clearForTest();
  });
  tearDown(() => PlaybackInUseRegistry.clearForTest());

  test('子窗 owner 文件的在播路径进入主窗占用集合，删除被拒绝', () async {
    final dir = Directory.systemTemp.createTempSync('misa-0601-inuse-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/ep.mp4')..writeAsBytesSync([1, 2, 3]);
    // 模拟独立播放器窗口（另一个引擎）写入自己的 owner 文件。
    writePlaybackInUsePaths('child-window-sim', {file.path});

    expect(PlaybackInUseRegistry.paths, contains(file.path));

    final store = await LocalStore.create();
    await store.saveVideoDownloadRecords([_record('ep17', file.path)]);
    final manager = VideoDownloadManager(
      store,
      currentMemberIdProvider: () => 'viewer-a',
      allowsDownloadOperationProvider: (_) => true,
      inUsePathsProvider: () => PlaybackInUseRegistry.paths,
      managedRootsProvider: () => [dir.path],
    )..loadIfNeeded();
    final plan = await manager.previewScopeClear(
      memberId: 'viewer-a',
      deleteFiles: true,
    );
    expect(plan.rejected, isFalse);
    expect(plan.items.single.skipReason, DownloadDeleteBlockReason.inUse);
    final result = await manager.executeScopeClear(
      plan,
      actingMemberId: 'viewer-a',
    );
    expect(result.rejected, isFalse);
    expect(result.reclaimedBytes, 0);
    expect(File(file.path).existsSync(), isTrue);
    expect(manager.records, hasLength(1));
  });

  test('释放后路径从占用集合消失', () {
    final path = '${Directory.systemTemp.path}/released.mp4';
    PlaybackInUseRegistry.add(path);
    expect(PlaybackInUseRegistry.paths, contains(path));
    PlaybackInUseRegistry.remove(path);
    expect(PlaybackInUseRegistry.paths, isNot(contains(path)));
  });
}
