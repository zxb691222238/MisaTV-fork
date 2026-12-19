import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_identity.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

DownloadRequestIdentity _identity({
  String member = 'm1',
  String work = 'sourceA|vod1',
  String token = 'S-E17',
  String? version,
  String subscription = 'sub1',
}) => DownloadRequestIdentity(
  memberId: member,
  scopeKind: 'subscription',
  subscriptionId: subscription,
  workId: work,
  episodeToken: token,
  versionId: version,
  sourceKey: 'sourceA',
  vodId: 'vod1',
);

VideoDownloadRecord _record({
  String id = 'r1',
  String? memberId = 'm1',
  DownloadOwnership ownership = DownloadOwnership.member,
  String workId = 'sourceA|vod1',
  String episodeToken = 'S-E17',
  String filePath = '',
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
  VideoDownloadStatus status = VideoDownloadStatus.paused,
  bool persistSource = true,
  String url = 'https://a.example.com/x.mp4',
  bool retained = false,
}) => VideoDownloadRecord(
  id: id,
  title: '测试视频 $id',
  url: url,
  sourceUrl: url,
  memberId: memberId ?? '',
  ownership: ownership,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: workId,
  episodeToken: episodeToken,
  resourceKind: kind,
  status: status,
  filePath: filePath,
  persistSource: persistSource,
  retained: retained,
  createdAt: 1,
  updatedAt: 1,
);

