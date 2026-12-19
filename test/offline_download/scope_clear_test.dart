import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_file_ops_io.dart';
import 'package:kniephos/services/download/download_identity.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

final List<Map<String, dynamic>> _evidence = <Map<String, dynamic>>[];
Map<String, dynamic> _envFacts = <String, dynamic>{};

void _record(String name, Map<String, dynamic> data) {
  _evidence.add({'scenario': name, ...data});
}

Map<String, dynamic> _outcomeJson(DownloadDeleteOutcome o) => {
  'allowed': o.allowed,
  'deleted': o.deleted,
  'reclaimedBytes': o.reclaimedBytes,
  'reason': o.reason.name,
  'message': o.message,
};

Map<String, dynamic> _decisionJson(DownloadDeleteDecision d) => {
  'allowed': d.allowed,
  'reason': d.reason.name,
  'message': d.message,
  'normalizedPath': d.normalizedPath,
};

DownloadRequestIdentity _identity(String member, String token) =>
    DownloadRequestIdentity(
      memberId: member,
      scopeKind: 'subscription',
      subscriptionId: 'sub1',
      workId: 'sourceA|vod1',
      episodeToken: token,
      versionId: 'v1',
      sourceKey: 'sourceA',
      vodId: 'vod1',
      provider: 'test',
    );

class _State {
  String currentMember = 'jia';
  bool allow = true;
  final Set<String> inUse = <String>{};
  final Set<String> shared = <String>{};
  final Completer<void> gate = Completer<void>();
}

class _Fx {
  _Fx({
    required this.root,
    required this.downloads,
    required this.store,
    required this.manager,
    required this.state,
    required this.server,
    required this.paths,
    required this.bytes,
  });

  final Directory root;
  final Directory downloads;
  final LocalStore store;
  final VideoDownloadManager manager;
  final _State state;
  final HttpServer? server;
  final Map<String, String> paths;
  final Map<String, List<int>> bytes;
  String? yiActiveId;

  String pathOf(String id) => paths[id]!;

  Map<String, dynamic> snapshot() {
    final records = <String, dynamic>{};
    for (final record in manager.records) {
      records[record.id] = {
        'status': record.status.name,
        'memberId': record.memberId,
        'ownership': record.ownership.wire,
        'resourceKind': record.resourceKind.name,
        'retained': record.retained,
        'filePath': record.filePath,
        'receivedBytes': record.receivedBytes,
        'verification': record.verification.name,
        'contentSha256': record.contentSha256,
      };
    }
    final files = <String, dynamic>{};
    for (final entry in paths.entries) {
      final file = File(entry.value);
      files[entry.key] = {
        'exists': file.existsSync(),
        'size': file.existsSync() ? file.lengthSync() : 0,
      };
    }
    final orphan = File(p.join(downloads.path, 'orphan_unregistered.mp4'));
    files['orphan'] = {
      'exists': orphan.existsSync(),
      'size': orphan.existsSync() ? orphan.lengthSync() : 0,
    };
    return {'records': records, 'files': files};
  }

