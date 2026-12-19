// MISA-05-02 A4：正在播放的托管副本不能被下载删除守卫删除。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_file_ops.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
import 'package:kniephos/services/playback/playback_in_use.dart';

VideoDownloadRecord _record(String path) => VideoDownloadRecord(
  id: 'r1',
  title: '第17集',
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
  resourceKind: DownloadResourceKind.offlineCopy,
  verification: DownloadVerification.verified,
  persistSource: false,
  createdAt: 1,
  updatedAt: 1,
);

void main() {
  test('在播路径进入删除守卫的 inUse 分支', () async {
    PlaybackInUseRegistry.clearForTest();
    final dir = Directory.systemTemp.createTempSync('misa-0502-inuse-');
    addTearDown(() {
      PlaybackInUseRegistry.clearForTest();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}/17.mp4')..writeAsBytesSync([1, 2, 3]);
    PlaybackInUseRegistry.add(file.path);
    final guard = DownloadStorageGuard(
      inspect: (path) async => DownloadFsInfo(
        path: path,
        exists: true,
        isDirectory: false,
        isLink: false,
        realPath: path,
        size: 3,
      ),
      managedRootsProvider: () => [dir.path],
      inUsePathsProvider: () => PlaybackInUseRegistry.paths,
    );
    final record = _record(file.path);
    final blocked = await guard.check(record: record, allRecords: [record]);
    expect(blocked.allowed, isFalse);
    expect(blocked.reason, DownloadDeleteBlockReason.inUse);
    PlaybackInUseRegistry.remove(file.path);
    final allowed = await guard.check(record: record, allRecords: [record]);
    expect(allowed.allowed, isTrue);
  });
}
