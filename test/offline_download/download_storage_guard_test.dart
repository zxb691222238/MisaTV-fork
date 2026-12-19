import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_file_ops.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
import 'package:path/path.dart' as p;

VideoDownloadRecord _record({
  String id = 'r1',
  String filePath = '',
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
  DownloadOwnership ownership = DownloadOwnership.member,
  String memberId = 'm1',
}) => VideoDownloadRecord(
  id: id,
  title: 't',
  url: 'https://a.example.com/x.mp4',
  sourceUrl: 'https://a.example.com/x.mp4',
  filePath: filePath,
  resourceKind: kind,
  ownership: ownership,
  memberId: memberId,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: 's|1',
  episodeToken: 'S-E1',
);

void main() {
  group('纯函数删除判定', () {
    const root = r'C:\managed\downloads';
    final target = p.join(root, 'ep17.mp4');

    DownloadDeleteDecision decide(
      VideoDownloadRecord record, {
      List<VideoDownloadRecord>? all,
      List<String> roots = const [root],
      Set<String> inUse = const {},
      Set<String> shared = const {},
      bool allowUnowned = false,
      DownloadPathSnapshot? snapshot,
    }) => evaluateDeleteDecision(
      record: record,
      allRecords: all ?? [record],
      managedRoots: roots,
      inUsePaths: inUse,
      sharedPaths: shared,
      allowUnowned: allowUnowned,
      snapshot: snapshot,
    );

    test('外部原片永远不能删除', () {
      final record = _record(
        filePath: target,
        kind: DownloadResourceKind.externalOriginal,
      );
      final d = decide(
        record,
        snapshot: DownloadPathSnapshot(normalizedPath: target, exists: true),
      );
      expect(d.allowed, isFalse);
      expect(d.reason, DownloadDeleteBlockReason.externalOriginal);
    });

    test('流式缓存/非托管副本不能当作下载文件删除', () {
      final record = _record(
        filePath: target,
        kind: DownloadResourceKind.streamCache,
      );
      final d = decide(record);
      expect(d.allowed, isFalse);
      expect(d.reason, DownloadDeleteBlockReason.notManagedCopy);
    });

    test('未归属旧任务默认拒绝，明确允许后放行', () {
      final record = _record(
        filePath: target,
        ownership: DownloadOwnership.legacyUnowned,
        memberId: '',
      );
      expect(decide(record).reason, DownloadDeleteBlockReason.unowned);
      final d = decide(
        record,
        allowUnowned: true,
        snapshot: DownloadPathSnapshot(normalizedPath: target, exists: true),
      );
      expect(d.allowed, isTrue);
    });

    test('空路径、越界 ..、同名前缀兄弟目录、空根目录都拒绝', () {
      expect(
        decide(_record(filePath: '')).reason,
        DownloadDeleteBlockReason.emptyPath,
      );
      final escape = p.join(root, '..', 'evil', 'x.mp4');
      final dEscape = decide(_record(filePath: escape));
      expect(dEscape.allowed, isFalse);
      expect(dEscape.reason, DownloadDeleteBlockReason.outsideManagedRoot);

      final sibling = p.join('${root}_other', 'x.mp4');
      final dSibling = decide(_record(filePath: sibling));
      expect(dSibling.allowed, isFalse);
      expect(dSibling.reason, DownloadDeleteBlockReason.outsideManagedRoot);

      final dNoRoot = decide(_record(filePath: target), roots: const []);
      expect(dNoRoot.allowed, isFalse);
      expect(dNoRoot.reason, DownloadDeleteBlockReason.outsideManagedRoot);
    });

    test('符号链接/目录联接、目录、缺失文件拒绝', () {
      final record = _record(filePath: target);
      final link = decide(
        record,
        snapshot: DownloadPathSnapshot(
          normalizedPath: target,
          exists: true,
          isLink: true,
        ),
      );
      expect(link.allowed, isFalse);
      expect(link.reason, DownloadDeleteBlockReason.symlinkOrJunction);

      final redirected = decide(
        record,
        snapshot: DownloadPathSnapshot(
          normalizedPath: target,
          exists: true,
          realPath: r'C:\outside\real.mp4',
        ),
      );
      expect(redirected.allowed, isFalse);
      expect(redirected.reason, DownloadDeleteBlockReason.symlinkOrJunction);

      final dir = decide(
        record,
        snapshot: DownloadPathSnapshot(
          normalizedPath: target,
          exists: true,
          isDirectory: true,
        ),
      );
      expect(dir.reason, DownloadDeleteBlockReason.notAFile);

      final missing = decide(
        record,
        snapshot: DownloadPathSnapshot(normalizedPath: target, exists: false),
      );
      expect(missing.reason, DownloadDeleteBlockReason.missing);
    });

    test('正在播放、共享引用、其他记录引用同一文件都拒绝', () {
      final record = _record(filePath: target);
      final snapshot = DownloadPathSnapshot(
        normalizedPath: target,
        exists: true,
        realPath: target,
      );
      final inUse = decide(
        record,
        inUse: {target.toLowerCase()},
        snapshot: snapshot,
      );
      expect(inUse.reason, DownloadDeleteBlockReason.inUse);

      final shared = decide(record, shared: {target}, snapshot: snapshot);
      expect(shared.reason, DownloadDeleteBlockReason.sharedReference);

      final other = _record(id: 'r2', filePath: target.toUpperCase());
      final referenced = decide(
        record,
        all: [record, other],
        snapshot: snapshot,
      );
      expect(referenced.reason, DownloadDeleteBlockReason.sharedReference);
    });

    test('合法托管副本放行', () {
      final record = _record(filePath: target);
      final d = decide(
        record,
        snapshot: DownloadPathSnapshot(
          normalizedPath: target,
          exists: true,
          realPath: target,
        ),
      );
      expect(d.allowed, isTrue);
      expect(d.reason, DownloadDeleteBlockReason.none);
    });
  });

  group('真实文件系统守卫', () {
    late Directory root;
    late Directory outside;
    late DownloadStorageGuard guard;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('misa_guard_root_');
      outside = await Directory.systemTemp.createTemp('misa_guard_out_');
      guard = DownloadStorageGuard(
        managedRootsProvider: () => [root.path],
        inUsePathsProvider: () => {p.join(root.path, 'playing.mp4')},
        sharedPathsProvider: () => {p.join(root.path, 'shared.mp4')},
      );
    });

    tearDown(() async {
      try {
        await root.delete(recursive: true);
      } catch (_) {}
      try {
        await outside.delete(recursive: true);
      } catch (_) {}
    });

    test('合法托管副本删除文件与 .part，报告实际回收字节', () async {
      final target = p.join(root.path, 'ep17.mp4');
      final part = File('$target.part');
      await File(target).writeAsBytes(List<int>.filled(64, 7));
      await part.writeAsString('half');
      final record = _record(filePath: target);
      final outcome = await guard.deleteRecordFile(
        record: record,
        allRecords: [record],
      );
      expect(outcome.allowed, isTrue);
      expect(outcome.deleted, isTrue);
      expect(outcome.reclaimedBytes, 64);
      expect(await File(target).exists(), isFalse);
      expect(await part.exists(), isFalse);
    });

    test('正在播放、共享引用、外部原片、越界旧路径都不会被删', () async {
      final playing = File(p.join(root.path, 'playing.mp4'));
      final shared = File(p.join(root.path, 'shared.mp4'));
      final outsideFile = File(p.join(outside.path, 'original.mp4'));
      await playing.writeAsString('playing');
      await shared.writeAsString('shared');
      await outsideFile.writeAsString('original');

      final playOutcome = await guard.deleteRecordFile(
        record: _record(id: 'p', filePath: playing.path),
        allRecords: [_record(id: 'p', filePath: playing.path)],
      );
      expect(playOutcome.allowed, isFalse);
      expect(playOutcome.reason, DownloadDeleteBlockReason.inUse);
      expect(await playing.exists(), isTrue);

      final sharedOutcome = await guard.deleteRecordFile(
        record: _record(id: 's', filePath: shared.path),
        allRecords: [_record(id: 's', filePath: shared.path)],
      );
      expect(sharedOutcome.reason, DownloadDeleteBlockReason.sharedReference);
      expect(await shared.exists(), isTrue);

      final external = _record(
        id: 'e',
        filePath: playing.path,
        kind: DownloadResourceKind.externalOriginal,
      );
      final externalOutcome = await guard.deleteRecordFile(
        record: external,
        allRecords: [external],
      );
      expect(
        externalOutcome.reason,
        DownloadDeleteBlockReason.externalOriginal,
      );
      expect(await playing.exists(), isTrue);

      final escapePath = p.join(
        root.path,
        '..',
        p.basename(outside.path),
        'original.mp4',
      );
      final escape = _record(id: 'x', filePath: escapePath);
      final escapeOutcome = await guard.deleteRecordFile(
        record: escape,
        allRecords: [escape],
      );
      expect(
        escapeOutcome.reason,
        DownloadDeleteBlockReason.outsideManagedRoot,
      );
      expect(await outsideFile.exists(), isTrue);
    });

    test('目录与链接不会被删除', () async {
      final dir = Directory(p.join(root.path, 'folder.mp4'));
      await dir.create();
      final dirRecord = _record(id: 'd', filePath: dir.path);
      final dirOutcome = await guard.deleteRecordFile(
        record: dirRecord,
        allRecords: [dirRecord],
      );
      expect(dirOutcome.reason, DownloadDeleteBlockReason.notAFile);
      expect(await dir.exists(), isTrue);

      final linkPath = p.join(root.path, 'link.mp4');
      var linkCreated = false;
      try {
        await Link(linkPath).create(p.join(outside.path, 'original.mp4'));
        linkCreated = true;
      } catch (_) {
        // 某些 Windows 环境不允许创建符号链接，跳过真实链接用例；
        // 纯函数用例已覆盖链接拒绝逻辑。
      }
      if (linkCreated) {
        final linkRecord = _record(id: 'l', filePath: linkPath);
        final linkOutcome = await guard.deleteRecordFile(
          record: linkRecord,
          allRecords: [linkRecord],
        );
        expect(linkOutcome.reason, DownloadDeleteBlockReason.symlinkOrJunction);
        expect(await Link(linkPath).exists(), isTrue);
      }

      // 注入探测：即使文件系统不支持链接，守卫也按快照拒绝目录联接。
      final fakeGuard = DownloadStorageGuard(
        managedRootsProvider: () => [root.path],
        inspect: (path) async => DownloadFsInfo(
          path: path,
          exists: true,
          isDirectory: false,
          isLink: true,
          realPath: p.join(outside.path, 'original.mp4'),
          size: 8,
        ),
        deleteFile: (path) async => false,
      );
      final fake = _record(
        id: 'j',
        filePath: p.join(root.path, 'junction.mp4'),
      );
      final fakeOutcome = await fakeGuard.deleteRecordFile(
        record: fake,
        allRecords: [fake],
      );
      expect(fakeOutcome.reason, DownloadDeleteBlockReason.symlinkOrJunction);
    });

    test('inspectDownloadPath 与删除辅助函数', () async {
      final file = File(p.join(root.path, 'a.mp4'));
      await file.writeAsString('abc');
      final info = await inspectDownloadPath(file.path);
      expect(info.exists, isTrue);
      expect(info.isDirectory, isFalse);
      expect(info.isLink, isFalse);
      expect(info.size, 3);
      expect(await downloadFileLength(file.path), 3);
      expect(await deleteFileIfExists(file.path), isTrue);
      expect(await deleteFileIfExists(file.path), isFalse);
      final missing = await inspectDownloadPath(file.path);
      expect(missing.exists, isFalse);
    });
  });
}