  Future<void> dispose() async {
    if (!state.gate.isCompleted) state.gate.complete();
    manager.dispose();
    try {
      await LocalRelay.instance.stop();
    } catch (_) {}
    try {
      await server?.close(force: true);
    } catch (_) {}
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final sw = Stopwatch()..start();
  while (!predicate()) {
    if (sw.elapsed > timeout) {
      throw StateError('waitUntil timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

VideoDownloadRecord _completed({
  required String id,
  required String title,
  required String member,
  required String filePath,
  required String directory,
  required List<int> bytes,
  bool retained = false,
  bool verified = true,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
}) => VideoDownloadRecord(
  id: id,
  title: title,
  url: '',
  sourceUrl: '',
  status: VideoDownloadStatus.completed,
  verification: verified
      ? DownloadVerification.verified
      : DownloadVerification.unverified,
  contentSha256: verified ? sha256Hex(bytes) : '',
  verifiedBytes: verified ? bytes.length : 0,
  verifiedAt: verified ? 1 : 0,
  resourceKind: kind,
  memberId: member,
  ownership: DownloadOwnership.member,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: 'sourceA|vod1',
  episodeToken: 'S-E17',
  versionId: 'v1',
  sourceKey: 'sourceA',
  vodId: 'vod1',
  retained: retained,
  filePath: filePath,
  directory: directory,
  receivedBytes: bytes.length,
  totalBytes: bytes.length,
  persistSource: false,
  createdAt: 10,
  updatedAt: 10,
);

VideoDownloadRecord _paused({
  required String id,
  required String title,
  required String member,
  required String filePath,
  required String directory,
  required List<int> bytes,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
}) => VideoDownloadRecord(
  id: id,
  title: title,
  url: '',
  sourceUrl: '',
  status: VideoDownloadStatus.paused,
  pausedByUser: true,
  resourceKind: kind,
  memberId: member,
  ownership: DownloadOwnership.member,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: 'sourceA|vod1',
  episodeToken: 'S-E18',
  versionId: 'v1',
  sourceKey: 'sourceA',
  vodId: 'vod1',
  filePath: filePath,
  directory: directory,
  receivedBytes: bytes.length,
  totalBytes: bytes.length,
  persistSource: false,
  createdAt: 10,
  updatedAt: 10,
);

Future<_Fx> _build({bool withYiActiveTask = false}) async {
  SharedPreferences.setMockInitialValues({});
  final root = await Directory.systemTemp.createTemp('misa_scope_');
  final downloads = Directory(p.join(root.path, 'downloads'));
  await downloads.create(recursive: true);
  await LocalRelay.instance.stop();
  await LocalRelay.instance.start(
    fileRoot: root.path,
    driveTokens: () => {},
    rules: () => [],
    purifyEnabled: () => false,
    cacheDir: () => root.path,
    cacheEnabled: () => false,
  );
  final state = _State();
  final paths = <String, String>{};
  final bytes = <String, List<int>>{};
  Future<File> write(String id, String name, List<int> data) async {
    final file = File(p.join(downloads.path, name));
    await file.writeAsBytes(data);
    paths[id] = file.path;
    bytes[id] = data;
    return file;
  }

  final normal = await write(
    'jia-normal',
    'jia_normal.mp4',
    List<int>.generate(120, (i) => i % 251),
  );
  final retained = await write(
    'jia-retained',
    'jia_retained.mp4',
    List<int>.generate(130, (i) => (i + 1) % 251),
  );
  final paused = await write(
    'jia-paused',
    'jia_paused.mp4',
    List<int>.generate(140, (i) => (i + 2) % 251),
  );
  final playing = await write(
    'jia-playing',
    'jia_playing.mp4',
    List<int>.generate(150, (i) => (i + 3) % 251),
  );
  final shared = await write(
    'jia-shared-a',
    'jia_shared.mp4',
    List<int>.generate(160, (i) => (i + 4) % 251),
  );
  final yiDone = await write(
    'yi-done',
    'yi_done.mp4',
    List<int>.generate(170, (i) => (i + 5) % 251),
  );
  final legacy = await write(
    'legacy',
    'legacy_old.mp4',
    List<int>.generate(180, (i) => (i + 6) % 251),
  );
  final externalFile = File(p.join(root.path, 'external_original.mp4'));
  await externalFile.writeAsBytes(
    List<int>.generate(190, (i) => (i + 7) % 251),
  );
  paths['jia-external'] = externalFile.path;
  bytes['jia-external'] = List<int>.generate(190, (i) => (i + 7) % 251);
  final orphan = File(p.join(downloads.path, 'orphan_unregistered.mp4'));
  await orphan.writeAsBytes(List<int>.generate(200, (i) => (i + 8) % 251));

  final records = <VideoDownloadRecord>[
    _completed(
      id: 'jia-normal',
      title: '甲-普通',
      member: 'jia',
      filePath: normal.path,
      directory: downloads.path,
      bytes: bytes['jia-normal']!,
    ),
    _completed(
      id: 'jia-retained',
      title: '甲-保留',
      member: 'jia',
      filePath: retained.path,
      directory: downloads.path,
      bytes: bytes['jia-retained']!,
      retained: true,
    ),
    _paused(
      id: 'jia-paused',
      title: '甲-暂停',
      member: 'jia',
      filePath: paused.path,
      directory: downloads.path,
      bytes: bytes['jia-paused']!,
    ),
    _completed(
      id: 'jia-playing',
      title: '甲-在播',
      member: 'jia',
      filePath: playing.path,
      directory: downloads.path,
      bytes: bytes['jia-playing']!,
    ),
    _completed(
      id: 'jia-shared-a',
      title: '甲-共享A',
      member: 'jia',
      filePath: shared.path,
      directory: downloads.path,
      bytes: bytes['jia-shared-a']!,
    ),
    _completed(
      id: 'jia-shared-b',
      title: '甲-共享B',
      member: 'jia',
      filePath: shared.path,
      directory: downloads.path,
      bytes: bytes['jia-shared-a']!,
    ),
    _completed(
      id: 'jia-external',
      title: '甲-外部原片',
      member: 'jia',
      filePath: externalFile.path,
      directory: downloads.path,
      bytes: bytes['jia-external']!,
      kind: DownloadResourceKind.externalOriginal,
    ),
    _completed(
      id: 'yi-done',
      title: '乙-已完成',
      member: 'yi',
      filePath: yiDone.path,
      directory: downloads.path,
      bytes: bytes['yi-done']!,
    ),
    VideoDownloadRecord(
      id: 'legacy',
      title: '未归属旧任务',
      url: 'https://a.example.com/old.mp4',
      sourceUrl: 'https://a.example.com/old.mp4',
      status: VideoDownloadStatus.paused,
      ownership: DownloadOwnership.legacyUnowned,
      resourceKind: DownloadResourceKind.legacyUnknown,
      filePath: legacy.path,
      directory: downloads.path,
      receivedBytes: bytes['legacy']!.length,
      totalBytes: bytes['legacy']!.length,
      createdAt: 5,
      updatedAt: 5,
    ),
  ];
  final store = await LocalStore.create();
  await store.saveVideoDownloadRecords(records);

  HttpServer? server;
  if (withYiActiveTask) {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      try {
        req.response.contentLength = 500;
        req.response.add(List<int>.filled(20, 7));
        await req.response.flush();
        await state.gate.future;
        req.response.add(List<int>.filled(480, 8));
        await req.response.close();
      } catch (_) {}
    });
  }

  final manager = VideoDownloadManager(
    store,
    currentMemberIdProvider: () => state.currentMember,
    allowsDownloadOperationProvider: (_) => state.allow,
    inUsePathsProvider: () => Set<String>.from(state.inUse),
    sharedPathsProvider: () => Set<String>.from(state.shared),
    managedRootsProvider: () => [downloads.path],
    maxConcurrent: 2,
  );
  manager.loadIfNeeded();
  state.inUse.add(playing.path);

  String? yiActiveId;
  if (withYiActiveTask) {
    state.currentMember = 'yi';
    manager.start(
      title: '乙-下载中',
      url: 'http://127.0.0.1:${server!.port}/yi.mp4',
      identity: _identity('yi', 'S-E2'),
    );
    await _waitUntil(() {
      final list = manager.records.where((r) => r.title == '乙-下载中');
      if (list.isEmpty) return false;
      final record = list.first;
      return record.status == VideoDownloadStatus.downloading &&
          (File('${record.filePath}.part').existsSync() ||
              File(record.filePath).existsSync());
    });
    yiActiveId = manager.records.firstWhere((r) => r.title == '乙-下载中').id;
    state.currentMember = 'jia';
  }
  final fx = _Fx(
    root: root,
    downloads: downloads,
    store: store,
    manager: manager,
    state: state,
    server: server,
    paths: paths,
    bytes: bytes,
  );
  fx.yiActiveId = yiActiveId;
  return fx;
}

void main() {
  tearDownAll(() async {
    final dir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final out = Directory(dir);
    await out.create(recursive: true);
    final payload = <String, dynamic>{
      'scenarioSet': 'B0 scope clear / retention / orphan guard',
      'environment': _envFacts,
      'scenarios': _evidence,
      'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    await File('${out.path}/scope-clear-evidence.json')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
  });

  test('B0 反例：按成员显示却全局清除（甲仅清自己的可删副本，乙/保留/在播/共享/未归属/原片不受影响）', () async {
    final fx = await _build(withYiActiveTask: true);
    addTearDown(fx.dispose);
    final before = fx.snapshot();
    final yiActiveBefore = fx.manager.byId(fx.yiActiveId!);
    expect(yiActiveBefore, isNotNull);
    final yiActiveReceived = yiActiveBefore!.receivedBytes;
    final yiActiveStatus = yiActiveBefore.status;

    final plan = await fx.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    expect(plan.rejected, isFalse);
    expect(plan.actionableCount, 2);
    expect(plan.estimatedBytes, 120 + 140);
    expect(plan.otherMemberCount, 2);
    expect(plan.unownedCount, 1);
    expect(
      plan.skipSummary[DownloadDeleteBlockReason.protectedRetained.name],
      1,
    );
    expect(plan.skipSummary[DownloadDeleteBlockReason.inUse.name], 1);
    expect(plan.skipSummary[DownloadDeleteBlockReason.sharedReference.name], 2);
    expect(
      plan.skipSummary[DownloadDeleteBlockReason.externalOriginal.name],
      1,
    );
    expect(plan.actionableItems.map((i) => i.recordId).toSet(), {
      'jia-normal',
      'jia-paused',
    });
    expect(plan.skipSummaryText, contains('保留项 1 个'));
    expect(plan.skipSummaryText, contains('正在播放/占用 1 个'));
    expect(plan.skipSummaryText, contains('共享引用 2 个'));
    expect(plan.skipSummaryText, contains('外部原片 1 个'));
    expect(plan.skipSummaryText, contains('未归属旧任务 1 个'));
    expect(plan.skipSummaryText, contains('其他档案 2 个'));

    final result = await fx.manager.executeScopeClear(
      plan,
      actingMemberId: 'jia',
    );
    expect(result.rejected, isFalse);
    expect(result.deletedFiles, 2);
    expect(result.removedRecords, 2);
    expect(result.reclaimedBytes, 120 + 140);
    expect(result.failed, isEmpty);
    expect(File(fx.pathOf('jia-normal')).existsSync(), isFalse);
    expect(File(fx.pathOf('jia-paused')).existsSync(), isFalse);
    // 保留项记录与文件、保护字段不变。
    final retained = fx.manager.byId('jia-retained')!;
    expect(retained.retained, isTrue);
    expect(retained.ownership, DownloadOwnership.member);
    expect(File(fx.pathOf('jia-retained')).existsSync(), isTrue);
    // 在播、共享、外部原片、未归属旧任务、乙的任务与文件都不受影响。
    const preserved = {
      'jia-playing': 'jia-playing',
      'jia-shared-a': 'jia-shared-a',
      'jia-shared-b': 'jia-shared-a',
      'jia-external': 'jia-external',
      'yi-done': 'yi-done',
      'legacy': 'legacy',
    };
    for (final entry in preserved.entries) {
      expect(fx.manager.byId(entry.key), isNotNull, reason: entry.key);
      expect(
        File(fx.pathOf(entry.value)).existsSync(),
        isTrue,
        reason: entry.key,
      );
    }
    expect(
      File(p.join(fx.downloads.path, 'orphan_unregistered.mp4')).existsSync(),
      isTrue,
    );
    final yiActiveAfter = fx.manager.byId(fx.yiActiveId!);
    expect(yiActiveAfter, isNotNull);
    expect(yiActiveAfter!.status, yiActiveStatus);
    expect(yiActiveAfter.receivedBytes, yiActiveReceived);
    expect(
      File('${yiActiveAfter.filePath}.part').existsSync() ||
          File(yiActiveAfter.filePath).existsSync(),
      isTrue,
    );
    // 记录持久化后重启仍一致（乙/保留/未归属仍在，甲可删记录已移除）。
    final reloaded = VideoDownloadManager(
      fx.store,
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
      managedRootsProvider: () => [fx.downloads.path],
    )..loadIfNeeded();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(reloaded.byId('jia-normal'), isNull);
    expect(reloaded.byId('jia-paused'), isNull);
    expect(reloaded.byId('jia-retained')?.retained, isTrue);
    expect(reloaded.byId('jia-playing'), isNotNull);
    expect(reloaded.byId('yi-done'), isNotNull);
    expect(reloaded.byId(fx.yiActiveId!), isNotNull);
    expect(reloaded.byId('legacy'), isNotNull);
    reloaded.dispose();

    _record('scope-clear-delete-files', {
      'before': before,
      'plan': plan.toJson(),
      'result': result.toJson(),
      'after': fx.snapshot(),
      'yiActivePreserved': {
        'id': fx.yiActiveId,
        'statusBefore': yiActiveStatus.name,
        'statusAfter': yiActiveAfter.status.name,
        'receivedBefore': yiActiveReceived,
        'receivedAfter': yiActiveAfter.receivedBytes,
      },
    });
  });

  test('B0 反例：清除本档案记录不删文件，曾登记文件转为受保护路径', () async {
    final fx = await _build();
    addTearDown(fx.dispose);
    final before = fx.snapshot();
    final plan = await fx.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: false,
      actingMemberId: 'jia',
    );
    expect(plan.actionableCount, 2);
    expect(plan.estimatedBytes, 0);
    expect(
      plan.skipSummary[DownloadDeleteBlockReason.protectedRetained.name],
      1,
    );
    expect(plan.skipSummary[DownloadDeleteBlockReason.inUse.name], 1);
    expect(plan.skipSummary[DownloadDeleteBlockReason.sharedReference.name], 2);
    final result = await fx.manager.executeScopeClear(
      plan,
      actingMemberId: 'jia',
    );
    expect(result.removedRecords, 2);
    expect(result.deletedFiles, 0);
    expect(result.reclaimedBytes, 0);
    for (final id in fx.paths.keys) {
      expect(File(fx.pathOf(id)).existsSync(), isTrue, reason: id);
    }
    expect(fx.manager.byId('jia-normal'), isNull);
    expect(fx.manager.byId('jia-paused'), isNull);
    expect(fx.manager.byId('jia-retained'), isNotNull);
    expect(fx.manager.byId('jia-playing'), isNotNull);
    expect(fx.manager.byId('yi-done'), isNotNull);
    expect(fx.manager.byId('legacy'), isNotNull);

    // 清除记录后的文件不能因“撤销记录”变成可随手删除的孤立文件。
    final orphanAttempt = await fx.manager.deleteOrphanFile(
      fx.pathOf('jia-normal'),
      actingMemberId: 'jia',
    );
    expect(orphanAttempt.deleted, isFalse);
    expect(orphanAttempt.reason, DownloadDeleteBlockReason.protectedPath);
    expect(File(fx.pathOf('jia-normal')).existsSync(), isTrue);

    // 重启后 tombstone 仍生效。
    final reloaded = VideoDownloadManager(
      fx.store,
      currentMemberIdProvider: () => 'jia',
      allowsDownloadOperationProvider: (_) => true,
      managedRootsProvider: () => [fx.downloads.path],
    )..loadIfNeeded();
    final afterRestart = await reloaded.deleteOrphanFile(
      fx.pathOf('jia-normal'),
      actingMemberId: 'jia',
    );
    expect(afterRestart.deleted, isFalse);
    expect(afterRestart.reason, DownloadDeleteBlockReason.protectedPath);
    reloaded.dispose();

    // 其他受保护/引用/未归属路径同样拒绝。
    final referenced = await fx.manager.deleteOrphanFile(
      fx.pathOf('jia-shared-a'),
      actingMemberId: 'jia',
    );
    expect(referenced.deleted, isFalse);
    expect(referenced.reason, DownloadDeleteBlockReason.sharedReference);
    final unowned = await fx.manager.deleteOrphanFile(
      fx.pathOf('legacy'),
      actingMemberId: 'jia',
    );
    expect(unowned.deleted, isFalse);
    expect(unowned.reason, DownloadDeleteBlockReason.unowned);
    final outside = await fx.manager.deleteOrphanFile(
      fx.pathOf('jia-external'),
      actingMemberId: 'jia',
    );
    expect(outside.deleted, isFalse);
    expect(outside.reason, DownloadDeleteBlockReason.outsideManagedRoot);
    // 真正未登记文件可由成人删除并计实际回收字节。
    final orphanPath = p.join(fx.downloads.path, 'orphan_unregistered.mp4');
    final orphanOutcome = await fx.manager.deleteOrphanFile(
      orphanPath,
      actingMemberId: 'jia',
    );
    expect(orphanOutcome.deleted, isTrue);
    expect(orphanOutcome.reclaimedBytes, 200);
    expect(File(orphanPath).existsSync(), isFalse);

    _record('scope-clear-records-and-orphan', {
      'before': before,
      'plan': plan.toJson(),
      'result': result.toJson(),
      'protectedAfterClear': _outcomeJson(orphanAttempt),
      'referenced': _outcomeJson(referenced),
      'unowned': _outcomeJson(unowned),
      'outsideRoot': _outcomeJson(outside),
      'unregisteredOrphan': _outcomeJson(orphanOutcome),
      'after': fx.snapshot(),
    });
  });

  test('B0 保留项保护：各入口拒绝批量/单独删除，解除保留后才能清理', () async {
    final fx = await _build();
    addTearDown(fx.dispose);
    final path = fx.pathOf('jia-retained');
    final removeOutcome = await fx.manager.removeWithResult(
      'jia-retained',
      deleteFile: false,
      actingMemberId: 'jia',
    );
    expect(removeOutcome.allowed, isFalse);
    expect(removeOutcome.reason, DownloadDeleteBlockReason.protectedRetained);
    final deleteOutcome = await fx.manager.deleteManagedCopy(
      'jia-retained',
      actingMemberId: 'jia',
    );
    expect(deleteOutcome.allowed, isFalse);
    expect(deleteOutcome.reason, DownloadDeleteBlockReason.protectedRetained);
    final orphanOutcome = await fx.manager.deleteOrphanFile(
      path,
      actingMemberId: 'jia',
    );
    expect(orphanOutcome.deleted, isFalse);
    expect(orphanOutcome.reason, DownloadDeleteBlockReason.protectedRetained);
    expect(fx.manager.byId('jia-retained')?.retained, isTrue);
    expect(File(path).existsSync(), isTrue);

    expect(fx.manager.setRetained('jia-retained', false), isTrue);
    final plan = await fx.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    expect(
      plan.actionableItems.map((i) => i.recordId),
      contains('jia-retained'),
    );
    final result = await fx.manager.executeScopeClear(
      plan,
      actingMemberId: 'jia',
    );
    expect(result.deletedFiles, 3);
    expect(result.reclaimedBytes, 120 + 130 + 140);
    expect(File(path).existsSync(), isFalse);
    expect(fx.manager.byId('jia-retained'), isNull);

    _record('retained-protection', {
      'removeTask': _outcomeJson(removeOutcome),
      'deleteManagedCopy': _outcomeJson(deleteOutcome),
      'afterUnretainPlan': plan.toJson(),
      'afterUnretainResult': result.toJson(),
    });
  });

  test('B0 确认后切档/撤权：执行时重新校验并拒绝失效请求', () async {
    // 切档
    final fx1 = await _build();
    addTearDown(fx1.dispose);
    final before1 = fx1.snapshot();
    final plan1 = await fx1.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    fx1.state.currentMember = 'yi';
    final result1 = await fx1.manager.executeScopeClear(
      plan1,
      actingMemberId: 'jia',
    );
    expect(result1.rejected, isTrue);
    expect(result1.rejectReason, DownloadDeleteBlockReason.memberChanged);
    expect(result1.reclaimedBytes, 0);
    expect(File(fx1.pathOf('jia-normal')).existsSync(), isTrue);
    expect(fx1.manager.byId('jia-normal'), isNotNull);

    // 撤权
    final fx2 = await _build();
    addTearDown(fx2.dispose);
    final plan2 = await fx2.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    fx2.state.allow = false;
    final result2 = await fx2.manager.executeScopeClear(
      plan2,
      actingMemberId: 'jia',
    );
    expect(result2.rejected, isTrue);
    expect(result2.rejectReason, DownloadDeleteBlockReason.permissionDenied);
    expect(result2.reclaimedBytes, 0);
    expect(File(fx2.pathOf('jia-normal')).existsSync(), isTrue);
    expect(fx2.manager.byId('jia-normal'), isNotNull);

    // 预览阶段即拒绝（儿童/非当前成员不能预览他人）。
    fx2.state.allow = true;
    final wrongMemberPlan = await fx2.manager.previewScopeClear(
      memberId: 'yi',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    expect(wrongMemberPlan.rejected, isTrue);
    final childPlan = await fx2.manager.previewScopeClear(
      memberId: 'jia',
      isChild: true,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    expect(childPlan.rejected, isFalse);
    expect(
      childPlan.actionableItems.every((i) => i.recordId.startsWith('jia-')),
      isTrue,
    );

    _record('scope-clear-revalidation-switch-revoke', {
      'memberSwitched': {
        'plan': plan1.toJson(),
        'result': result1.toJson(),
        'unchanged': before1,
      },
      'permissionRevoked': {'plan': plan2.toJson(), 'result': result2.toJson()},
      'wrongMemberPreview': wrongMemberPlan.toJson(),
      'childPreview': childPlan.toJson(),
    });
  });

  test('B0 确认后文件被替换或变为占用：执行时跳过并保留可重试记录', () async {
    // 文件被替换（同长度不同内容）
    final fx1 = await _build();
    addTearDown(fx1.dispose);
    final plan1 = await fx1.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    final normalPath = fx1.pathOf('jia-normal');
    final tampered = List<int>.filled(120, 99);
    await File(normalPath).writeAsBytes(tampered);
    final result1 = await fx1.manager.executeScopeClear(
      plan1,
      actingMemberId: 'jia',
    );
    final normalOutcome = result1.outcomes.firstWhere(
      (o) => o.recordId == 'jia-normal',
    );
    expect(normalOutcome.skipped, isTrue);
    expect(normalOutcome.reason, DownloadDeleteBlockReason.fileChanged);
    expect(result1.reclaimedBytes, 140);
    expect(File(normalPath).existsSync(), isTrue);
    expect(fx1.manager.byId('jia-normal'), isNotNull);
    expect(File(fx1.pathOf('jia-paused')).existsSync(), isFalse);

    // 确认后变为占用/在播
    final fx2 = await _build();
    addTearDown(fx2.dispose);
    final plan2 = await fx2.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    fx2.state.inUse.add(fx2.pathOf('jia-normal'));
    final result2 = await fx2.manager.executeScopeClear(
      plan2,
      actingMemberId: 'jia',
    );
    final inUseOutcome = result2.outcomes.firstWhere(
      (o) => o.recordId == 'jia-normal',
    );
    expect(inUseOutcome.skipped, isTrue);
    expect(inUseOutcome.reason, DownloadDeleteBlockReason.inUse);
    expect(result2.reclaimedBytes, 140);
    expect(File(fx2.pathOf('jia-normal')).existsSync(), isTrue);
    expect(fx2.manager.byId('jia-normal'), isNotNull);

    _record('scope-clear-revalidation-file', {
      'replaced': {'plan': plan1.toJson(), 'result': result1.toJson()},
      'inUse': {'plan': plan2.toJson(), 'result': result2.toJson()},
    });
  });

  test('B0 正在写入的任务：先安全停止并等待回调，不删完又写回', () async {
    final fx = await _build();
    addTearDown(fx.dispose);
    fx.state.currentMember = 'jia';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final gate = Completer<void>();
    addTearDown(() async {
      if (!gate.isCompleted) gate.complete();
      try {
        await server.close(force: true);
      } catch (_) {}
    });
    server.listen((req) async {
      try {
        req.response.contentLength = 400;
        req.response.add(List<int>.filled(16, 3));
        await req.response.flush();
        await gate.future;
        req.response.add(List<int>.filled(384, 4));
        await req.response.close();
      } catch (_) {}
    });
    fx.manager.start(
      title: '甲-正在写入',
      url: 'http://127.0.0.1:${server.port}/writing.mp4',
      identity: _identity('jia', 'S-E20'),
    );
    await _waitUntil(() {
      final list = fx.manager.records.where((r) => r.title == '甲-正在写入');
      if (list.isEmpty) return false;
      final r = list.first;
      return r.status == VideoDownloadStatus.downloading &&
          File('${r.filePath}.part').existsSync();
    });
    final active = fx.manager.records.firstWhere((r) => r.title == '甲-正在写入');
    final activePath = active.filePath;
    final plan = await fx.manager.previewScopeClear(
      memberId: 'jia',
      isChild: false,
      deleteFiles: true,
      actingMemberId: 'jia',
    );
    final planItem = plan.items.firstWhere((i) => i.recordId == active.id);
    expect(planItem.actionable, isTrue);
    expect(planItem.activeTask, isTrue);
    expect(plan.estimatedBytes, 120 + 140 + planItem.estimatedBytes);
    final result = await fx.manager.executeScopeClear(
      plan,
      actingMemberId: 'jia',
    );
    final outcome = result.outcomes.firstWhere((o) => o.recordId == active.id);
    expect(outcome.removedRecord, isTrue);
    expect(fx.manager.byId(active.id), isNull);
    expect(File(activePath).existsSync(), isFalse);
    expect(File('$activePath.part').existsSync(), isFalse);
    // 放行服务端剩余写入后，取消后的任务不会把文件写回。
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(File(activePath).existsSync(), isFalse);
    expect(File('$activePath.part').existsSync(), isFalse);
    expect(result.reclaimedBytes, 120 + 140 + planItem.estimatedBytes);

    _record('scope-clear-active-writer', {
      'plan': plan.toJson(),
      'result': result.toJson(),
      'activePath': activePath,
      'reclaimedBytes': result.reclaimedBytes,
      'fileRewrittenAfterStop': File(activePath).existsSync(),
    });
  });

  test('B0 孤立文件守卫：拒绝链接/目录/越界/同名前缀，链接与联接用模拟反例', () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('misa_orphan_guard_');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    });
    final downloads = Directory(p.join(root.path, 'downloads'));
    await downloads.create(recursive: true);
    final sibling = Directory(p.join(root.path, 'downloads_other'));
    await sibling.create(recursive: true);
    final siblingFile = File(p.join(sibling.path, 'x.mp4'));
    await siblingFile.writeAsBytes([1, 2, 3]);
    final inside = File(p.join(downloads.path, 'inside.mp4'));
    await inside.writeAsBytes([4, 5, 6]);
    final subdir = Directory(p.join(downloads.path, 'subdir'));
    await subdir.create(recursive: true);
    final traversal = File(p.join(root.path, 'outside.mp4'));
    await traversal.writeAsBytes([7, 8, 9]);
    final guard = DownloadStorageGuard(
      managedRootsProvider: () => [downloads.path],
    );

    // 同名前缀目录不在受控目录内。
    final siblingDecision = await guard.checkOrphan(
      path: siblingFile.path,
      allRecords: const [],
    );
    expect(siblingDecision.allowed, isFalse);
    expect(
      siblingDecision.reason,
      DownloadDeleteBlockReason.outsideManagedRoot,
    );
    // 目录本身拒绝。
    final dirDecision = await guard.checkOrphan(
      path: subdir.path,
      allRecords: const [],
    );
    expect(dirDecision.allowed, isFalse);
    expect(dirDecision.reason, DownloadDeleteBlockReason.notAFile);
    // `..` 越界路径规范化后拒绝。
    final traversalDecision = await guard.checkOrphan(
      path:
          '${downloads.path}${Platform.pathSeparator}..${Platform.pathSeparator}outside.mp4',
      allRecords: const [],
    );
    expect(traversalDecision.allowed, isFalse);
    expect(
      traversalDecision.reason,
      DownloadDeleteBlockReason.outsideManagedRoot,
    );
    expect(File(traversal.path).existsSync(), isTrue);
    expect(siblingFile.existsSync(), isTrue);

    // 模拟符号链接/目录联接（真实创建链接可能受平台权限限制，见证据环境说明）。
    final linkSnapshot = DownloadPathSnapshot(
      normalizedPath: normalizeDownloadPath(inside.path),
      exists: true,
      isLink: true,
      realPath: traversal.path,
      size: 3,
      modifiedMs: 1,
    );
    final linkDecision = evaluateOrphanDeleteDecision(
      path: inside.path,
      allRecords: const [],
      managedRoots: [downloads.path],
      inUsePaths: const {},
      sharedPaths: const {},
      protectedPaths: const {},
      snapshot: linkSnapshot,
    );
    expect(linkDecision.allowed, isFalse);
    expect(linkDecision.reason, DownloadDeleteBlockReason.symlinkOrJunction);

    final junctionSnapshot = DownloadPathSnapshot(
      normalizedPath: normalizeDownloadPath(inside.path),
      exists: true,
      isLink: false,
      realPath: traversal.path,
      size: 3,
      modifiedMs: 1,
    );
    final junctionDecision = evaluateOrphanDeleteDecision(
      path: inside.path,
      allRecords: const [],
      managedRoots: [downloads.path],
      inUsePaths: const {},
      sharedPaths: const {},
      protectedPaths: const {},
      snapshot: junctionSnapshot,
    );
    expect(junctionDecision.allowed, isFalse);
    expect(
      junctionDecision.reason,
      DownloadDeleteBlockReason.symlinkOrJunction,
    );

    // 守卫注入模拟 inspect：即使真实文件存在，被识别为链接时拒绝删除。
    final simulatedGuard = DownloadStorageGuard(
      managedRootsProvider: () => [downloads.path],
      inspect: (path) async {
        final normalized = normalizeDownloadPath(path);
        if (normalized.toLowerCase() ==
            normalizeDownloadPath(inside.path).toLowerCase()) {
          return DownloadFsInfo(
            path: normalized,
            exists: true,
            isDirectory: false,
            size: 3,
            modifiedMs: 1,
            isLink: true,
            realPath: traversal.path,
          );
        }
        return inspectDownloadPath(path);
      },
    );
    final simulatedOutcome = await simulatedGuard.deleteOrphanFile(
      path: inside.path,
      allRecords: const [],
    );
    expect(simulatedOutcome.deleted, isFalse);
    expect(
      simulatedOutcome.reason,
      DownloadDeleteBlockReason.symlinkOrJunction,
    );
    expect(inside.existsSync(), isTrue);

    // 记录引用的原片/共享路径不按孤立文件删除。
    final recordRef = VideoDownloadRecord(
      id: 'r-ext',
      title: '原片',
      url: '',
      sourceUrl: '',
      resourceKind: DownloadResourceKind.externalOriginal,
      ownership: DownloadOwnership.member,
      memberId: 'jia',
      filePath: inside.path,
    );
    final refDecision = evaluateOrphanDeleteDecision(
      path: inside.path,
      allRecords: [recordRef],
      managedRoots: [downloads.path],
      inUsePaths: const {},
      sharedPaths: const {},
      protectedPaths: const {},
      snapshot: DownloadPathSnapshot(
        normalizedPath: normalizeDownloadPath(inside.path),
        exists: true,
        size: 3,
        modifiedMs: 1,
      ),
    );
    expect(refDecision.allowed, isFalse);
    expect(refDecision.reason, DownloadDeleteBlockReason.externalOriginal);

    _envFacts['realSymlinkOrJunctionCreated'] = false;
    _envFacts['linkSimulation'] =
        'Windows 测试环境不依赖创建真实符号链接/联接权限，使用注入 inspect 的模拟反例验证拒绝逻辑；真实链接环境未验证。';
    _record('orphan-guard-boundaries', {
      'siblingPrefix': _decisionJson(siblingDecision),
      'directory': _decisionJson(dirDecision),
      'traversal': _decisionJson(traversalDecision),
      'simulatedLink': _decisionJson(linkDecision),
      'simulatedJunction': _decisionJson(junctionDecision),
      'simulatedGuardOutcome': _outcomeJson(simulatedOutcome),
      'referencedExternalOriginal': _decisionJson(refDecision),
    });
  });
}