Future<LocalStore> _store() async {
  SharedPreferences.setMockInitialValues({});
  return LocalStore.create();
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  late Directory root;
  late Directory outside;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('misa_mgr_root_');
    outside = await Directory.systemTemp.createTemp('misa_mgr_out_');
    await LocalRelay.instance.stop();
    await LocalRelay.instance.start(
      fileRoot: root.path,
      driveTokens: () => {},
      rules: () => [],
      purifyEnabled: () => false,
      cacheDir: () => root.path,
      cacheEnabled: () => false,
    );
  });

  tearDown(() async {
    await LocalRelay.instance.stop();
    try {
      await root.delete(recursive: true);
    } catch (_) {}
    try {
      await outside.delete(recursive: true);
    } catch (_) {}
  });

  test('批量入队按身份去重并限制并发，重启后全部可恢复完成', () async {
    final store = await _store();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var active = 0;
    var maxActive = 0;
    final payload = List<int>.generate(64, (i) => i);
    server.listen((req) async {
      active++;
      if (active > maxActive) maxActive = active;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      req.response.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
      active--;
    });
    final base = 'http://127.0.0.1:${server.port}';
    final manager = VideoDownloadManager(store, maxConcurrent: 2);
    final result = manager.enqueueBatch([
      DownloadBatchItem(
        title: '第17集',
        url: '$base/17.mp4',
        identity: _identity(),
      ),
      DownloadBatchItem(
        title: '第17集 重复',
        url: '$base/17-dup.mp4',
        identity: _identity(),
      ),
      DownloadBatchItem(
        title: '第17集 另一成员',
        url: '$base/17-m2.mp4',
        identity: _identity(member: 'm2'),
      ),
      DownloadBatchItem(
        title: '第18集',
        url: '$base/18.mp4',
        identity: _identity(token: 'S-E18'),
      ),
      DownloadBatchItem(
        title: '第17集 另一版本',
        url: '$base/17-v2.mp4',
        identity: _identity(version: 'v2'),
      ),
    ]);
    expect(result.items.length, 5);
    expect(result.added, 4);
    expect(result.duplicates, 1);
    expect(result.failed, 0);
    expect(result.items[1].duplicate, isTrue);
    expect(result.items[1].record!.id, result.items[0].record!.id);
    final records = manager.records;
    expect(records.length, 4);
    expect(
      records.where((r) => r.status == VideoDownloadStatus.queued).length,
      inInclusiveRange(2, 3),
    );
    expect(
      records.where((r) => r.status == VideoDownloadStatus.downloading).length,
      inInclusiveRange(1, 2),
    );
    for (final record in records) {
      expect(record.memberId.isNotEmpty, isTrue);
      expect(record.ownership, DownloadOwnership.member);
      expect(record.resourceKind, DownloadResourceKind.offlineCopy);
      expect(record.persistSource, isFalse);
    }
    await _waitUntil(
      () => manager.records.every(
        (r) => r.status == VideoDownloadStatus.completed,
      ),
      timeout: const Duration(seconds: 10),
    );
    expect(maxActive, lessThanOrEqualTo(2));
    for (final record in manager.records) {
      expect(record.status, VideoDownloadStatus.completed);
      expect(record.verification, DownloadVerification.verified);
      expect(record.contentSha256, sha256Hex(payload));
      expect(await File(record.filePath).exists(), isTrue);
    }
    // 不落临时地址与请求头；重启后仍可按身份读回。
    final json = manager.records.first.toJson();
    expect(json.containsKey('url'), isFalse);
    expect(json.containsKey('headers'), isFalse);
    manager.dispose();

    final reloaded = VideoDownloadManager(store)..loadIfNeeded();
    expect(reloaded.records.length, 4);
    expect(
      reloaded.records.every((r) => r.status == VideoDownloadStatus.completed),
      isTrue,
    );
    expect(reloaded.records.every((r) => r.workId.isNotEmpty), isTrue);
    reloaded.dispose();
  });

  test('手动暂停后重启保持暂停，不自动恢复', () async {
    final store = await _store();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final gate = Completer<void>();
    var requests = 0;
    server.listen((req) async {
      requests++;
      await gate.future;
      try {
        req.response.contentLength = 4;
        req.response.add([1, 2, 3, 4]);
        await req.response.close();
      } catch (_) {}
    });
    final base = 'http://127.0.0.1:${server.port}';
    final manager = VideoDownloadManager(store, maxConcurrent: 1);
    final task = manager.start(
      title: '暂停测试',
      url: '$base/slow.mp4',
      identity: _identity(),
    );
    final id = manager.records.single.id;
    await _waitUntil(() => requests == 1);
    manager.pause(id);
    await _waitUntil(
      () => manager.records.single.status == VideoDownloadStatus.paused,
    );
    expect(manager.records.single.pausedByUser, isTrue);
    expect(task.progress.value.paused, isTrue);
    manager.dispose();
    gate.complete();

    final restarted = VideoDownloadManager(store)..loadIfNeeded();
    final record = restarted.records.single;
    expect(record.status, VideoDownloadStatus.paused);
    expect(record.pausedByUser, isTrue);
    expect(restarted.hasActive, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(requests, 1);
    restarted.dispose();
  });

  test('上次未完成的 downloading / queued 记录恢复为暂停并标记中断', () async {
    final store = await _store();
    await store.saveVideoDownloadRecords([
      _record(id: 'd1', status: VideoDownloadStatus.downloading),
      _record(
        id: 'q1',
        status: VideoDownloadStatus.queued,
        episodeToken: 'S-E18',
        workId: 'sourceA|vod2',
      ),
    ]);
    final manager = VideoDownloadManager(store)..loadIfNeeded();
    final d1 = manager.byId('d1')!;
    final q1 = manager.byId('q1')!;
    expect(d1.status, VideoDownloadStatus.paused);
    expect(d1.interrupted, isTrue);
    expect(d1.stage, contains('上次未完成'));
    expect(q1.status, VideoDownloadStatus.paused);
    expect(q1.interrupted, isTrue);
    expect(manager.hasActive, isFalse);
    manager.dispose();
  });

  test('续传经来源刷新适配器按原来源解析，不落盘临时地址', () async {
    final store = await _store();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final payload = List<int>.generate(80, (i) => 255 - i);
    String? seenHeader;
    server.listen((req) async {
      seenHeader = req.headers.value('x-refreshed');
      req.response.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    await store.saveVideoDownloadRecords([
      VideoDownloadRecord(
        id: 'r-refresh',
        title: '第17集',
        url: '',
        sourceUrl: '',
        provider: 'quark',
        status: VideoDownloadStatus.paused,
        createdAt: 1,
        updatedAt: 1,
        ownership: DownloadOwnership.member,
        memberId: 'm1',
        scopeKind: 'subscription',
        subscriptionId: 'sub1',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        sourceKey: 'sourceA',
        vodId: 'vod1',
        resourceKind: DownloadResourceKind.offlineCopy,
        persistSource: false,
      ),
    ]);
    OfflineSourceRefreshRequest? captured;
    final manager = VideoDownloadManager(
      store,
      sourceRefresh: (request) async {
        captured = request;
        return OfflineSourceRefreshResult(
          url: '$base/refreshed.mp4',
          headers: const {'X-Refreshed': 'yes'},
          provider: 'quark',
          workId: 'sourceA|vod1',
          episodeToken: 'S-E17',
        );
      },
    )..loadIfNeeded();
    await manager.resume('r-refresh');
    await _waitUntil(
      () => manager.byId('r-refresh')!.status == VideoDownloadStatus.completed,
    );
    expect(captured, isNotNull);
    expect(captured!.memberId, 'm1');
    expect(captured!.scopeKind, 'subscription');
    expect(captured!.subscriptionId, 'sub1');
    expect(captured!.workId, 'sourceA|vod1');
    expect(captured!.episodeToken, 'S-E17');
    expect(captured!.provider, 'quark');
    expect(captured!.reason, 'resume');
    expect(captured!.sourceUrl, '');
    final record = manager.byId('r-refresh')!;
    expect(record.verification, DownloadVerification.verified);
    expect(record.contentSha256, sha256Hex(payload));
    expect(record.persistSource, isFalse);
    expect(seenHeader, 'yes');
    expect(await File(record.filePath).readAsBytes(), payload);
    final persisted = store.loadVideoDownloadRecords().single;
    expect(persisted.url, isEmpty);
    expect(persisted.headers, isEmpty);
    manager.dispose();
  });

  test('来源返回不同集/版本时拒绝续传；刷新失败保留明确失败码', () async {
    final store = await _store();
    await store.saveVideoDownloadRecords([
      _record(id: 'r-mismatch', url: '', persistSource: false),
      _record(
        id: 'r-login',
        url: '',
        workId: 'sourceA|vod2',
        episodeToken: 'S-E18',
        persistSource: false,
      ),
    ]);
    var calls = 0;
    final manager = VideoDownloadManager(
      store,
      sourceRefresh: (request) async {
        calls++;
        if (request.workId.endsWith('vod1')) {
          return const OfflineSourceRefreshResult(
            url: 'http://127.0.0.1:1/other.mp4',
            workId: 'sourceA|vod1',
            episodeToken: 'S-E18',
          );
        }
        return const OfflineSourceRefreshResult(
          url: '',
          failureCode: 'needsLogin',
          message: '需要重新登录',
        );
      },
    )..loadIfNeeded();
    await manager.resume('r-mismatch');
    final mismatch = manager.byId('r-mismatch')!;
    expect(mismatch.status, VideoDownloadStatus.failed);
    expect(mismatch.failureCode, DownloadFailureCode.sourceChanged);
    expect(mismatch.error, contains('不一致'));

    await manager.retry('r-login');
    final login = manager.byId('r-login')!;
    expect(login.status, VideoDownloadStatus.failed);
    expect(login.failureCode, DownloadFailureCode.needsLogin);
    expect(login.error, '需要重新登录');
    expect(calls, 2);
    manager.dispose();
  });

  test('旧任务不分配给儿童；认领后归当前成员并持久化', () async {
    final store = await _store();
    await store.saveVideoDownloadRecords([
      _record(
        id: 'old-1',
        memberId: '',
        ownership: DownloadOwnership.legacyUnowned,
        workId: '',
        episodeToken: '',
      ),
    ]);
    final manager = VideoDownloadManager(store)..loadIfNeeded();
    final childView = manager.visibleRecords(
      memberId: 'm1',
      isChild: true,
      allowUnowned: true,
    );
    expect(childView.owned, isEmpty);
    expect(childView.legacyUnowned, isEmpty);
    final adultView = manager.visibleRecords(
      memberId: 'm1',
      isChild: false,
      allowUnowned: true,
    );
    expect(adultView.owned, isEmpty);
    expect(adultView.legacyUnowned.map((r) => r.id), ['old-1']);

    expect(manager.claimLegacy('old-1', memberId: 'm1'), isTrue);
    expect(manager.claimLegacy('old-1', memberId: 'm2'), isFalse);
    final after = manager.visibleRecords(
      memberId: 'm1',
      isChild: true,
      allowUnowned: true,
    );
    expect(after.owned.map((r) => r.id), ['old-1']);
    expect(after.legacyUnowned, isEmpty);
    expect(manager.setRetained('old-1', true), isTrue);
    final persisted = store.loadVideoDownloadRecords().single;
    expect(persisted.ownership, DownloadOwnership.member);
    expect(persisted.memberId, 'm1');
    expect(persisted.retained, isTrue);
    manager.dispose();
  });

  test('移除任务 / 删除托管副本 / 清缓存分离，守卫阻止误删并统计回收字节', () async {
    final store = await _store();
    final downloads = p.join(root.path, 'downloads');
    await Directory(downloads).create(recursive: true);
    final normal = File(p.join(downloads, 'normal.mp4'));
    final normalPart = File('${normal.path}.part');
    await normal.writeAsBytes(List<int>.filled(50, 1));
    await normalPart.writeAsString('half');
    final external = File(p.join(downloads, 'external-original.mp4'));
    await external.writeAsBytes(List<int>.filled(20, 2));
    final shared = File(p.join(downloads, 'shared.mp4'));
    await shared.writeAsBytes(List<int>.filled(30, 3));
    final playing = File(p.join(downloads, 'playing.mp4'));
    await playing.writeAsBytes(List<int>.filled(40, 4));
    final unownedFile = File(p.join(downloads, 'old.mp4'));
    await unownedFile.writeAsBytes(List<int>.filled(10, 5));
    final keep = File(p.join(downloads, 'keep.mp4'));
    await keep.writeAsBytes(List<int>.filled(12, 6));
    final outsideFile = File(p.join(outside.path, 'original.mp4'));
    await outsideFile.writeAsBytes(List<int>.filled(9, 7));

    await store.saveVideoDownloadRecords([
      _record(
        id: 'normal',
        filePath: normal.path,
        status: VideoDownloadStatus.completed,
      ),
      _record(
        id: 'external',
        filePath: external.path,
        kind: DownloadResourceKind.externalOriginal,
        status: VideoDownloadStatus.completed,
      ),
      _record(id: 'shared-1', filePath: shared.path, episodeToken: 'S-E1'),
      _record(id: 'shared-2', filePath: shared.path, episodeToken: 'S-E2'),
      _record(id: 'playing', filePath: playing.path, episodeToken: 'S-E3'),
      _record(
        id: 'old',
        filePath: unownedFile.path,
        memberId: '',
        ownership: DownloadOwnership.legacyUnowned,
        workId: '',
        episodeToken: '',
      ),
      _record(id: 'keep', filePath: keep.path, episodeToken: 'S-E4'),
      _record(id: 'escape', filePath: outsideFile.path, episodeToken: 'S-E5'),
    ]);
    final manager = VideoDownloadManager(
      store,
      inUsePathsProvider: () => {playing.path},
    )..loadIfNeeded();

    final extOutcome = await manager.deleteManagedCopy('external');
    expect(extOutcome.allowed, isFalse);
    expect(extOutcome.reason.name, 'externalOriginal');
    expect(await external.exists(), isTrue);

    final sharedOutcome = await manager.deleteManagedCopy('shared-1');
    expect(sharedOutcome.reason.name, 'sharedReference');
    expect(await shared.exists(), isTrue);

    final playingOutcome = await manager.deleteManagedCopy('playing');
    expect(playingOutcome.reason.name, 'inUse');
    expect(await playing.exists(), isTrue);

    final oldOutcome = await manager.deleteManagedCopy('old');
    expect(oldOutcome.reason.name, 'unowned');
    expect(await unownedFile.exists(), isTrue);

    final escapeOutcome = await manager.deleteManagedCopy('escape');
    expect(escapeOutcome.reason.name, 'outsideManagedRoot');
    expect(await outsideFile.exists(), isTrue);

    // 仅移除记录：文件保留。
    await manager.removeTask('keep');
    expect(manager.byId('keep'), isNull);
    expect(await keep.exists(), isTrue);

    // 删除明确选择的托管副本：删文件与 .part，保留记录并统计实际回收。
    final normalOutcome = await manager.deleteManagedCopy('normal');
    expect(normalOutcome.deleted, isTrue);
    expect(normalOutcome.reclaimedBytes, 50);
    expect(manager.reclaimedBytes, 50);
    expect(await normal.exists(), isFalse);
    expect(await normalPart.exists(), isFalse);
    final normalRecord = manager.byId('normal')!;
    expect(normalRecord.filePath, isEmpty);
    expect(normalRecord.status, VideoDownloadStatus.paused);
    expect(normalRecord.pausedByUser, isTrue);

    // 清记录并删文件：只删可删的托管副本，外部原片/共享/占用/未归属/越界文件保留。
    await manager.clearRecords(deleteFiles: true);
    expect(manager.records, isEmpty);
    expect(await external.exists(), isTrue);
    expect(await shared.exists(), isTrue);
    expect(await playing.exists(), isTrue);
    expect(await unownedFile.exists(), isTrue);
    expect(await outsideFile.exists(), isTrue);
    expect(manager.reclaimedBytes, 50);
    manager.dispose();
  });
}
