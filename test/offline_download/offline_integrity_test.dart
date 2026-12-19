import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_identity.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_storage_guard.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

final List<Map<String, dynamic>> _evidence = <Map<String, dynamic>>[];

DownloadRequestIdentity _identity(
  String member, {
  String token = 'S-E17',
  String work = 'sourceA|vod1',
}) => DownloadRequestIdentity(
  memberId: member,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: work,
  episodeToken: token,
  versionId: 'v1',
  sourceKey: 'sourceA',
  vodId: 'vod1',
  provider: 'test',
);

VideoDownloadRecord _verifiedRecord({
  required String id,
  required String member,
  required String filePath,
  required String directory,
  required List<int> bytes,
  String token = 'S-E17',
  String work = 'sourceA|vod1',
  bool retained = false,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
  DownloadVerification verification = DownloadVerification.verified,
  String sha = '',
}) => VideoDownloadRecord(
  id: id,
  title: '离线-$id',
  url: '',
  sourceUrl: '',
  status: VideoDownloadStatus.completed,
  verification: verification,
  contentSha256: sha.isNotEmpty
      ? sha
      : (verification == DownloadVerification.verified ? sha256Hex(bytes) : ''),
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

void main() {
  tearDownAll(() async {
    final dir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final out = Directory(dir);
    await out.create(recursive: true);
    await File('${out.path}/offline-integrity-evidence.json').writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'scenarioSet':
            'token / verification / repair / cache convert / watched cleanup',
        'scenarios': _evidence,
        'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  });

  group('集号 token 兼容与迁移', () {
    test('S1E17 / S-E17 / SP1:2 / SP1:- / D… / 旧 S2-E1 / 电影单集', () {
      for (final token in [
        'S1E17',
        'S-E17',
        'S2E1',
        'SP1:2',
        'SP1:-',
        'D20261218',
        'S2-E1',
        kMovieEpisodeToken,
      ]) {
        expect(isTrustedEpisodeToken(token), isTrue, reason: token);
      }
      for (final token in ['', 'IDX0', 'IDX2@foo', 'S1', 'E17', 'abc']) {
        expect(isTrustedEpisodeToken(token), isFalse, reason: token);
      }
      expect(canonicalEpisodeToken('S1E17'), 'S1E17');
      expect(canonicalEpisodeToken('S-E17'), 'S-E17');
      expect(canonicalEpisodeToken('S2-E1'), 'S2E1');
      expect(canonicalEpisodeToken('SP1:2'), 'SP1:2');
      expect(canonicalEpisodeToken('SP1:-'), 'SP1:-');
      expect(canonicalEpisodeToken('D20261218'), 'D20261218');
      expect(canonicalEpisodeToken(kMovieEpisodeToken), kMovieEpisodeToken);
    });

    test('迁移规范化旧 token 且幂等、不触碰文件与旧地址', () {
      final old = VideoDownloadRecord(
        id: 'old-1',
        title: '旧任务',
        url: 'https://a.example.com/old.mp4',
        sourceUrl: 'https://a.example.com/old.mp4',
        schemaVersion: 1,
        episodeToken: 'S2-E1',
        persistSource: true,
      );
      final modern = VideoDownloadRecord(
        id: 'new-1',
        title: '新任务',
        url: '',
        sourceUrl: '',
        schemaVersion: 2,
        memberId: 'jia',
        ownership: DownloadOwnership.member,
        episodeToken: 'S1E17',
        persistSource: false,
      );
      final first = migrateLegacyDownloadRecords([old, modern]);
      expect(first.migratedCount, 1);
      expect(first.tokenMigratedCount, 1);
      expect(first.changed, isTrue);
      expect(old.episodeToken, 'S2E1');
      expect(old.persistSource, isTrue);
      expect(old.url, 'https://a.example.com/old.mp4');
      expect(modern.episodeToken, 'S1E17');
      final second = migrateLegacyDownloadRecords([old, modern]);
      expect(second.migratedCount, 0);
      expect(second.tokenMigratedCount, 0);
      expect(second.changed, isFalse);
      _evidence.add({
        'scenario': 'token-migration',
        'first': {
          'migratedCount': first.migratedCount,
          'tokenMigratedCount': first.tokenMigratedCount,
          'changed': first.changed,
        },
        'second': {
          'migratedCount': second.migratedCount,
          'tokenMigratedCount': second.tokenMigratedCount,
          'changed': second.changed,
        },
        'oldTokenAfter': old.episodeToken,
        'oldUrlPreserved': old.url,
        'movieToken': kMovieEpisodeToken,
      });
    });
  });

  group('新任务身份与成员复核', () {
    test('缺少身份/切档/撤权不会落成无主旧任务；批量逐项拒绝', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('misa_identity_');
      addTearDown(() async {
        await LocalRelay.instance.stop();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
      final store = await LocalStore.create();
      var current = 'jia';
      var allow = true;
      final manager = VideoDownloadManager(
        store,
        currentMemberIdProvider: () => current,
        allowsDownloadOperationProvider: (_) => allow,
      )..loadIfNeeded();
      addTearDown(manager.dispose);
      expect(
        () => manager.start(
          title: '无身份',
          url: 'http://127.0.0.1:1/x.mp4',
          identity: null,
        ),
        throwsA(isA<StateError>()),
      );
      expect(manager.records, isEmpty);

      current = 'yi';
      expect(
        () => manager.start(
          title: '切档后',
          url: 'http://127.0.0.1:1/x.mp4',
          identity: _identity('jia'),
        ),
        throwsA(isA<StateError>()),
      );
      expect(manager.records, isEmpty);
      current = 'jia';

      allow = false;
      expect(
        () => manager.start(
          title: '撤权后',
          url: 'http://127.0.0.1:1/x.mp4',
          identity: _identity('jia'),
        ),
        throwsA(isA<StateError>()),
      );
      final batch = manager.enqueueBatch([
        DownloadBatchItem(
          title: '无身份批量',
          url: 'http://127.0.0.1:1/a.mp4',
          identity: null,
        ),
        DownloadBatchItem(
          title: '撤权批量',
          url: 'http://127.0.0.1:1/b.mp4',
          identity: _identity('jia'),
        ),
      ]);
      expect(batch.added, 0);
      expect(batch.failed, 2);
      expect(batch.items.every((i) => i.error.isNotEmpty), isTrue);
      expect(manager.records, isEmpty);
      allow = true;
      final okBatch = manager.enqueueBatch([
        DownloadBatchItem(
          title: '合法电影单集',
          url: 'http://127.0.0.1:1/movie.mp4',
          identity: _identity('jia', token: kMovieEpisodeToken),
        ),
        DownloadBatchItem(
          title: '季号 token',
          url: 'http://127.0.0.1:1/ep17.mp4',
          identity: _identity('jia', token: 'S1E17'),
        ),
      ]);
      expect(okBatch.added, 2);
      expect(okBatch.failed, 0);
      expect(manager.records.map((r) => r.episodeToken).toSet(), {
        kMovieEpisodeToken,
        'S1E17',
      });
      expect(
        manager.records.every(
          (r) =>
              r.ownership == DownloadOwnership.member &&
              r.memberId == 'jia' &&
              !r.persistSource,
        ),
        isTrue,
      );
      _evidence.add({
        'scenario': 'identity-enforcement',
        'nullIdentityRejected': true,
        'memberSwitchedRejected': true,
        'permissionRevokedRejected': true,
        'batchFailed': batch.failed,
        'batchErrors': batch.items.map((i) => i.error).toList(),
        'acceptedTokens': manager.records.map((r) => r.episodeToken).toList(),
      });
    });
  });

  group('重启后文件重验、离线播放前复核与修复', () {
    test('替换/截断/同长度篡改/移动分别判定并给出修复入口，不联网', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('misa_verify_');
      addTearDown(() async {
        await LocalRelay.instance.stop();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
      final downloads = Directory(p.join(root.path, 'downloads'));
      await downloads.create(recursive: true);
      final store = await LocalStore.create();
      final good = List<int>.generate(64, (i) => i + 1);
      final paths = <String, String>{};
      for (final id in ['ok', 'tamper', 'truncate', 'moved']) {
        final file = File(p.join(downloads.path, '$id.mp4'));
        await file.writeAsBytes(good);
        paths[id] = file.path;
      }
      final records = [
        for (final id in paths.keys)
          _verifiedRecord(
            id: id,
            member: 'jia',
            filePath: paths[id]!,
            directory: downloads.path,
            bytes: good,
          ),
      ];
      await store.saveVideoDownloadRecords(records);

      // 重启后：同长度篡改、截断、移动（删除），ok 保持通过。
      await File(paths['tamper']!)
          .writeAsBytes(List<int>.generate(64, (i) => 200 - i));
      await File(paths['truncate']!).writeAsBytes(good.sublist(0, 30));
      await File(paths['moved']!).delete();

      final manager = VideoDownloadManager(
        store,
        currentMemberIdProvider: () => 'jia',
        allowsDownloadOperationProvider: (_) => true,
      )..loadIfNeeded();
      addTearDown(manager.dispose);
      final results = await manager.verifyCompletedFiles(force: true);
      final byId = {for (final r in results) r.recordId: r};
      expect(byId['ok']!.ok, isTrue);
      expect(byId['tamper']!.ok, isFalse);
      expect(byId['tamper']!.reason.name, 'fileChanged');
      expect(byId['truncate']!.ok, isFalse);
      expect(byId['truncate']!.reason.name, 'fileChanged');
      expect(byId['moved']!.ok, isFalse);
      expect(byId['moved']!.reason.name, 'missing');
      for (final id in ['tamper', 'truncate', 'moved']) {
        final record = manager.byId(id)!;
        expect(record.status, VideoDownloadStatus.failed);
        expect(record.verification, DownloadVerification.failed);
        expect(record.failureCode, DownloadFailureCode.verificationFailed);
        expect(record.needsRepair, isTrue);
        expect(record.failureMessage, isNotEmpty);
      }
      expect(manager.byId('tamper')!.failureMessage, contains('内容'));
      expect(manager.byId('truncate')!.failureMessage, contains('大小'));
      expect(manager.byId('moved')!.failureMessage, contains('缺失'));

      // 离线播放前复核：损坏→corrupted，移动→missingMedia，他人/切档→needsPermission。
      final tamperOpen = await manager.verifyForOfflinePlayback(
        'tamper',
        memberId: 'jia',
      );
      expect(tamperOpen.status, OfflinePlaybackStatus.corrupted);
      final movedOpen = await manager.verifyForOfflinePlayback(
        'moved',
        memberId: 'jia',
      );
      expect(movedOpen.status, OfflinePlaybackStatus.missingMedia);
      final wrongMember = await manager.verifyForOfflinePlayback(
        'ok',
        memberId: 'yi',
      );
      expect(wrongMember.status, OfflinePlaybackStatus.needsPermission);
      final okOpen = await manager.verifyForOfflinePlayback(
        'ok',
        memberId: 'jia',
      );
      expect(okOpen.opened, isTrue);

      _evidence.add({
        'scenario': 'file-reverify-after-restart',
        'results': [
          for (final r in results)
            {
              'recordId': r.recordId,
              'ok': r.ok,
              'reason': r.reason.name,
              'message': r.message,
              'sizeBytes': r.sizeBytes,
            },
        ],
        'playbackChecks': {
          'tampered': tamperOpen.status.name,
          'moved': movedOpen.status.name,
          'wrongMember': wrongMember.status.name,
          'ok': okOpen.status.name,
        },
        'needsRepair': {
          for (final id in ['tamper', 'truncate', 'moved'])
            id: manager.byId(id)!.needsRepair,
        },
        'networkUsed': false,
      });
    });

    test('修复/重新下载清除损坏副本并重新校验，只保留一份有效成品', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('misa_repair_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        try {
          await server.close(force: true);
        } catch (_) {}
        await LocalRelay.instance.stop();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      final payload = List<int>.generate(96, (i) => (i * 7) % 251);
      server.listen((req) async {
        try {
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        } catch (_) {}
      });
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
      final downloads = Directory(p.join(root.path, 'downloads'));
      await downloads.create(recursive: true);
      final store = await LocalStore.create();
      final corruptPath = p.join(downloads.path, 'broken.mp4');
      await File(corruptPath).writeAsBytes(List<int>.filled(96, 9));
      final record =
          _verifiedRecord(
              id: 'broken',
              member: 'jia',
              filePath: corruptPath,
              directory: downloads.path,
              bytes: payload,
              verification: DownloadVerification.failed,
              sha: '',
            )
            ..status = VideoDownloadStatus.failed
            ..failureCode = DownloadFailureCode.verificationFailed
            ..error = '文件内容与校验摘要不一致（可能被替换或篡改）';
      await store.saveVideoDownloadRecords([record]);
      final manager = VideoDownloadManager(
        store,
        currentMemberIdProvider: () => 'jia',
        allowsDownloadOperationProvider: (_) => true,
      )..loadIfNeeded();
      addTearDown(manager.dispose);
      manager.sourceRefresh = (request) async => OfflineSourceRefreshResult(
        url: 'http://127.0.0.1:${server.port}/broken.mp4',
        workId: request.workId,
        episodeToken: request.episodeToken,
        versionId: request.versionId,
      );
      final repair = await manager.repairRecord(
        'broken',
        actingMemberId: 'jia',
      );
      expect(repair.allowed, isTrue);
      expect(repair.deleted, isTrue);
      final sw = Stopwatch()..start();
      while (sw.elapsed < const Duration(seconds: 8)) {
        final current = manager.byId('broken');
        if (current != null &&
            current.status == VideoDownloadStatus.completed &&
            current.verification == DownloadVerification.verified) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final repaired = manager.byId('broken')!;
      expect(repaired.status, VideoDownloadStatus.completed);
      expect(repaired.verification, DownloadVerification.verified);
      expect(repaired.needsRepair, isFalse);
      expect(repaired.contentSha256, sha256Hex(payload));
      expect(await File(repaired.filePath).readAsBytes(), payload);
      // 只保留一份有效成品：原损坏路径被复用/覆盖，目录中没有多余副本。
      final files = downloads
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.json'))
          .toList();
      expect(files.length, 1);
      expect(await files.single.readAsBytes(), payload);
      _evidence.add({
        'scenario': 'repair-redownload',
        'repairOutcome': {
          'allowed': repair.allowed,
          'deleted': repair.deleted,
          'reclaimedBytes': repair.reclaimedBytes,
        },
        'status': repaired.status.name,
        'verification': repaired.verification.name,
        'sha256': repaired.contentSha256,
        'filesInDownloads': files.map((f) => p.basename(f.path)).toList(),
      });
    });
  });

  group('缓存转离线严格判定与保留同步', () {
    test('默认不可转；图片/音频/分片不可转；完整视频可转且重启后可播', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('misa_convert_');
      final cacheDir = await Directory.systemTemp.createTemp(
        'misa_convert_cache_',
      );
      addTearDown(() async {
        await LocalRelay.instance.stop();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
        try {
          await cacheDir.delete(recursive: true);
        } catch (_) {}
      });
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
      final downloads = Directory(p.join(root.path, 'downloads'));
      await downloads.create(recursive: true);
      final cache = StreamDiskCache(
        dir: cacheDir.path,
        enabled: () => true,
        limitMb: () => 1024,
      );
      Future<String> writeEntry(
        String url,
        List<int> data, {
        String contentType = 'video/mp4',
        bool persistable = false,
        bool wholeResource = false,
        String owner = '',
      }) async {
        final key = StreamDiskCache.keyOf(url);
        final writer = await cache.open(
          key,
          contentType: contentType,
          length: data.length,
          persistable: persistable,
          wholeResource: wholeResource,
          owner: owner,
        );
        writer!.add(data);
        await writer.commit();
        return key;
      }

      final defaultKey = await writeEntry(
        'https://a.example.com/default.mp4',
        List<int>.filled(16, 1),
      );
      final imageKey = await writeEntry(
        'https://a.example.com/img.jpg',
        List<int>.filled(16, 2),
        contentType: 'image/jpeg',
        persistable: true,
        wholeResource: true,
      );
      final audioKey = await writeEntry(
        'https://a.example.com/a.m4a',
        List<int>.filled(16, 3),
        contentType: 'audio/mp4',
        persistable: true,
        wholeResource: true,
      );
      final segKey = await writeEntry(
        'https://a.example.com/seg.ts',
        List<int>.filled(16, 4),
        contentType: 'video/mp2t',
        persistable: true,
        wholeResource: true,
      );
      final partKey = await writeEntry(
        'https://a.example.com/part.mp4',
        List<int>.filled(16, 5),
        contentType: 'video/mp4',
        persistable: true,
        wholeResource: false,
      );
      final videoBytes = List<int>.generate(48, (i) => (i * 3) % 251);
      final videoKey = await writeEntry(
        'https://a.example.com/full.mp4',
        videoBytes,
        contentType: 'video/mp4',
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final entries = {for (final e in await cache.entries()) e.key: e};
      expect(entries[defaultKey]!.convertible, isFalse);
      expect(entries[defaultKey]!.notPersistableReason, isNotEmpty);
      expect(entries[imageKey]!.convertible, isFalse);
      expect(entries[audioKey]!.convertible, isFalse);
      expect(entries[segKey]!.convertible, isFalse);
      expect(entries[partKey]!.convertible, isFalse);
      expect(entries[partKey]!.notConvertibleReason, contains('分片'));
      expect(entries[videoKey]!.convertible, isTrue);
      expect(entries[videoKey]!.owner, 'jia');
      for (final key in [defaultKey, imageKey, audioKey, segKey, partKey]) {
        final result = await cache.convertToOffline(
          key: key,
          targetPath: p.join(downloads.path, 'should_not_exist_$key.mp4'),
        );
        expect(result.ok, isFalse, reason: key);
      }

      // 成功转换并经 manager 校验登记；关闭缓存实例/重启后仍可离线播放。
      final target = p.join(downloads.path, 'offline.mp4');
      final converted = await cache.convertToOffline(
        key: videoKey,
        targetPath: target,
      );
      expect(converted.ok, isTrue);
      expect(converted.sha256, sha256Hex(videoBytes));
      expect(await File(target).readAsBytes(), videoBytes);
      expect(cache.isRetained(videoKey), isTrue);
      // 新缓存实例能看到保留状态（跨实例同步）。
      final restartedCache = StreamDiskCache(
        dir: cacheDir.path,
        enabled: () => true,
        limitMb: () => 1024,
      );
      await restartedCache.refreshRetention();
      expect(restartedCache.isRetained(videoKey), isTrue);
      final restartedEntries = await restartedCache.entries();
      final videoEntry = restartedEntries.firstWhere((e) => e.key == videoKey);
      expect(videoEntry.retained, isTrue);
      final clear = await restartedCache.clearWithResult();
      // 仅未保留的 5 个条目被清（16 字节 × 5）；保留项仍保留。
      expect(clear, 80);
      expect(restartedCache.isRetained(videoKey), isTrue);
      expect(await restartedCache.lookup(videoKey), isNotNull);
      expect(File(target).existsSync(), isTrue);

      final store = await LocalStore.create();
      final manager = VideoDownloadManager(
        store,
        currentMemberIdProvider: () => 'jia',
        allowsDownloadOperationProvider: (_) => true,
      )..loadIfNeeded();
      addTearDown(manager.dispose);
      // 摘要不匹配：登记失败并清理临时文件，不留孤立文件。
      final badTarget = p.join(downloads.path, 'bad_convert.mp4');
      await File(badTarget).writeAsBytes(videoBytes);
      final badRecord = await manager.registerConvertedCacheCopyVerified(
        title: '坏转换',
        targetPath: badTarget,
        bytes: videoBytes.length,
        sha256: sha256Hex(List<int>.filled(48, 0)),
        identity: _identity('jia'),
      );
      expect(badRecord, isNull);
      expect(File(badTarget).existsSync(), isFalse);
      // 身份不归属当前成员：拒绝登记。
      final wrongMember = await manager.registerConvertedCacheCopyVerified(
        title: '他人',
        targetPath: target,
        bytes: videoBytes.length,
        sha256: sha256Hex(videoBytes),
        identity: _identity('yi'),
      );
      expect(wrongMember, isNull);
      expect(File(target).existsSync(), isTrue);
      final record = await manager.registerConvertedCacheCopyVerified(
        title: '完整缓存转离线',
        targetPath: target,
        bytes: videoBytes.length,
        sha256: sha256Hex(videoBytes),
        identity: _identity('jia'),
      );
      expect(record, isNotNull);
      expect(record!.status, VideoDownloadStatus.completed);
      expect(record.verification, DownloadVerification.verified);
      expect(record.contentSha256, sha256Hex(videoBytes));
      expect(record.retained, isTrue);
      manager.dispose();

      final reloaded = VideoDownloadManager(
        store,
        currentMemberIdProvider: () => 'jia',
        allowsDownloadOperationProvider: (_) => true,
      )..loadIfNeeded();
      addTearDown(reloaded.dispose);
      final open = await reloaded.verifyForOfflinePlayback(
        record.id,
        memberId: 'jia',
      );
      expect(open.opened, isTrue);

      _evidence.add({
        'scenario': 'cache-convert-strict',
        'entries': {
          for (final e in entries.values)
            e.key: {
              'contentType': e.contentType,
              'complete': e.complete,
              'persistable': e.persistable,
              'wholeResource': e.wholeResource,
              'convertible': e.convertible,
              'notConvertibleReason': e.notConvertibleReason,
              'notPersistableReason': e.notPersistableReason,
            },
        },
        'convertFailure': {
          'default': 'notPersistable',
          'imageAudioSegmentPart':
              'notPersistable/unsupportedContainer/notWholeResource',
        },
        'success': {
          'target': p.basename(target),
          'bytes': converted.bytes,
          'sha256': converted.sha256,
          'restartedCacheRetained': restartedCache.isRetained(videoKey),
          'registeredRecordId': record.id,
          'restartedOfflineOpen': open.status.name,
        },
        'failedRegisterCleaned': !File(badTarget).existsSync(),
        'wrongMemberRejected': wrongMember == null,
      });
    });
  });

  group('看完清理（默认关闭，按成员执行并统计实际回收）', () {
    test('默认关闭不删；开启后仅清理该成员匹配集，保留/他档/其他集不动', () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('misa_watched_');
      addTearDown(() async {
        await LocalRelay.instance.stop();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
      final downloads = Directory(p.join(root.path, 'downloads'));
      await downloads.create(recursive: true);
      final store = await LocalStore.create();
      final settingsStore = DownloadSettingsStore();
      final data = List<int>.generate(80, (i) => (i * 5) % 251);
      final files = <String, File>{};
      for (final id in ['ep17', 'retained', 'otherEp', 'yiEp']) {
        final f = File(p.join(downloads.path, '$id.mp4'));
        await f.writeAsBytes(data);
        files[id] = f;
      }
      final records = [
        _verifiedRecord(
          id: 'ep17',
          member: 'jia',
          filePath: files['ep17']!.path,
          directory: downloads.path,
          bytes: data,
          work: 'sourceA|vod1',
          token: 'S-E17',
        ),
        _verifiedRecord(
          id: 'retained',
          member: 'jia',
          filePath: files['retained']!.path,
          directory: downloads.path,
          bytes: data,
          work: 'sourceA|vod1',
          token: 'S-E17',
          retained: true,
        ),
        _verifiedRecord(
          id: 'otherEp',
          member: 'jia',
          filePath: files['otherEp']!.path,
          directory: downloads.path,
          bytes: data,
          work: 'sourceA|vod1',
          token: 'S-E18',
        ),
        _verifiedRecord(
          id: 'yiEp',
          member: 'yi',
          filePath: files['yiEp']!.path,
          directory: downloads.path,
          bytes: data,
          work: 'sourceA|vod1',
          token: 'S-E17',
        ),
      ];
      await store.saveVideoDownloadRecords(records);
      final manager = VideoDownloadManager(
        store,
        settingsStore: settingsStore,
        currentMemberIdProvider: () => 'jia',
        allowsDownloadOperationProvider: (_) => true,
      )..loadIfNeeded();
      addTearDown(manager.dispose);

      final disabled = await manager.cleanWatchedForMember(
        memberId: 'jia',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        actingMemberId: 'jia',
      );
      expect(disabled.enabled, isFalse);
      expect(disabled.ran, isFalse);
      expect(disabled.skippedReason, 'disabled');
      expect(disabled.deletedFiles, 0);
      expect(files['ep17']!.existsSync(), isTrue);

      await settingsStore.save(
        'jia',
        const DownloadSettings(autoCleanWatched: true),
      );
      var cacheReclaimed = 0;
      final cleaned = await manager.cleanWatchedForMember(
        memberId: 'jia',
        isChild: false,
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        actingMemberId: 'jia',
        cacheKeys: ['k1', 'k2'],
        removeCacheKey: (key) async {
          cacheReclaimed += key == 'k1' ? 100 : 50;
          return key == 'k1' ? 100 : 50;
        },
      );
      expect(cleaned.ran, isTrue);
      expect(cleaned.deletedRecords, 1);
      expect(cleaned.deletedFiles, 1);
      expect(cleaned.reclaimedBytes, data.length);
      expect(cleaned.cacheReclaimedBytes, 150);
      expect(
        cleaned.outcomes.firstWhere((o) => o.recordId == 'ep17').deletedFile,
        isTrue,
      );
      expect(
        cleaned.outcomes.firstWhere((o) => o.recordId == 'retained').reason,
        DownloadDeleteBlockReason.protectedRetained,
      );
      expect(files['ep17']!.existsSync(), isFalse);
      expect(manager.byId('ep17'), isNull);
      expect(manager.byId('retained')?.retained, isTrue);
      expect(files['retained']!.existsSync(), isTrue);
      expect(manager.byId('otherEp'), isNotNull);
      expect(files['otherEp']!.existsSync(), isTrue);
      expect(manager.byId('yiEp'), isNotNull);
      expect(files['yiEp']!.existsSync(), isTrue);

      // 切档后拒绝执行（成员复核）。
      final manager2 = VideoDownloadManager(
        store,
        settingsStore: settingsStore,
        currentMemberIdProvider: () => 'yi',
        allowsDownloadOperationProvider: (_) => true,
      )..loadIfNeeded();
      addTearDown(manager2.dispose);
      await settingsStore.save(
        'jia',
        const DownloadSettings(autoCleanWatched: true),
      );
      final switched = await manager2.cleanWatchedForMember(
        memberId: 'jia',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        actingMemberId: 'jia',
      );
      expect(switched.ran, isFalse);
      expect(switched.skippedReason, 'memberChanged');
      expect(switched.deletedFiles, 0);

      _evidence.add({
        'scenario': 'watched-cleanup',
        'defaultDisabled': disabled.toJson(),
        'enabled': cleaned.toJson(),
        'cacheReclaimedInjected': cacheReclaimed,
        'remaining': {
          'retained': manager.byId('retained')?.retained,
          'otherEpExists': files['otherEp']!.existsSync(),
          'yiEpExists': files['yiEp']!.existsSync(),
        },
        'memberSwitched': switched.toJson(),
      });
    });
  });
}
