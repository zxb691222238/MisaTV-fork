// MISA-06-01 B：缓存成员归属分离、旧记录保守迁移、按成员/设备范围清理与转离线保护。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:path/path.dart' as p;

String _sha(List<int> data) => sha256.convert(data).toString();

void main() {
  late Directory dir;
  late StreamDiskCache cache;

  StreamDiskCache newCache({int limitMb = 1024}) => StreamDiskCache(
    dir: dir.path,
    enabled: () => true,
    limitMb: () => limitMb,
  );

  Future<String> put(
    StreamDiskCache c,
    String url,
    List<int> data, {
    String contentType = 'video/mp4',
    bool persistable = false,
    bool wholeResource = false,
    String owner = '',
    String reason = '',
  }) async {
    final key = StreamDiskCache.keyOf(url);
    final writer = await c.open(
      key,
      contentType: contentType,
      length: data.length,
      persistable: persistable,
      wholeResource: wholeResource,
      owner: owner,
      notPersistableReason: reason,
    );
    expect(writer, isNotNull, reason: url);
    writer!.add(data);
    await writer.commit();
    expect(writer.committed, isTrue, reason: url);
    return key;
  }

  Future<File> metaFile(String key) async =>
      File(p.join(dir.path, key.substring(0, 2), '$key.json'));

  Future<File> entryFile(String key) async =>
      File(p.join(dir.path, key.substring(0, 2), key));

  Future<Map<String, dynamic>> readMeta(String key) async {
    final file = await metaFile(key);
    return Map<String, dynamic>.from(
      jsonDecode(await file.readAsString()) as Map,
    );
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('misa_cache_scope_');
    cache = newCache();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  group('成员归属、保留状态与本地副本引用分离', () {
    test('保留/取消保留不改变成员归属；转离线写 localCopy 而不是 owner 路径', () async {
      final key = await put(
        cache,
        'https://a.example.com/full.mp4',
        List<int>.generate(128, (i) => i % 251),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      expect((await cache.entries()).single.owner, 'jia');

      expect(await cache.retainKey(key), isTrue);
      expect(await cache.releaseKey(key), isTrue);
      var meta = await readMeta(key);
      expect(meta['owner'], 'jia');
      expect(meta['retained'], isFalse);

      // 其他成员不能抢占归属或代为取消保留/删除。
      expect(await cache.retainKey(key, owner: 'ming'), isFalse);
      expect(await cache.retainKey(key, owner: 'C:\\Users\\x\\a.mp4'), isFalse);
      expect(await cache.releaseKey(key, actingMemberId: 'ming'), isFalse);
      expect(await cache.removeEntry(key, actingMemberId: 'ming'), 0);
      expect(
        await cache.removeEntry(key, actingMemberId: 'ming', isChild: true),
        0,
      );
      expect(await cache.lookup(key), isNotNull);

      final target = p.join(dir.path, 'downloads', 'offline.mp4');
      final converted = await cache.convertToOffline(
        key: key,
        targetPath: target,
        memberId: 'jia',
      );
      expect(converted.ok, isTrue, reason: converted.message);
      meta = await readMeta(key);
      expect(meta['owner'], 'jia');
      expect(meta['retained'], isTrue);
      expect(meta['localCopy'], target);
      expect(meta['owner'], isNot(target));
      expect(meta['ownerUncertain'], isNull);
      final info = (await cache.entries()).single;
      expect(info.owner, 'jia');
      expect(info.localCopy, target);
      expect(info.ownerUncertain, isFalse);
      expect(info.retained, isTrue);
      expect(File(target).existsSync(), isTrue);

      // 取消保留后归属与本地副本引用仍保留，重启后仍一致。
      expect(await cache.releaseKey(key, actingMemberId: 'jia'), isTrue);
      final restarted = newCache();
      final restartedInfo = (await restarted.entries()).single;
      expect(restartedInfo.owner, 'jia');
      expect(restartedInfo.localCopy, target);
      expect(restartedInfo.retained, isFalse);
      expect(await restarted.lookup(key), isNotNull);

      // 共享条目可被成人认领，儿童不能认领或删除共享条目。
      final sharedKey = await put(
        cache,
        'https://a.example.com/shared.mp4',
        List<int>.filled(32, 5),
        persistable: true,
        wholeResource: true,
      );
      expect(
        await cache.removeEntry(
          sharedKey,
          actingMemberId: 'jia',
          isChild: true,
        ),
        0,
      );
      expect(await cache.retainKey(sharedKey, owner: 'jia'), isTrue);
      expect(
        (await cache.entries()).firstWhere((e) => e.key == sharedKey).owner,
        'jia',
      );
    });

    test('旧元数据迁移：路径归属转 localCopy 并标为归属待确认；空归属保持共享', () async {
      final legacyPath = p.join(dir.path, 'downloads', 'legacy.mp4');
      await Directory(p.dirname(legacyPath)).create(recursive: true);
      await File(legacyPath).writeAsBytes(List<int>.filled(64, 7));

      // 旧版本 convertToOffline 把目标路径写进 owner。
      final pathOwnerKey = await put(
        cache,
        'https://a.example.com/legacy-path.mp4',
        List<int>.generate(64, (i) => i),
        persistable: true,
        wholeResource: true,
      );
      final pathMeta = await metaFile(pathOwnerKey);
      await pathMeta.writeAsString(
        jsonEncode(<String, dynamic>{
          'type': 'video/mp4',
          'length': 64,
          'sha256': _sha(List<int>.generate(64, (i) => i)),
          'complete': true,
          'persistable': true,
          'wholeResource': true,
          'retained': true,
          'owner': legacyPath,
          'createdAt': 1,
        }),
      );

      // 旧记录：owner 为空（共享）；以及普通成员 id。
      final emptyOwnerKey = await put(
        cache,
        'https://a.example.com/legacy-empty.mp4',
        List<int>.filled(16, 2),
        persistable: true,
        wholeResource: true,
      );
      final memberKey = await put(
        cache,
        'https://a.example.com/legacy-member.mp4',
        List<int>.filled(16, 3),
        persistable: true,
        wholeResource: true,
        owner: 'ming',
      );

      final restarted = newCache();
      final entries = {for (final e in await restarted.entries()) e.key: e};
      final legacyEntry = entries[pathOwnerKey]!;
      expect(legacyEntry.owner, '');
      expect(legacyEntry.ownerUncertain, isTrue);
      expect(legacyEntry.localCopy, legacyPath);
      expect(legacyEntry.retained, isTrue);
      expect(legacyEntry.convertible, isFalse);
      expect(legacyEntry.notConvertibleReason, contains('归属无法确认'));
      expect(entries[emptyOwnerKey]!.owner, '');
      expect(entries[emptyOwnerKey]!.ownerUncertain, isFalse);
      expect(entries[memberKey]!.owner, 'ming');
      expect(entries[memberKey]!.ownerUncertain, isFalse);

      // 路径归属条目不向任何成员展示为可清理条目，也不被成员清理误删。
      final jiaPreview = await restarted.previewMemberClear('jia');
      expect(jiaPreview.candidateEntries, 0);
      expect(jiaPreview.uncertainSkipped, 1);
      final jiaClear = await restarted.clearMemberEntries('jia');
      expect(jiaClear.clearedEntries, 0);
      expect(jiaClear.untouchedOtherEntries, greaterThanOrEqualTo(1));
      expect(await restarted.lookup(pathOwnerKey), isNotNull);

      final stats = await restarted.migrateLegacyMetadata();
      expect(stats['pathOwner'], 1);
      expect(stats['uncertain'], 1);
      expect(stats['rewritten'], greaterThanOrEqualTo(1));
      final migratedMeta = await readMeta(pathOwnerKey);
      expect(migratedMeta['owner'], '');
      expect(migratedMeta['ownerUncertain'], isTrue);
      expect(migratedMeta['localCopy'], legacyPath);
      expect(migratedMeta['retained'], isTrue);
      // 再迁移幂等。
      final again = await restarted.migrateLegacyMetadata();
      expect(again['rewritten'], 0);

      // 归属待确认条目默认保留保护优先跳过；即便显式含保留项，设备级默认
      // 仍跳过归属待确认条目，只有显式包含归属待确认时才可清。
      final defaultPreview = await restarted.previewDeviceClear(
        actingMemberId: 'jia',
        isChild: false,
      );
      expect(defaultPreview.uncertainSkipped, 0);
      expect(defaultPreview.retainedSkipped, 1);
      final devicePreview = await restarted.previewDeviceClear(
        actingMemberId: 'jia',
        isChild: false,
        includeRetained: true,
      );
      expect(devicePreview.uncertainSkipped, 1);
      expect(devicePreview.candidateEntries, 2);
      final deviceClear = await restarted.clearDeviceEntries(
        actingMemberId: 'jia',
        isChild: false,
        includeRetained: true,
        expected: devicePreview.expectations,
      );
      expect(deviceClear.clearedEntries, 2);
      expect(
        deviceClear.items.firstWhere((e) => e.key == pathOwnerKey).reason,
        'ownerUncertain',
      );
      expect(await restarted.lookup(pathOwnerKey), isNotNull);
      final includePreview = await restarted.previewDeviceClear(
        actingMemberId: 'jia',
        isChild: false,
        includeRetained: true,
        includeUncertain: true,
      );
      expect(includePreview.candidateEntries, greaterThanOrEqualTo(1));
      final includeClear = await restarted.clearDeviceEntries(
        actingMemberId: 'jia',
        isChild: false,
        includeRetained: true,
        includeUncertain: true,
        expected: includePreview.expectations,
      );
      expect(includeClear.clearedEntries, greaterThanOrEqualTo(1));
      expect(await restarted.lookup(pathOwnerKey), isNull);
    });
  });

  group('按成员范围清理与设备级空间管理', () {
    test('按成员清理只删本成员允许清理的条目，数量/字节/跳过原因与实际一致', () async {
      final jiaA = await put(
        cache,
        'https://a.example.com/jia-a.mp4',
        List<int>.filled(100, 1),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final jiaRetained = await put(
        cache,
        'https://a.example.com/jia-retained.mp4',
        List<int>.filled(200, 2),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      await cache.retainKey(jiaRetained);
      final jiaPinned = await put(
        cache,
        'https://a.example.com/jia-pinned.mp4',
        List<int>.filled(300, 3),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      cache.pinKey(jiaPinned);
      final ming = await put(
        cache,
        'https://a.example.com/ming.mp4',
        List<int>.filled(400, 4),
        persistable: true,
        wholeResource: true,
        owner: 'ming',
      );
      final shared = await put(
        cache,
        'https://a.example.com/shared.mp4',
        List<int>.filled(500, 5),
        persistable: true,
        wholeResource: true,
      );

      final preview = await cache.previewMemberClear('jia');
      expect(preview.candidateEntries, 1);
      expect(preview.candidateBytes, 100);
      expect(preview.retainedSkipped, 1);
      expect(preview.pinnedSkipped, 1);
      expect(preview.sharedEntries, 1);
      expect(preview.otherMemberEntries, 1);

      // 确认期间切档：服务层拒绝且不删任何条目。
      final mismatch = await cache.clearMemberEntries(
        'jia',
        actingMemberId: 'ming',
        expected: preview.expectations,
      );
      expect(mismatch.rejected, isTrue);
      expect(mismatch.rejectReason, 'memberChanged');
      expect(await cache.lookup(jiaA), isNotNull);

      final result = await cache.clearMemberEntries(
        'jia',
        actingMemberId: 'jia',
        expected: preview.expectations,
      );
      expect(result.rejected, isFalse);
      // 本档案 3 项：1 项清理，2 项因保留/在播跳过；其他/共享 2 项未触碰。
      expect(result.matchedEntries, 3);
      expect(result.matchedBytes, 600);
      expect(result.clearedEntries, 1);
      expect(result.reclaimedBytes, 100);
      expect(result.skippedEntries, 2);
      expect(result.untouchedOtherEntries, 2);
      expect(result.items, hasLength(3));
      final byKey = {for (final item in result.items) item.key: item};
      expect(byKey[jiaA]!.deleted, isTrue);
      expect(byKey[jiaRetained]!.reason, 'retained');
      expect(byKey[jiaPinned]!.reason, 'pinned');
      expect(await cache.lookup(jiaA), isNull);
      expect(await cache.lookup(jiaRetained), isNotNull);
      expect(await cache.lookup(jiaPinned), isNotNull);
      expect(await cache.lookup(ming), isNotNull);
      expect(await cache.lookup(shared), isNotNull);
      // 总占用与剩余一致：原 1500 - 100 = 1400。
      expect(result.remainingBytes, 1400);
      expect(await cache.totalBytes(), 1400);

      // 确认期间改保留状态：原预览中的条目被重新核验并跳过，不按旧预览删除。
      final jiaB = await put(
        cache,
        'https://a.example.com/jia-b.mp4',
        List<int>.filled(60, 6),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final stalePreview = await cache.previewMemberClear('jia');
      expect(stalePreview.candidateEntries, 1);
      expect(stalePreview.expectations.keys, contains(jiaB));
      // 预览后条目被保留。
      expect(await cache.retainKey(jiaB), isTrue);
      final staleResult = await cache.clearMemberEntries(
        'jia',
        actingMemberId: 'jia',
        expected: stalePreview.expectations,
      );
      expect(staleResult.clearedEntries, 0);
      // 本档案 3 项均跳过：先前保留/在播的 2 项 + 预览后被保留的 jiaB。
      expect(staleResult.skippedEntries, 3);
      expect(
        staleResult.items.firstWhere((e) => e.key == jiaB).reason,
        'retained',
      );
      expect(await cache.lookup(jiaB), isNotNull);

      // 预览后又新增的本成员条目不在旧预览内，不会被顺带删除。
      final jiaC = await put(
        cache,
        'https://a.example.com/jia-c.mp4',
        List<int>.filled(40, 7),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final beforeAddPreview = await cache.previewMemberClear('jia');
      // 此时只有 jiaC 未保留（jiaB 仍保留）。
      expect(beforeAddPreview.candidateEntries, 1);
      expect(beforeAddPreview.expectations.keys, contains(jiaC));
      // 先把 jiaB 取消保留，让预览含 jiaB、jiaC，不含之后新增的 jiaD。
      await cache.releaseKey(jiaB);
      final preview2 = await cache.previewMemberClear('jia');
      expect(preview2.candidateEntries, 2);
      expect(preview2.expectations.keys, containsAll(<String>[jiaB, jiaC]));
      final jiaD = await put(
        cache,
        'https://a.example.com/jia-d.mp4',
        List<int>.filled(30, 8),
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final result2 = await cache.clearMemberEntries(
        'jia',
        actingMemberId: 'jia',
        expected: preview2.expectations,
      );
      expect(result2.clearedEntries, 2);
      expect(await cache.lookup(jiaB), isNull);
      expect(await cache.lookup(jiaC), isNull);
      expect(await cache.lookup(jiaD), isNotNull);
      expect(await cache.lookup(jiaRetained), isNotNull);
      expect(await cache.lookup(jiaPinned), isNotNull);
      expect(
        result2.items.firstWhere((e) => e.key == jiaD).reason,
        'notInPreview',
      );
    });

    test('按成员压缩只淘汰本成员可淘汰条目并如实报告剩余超出配额', () async {
      // 每个条目 600KB；配额 1MB。jia 有 2 个未保留 + 1 个保留，ming 有 1 个。
      const chunk = 600 * 1024;
      final jia1 = await put(
        cache,
        'https://a.example.com/jia1.ts',
        List<int>.filled(chunk, 1),
        owner: 'jia',
      );
      final jia2 = await put(
        cache,
        'https://a.example.com/jia2.ts',
        List<int>.filled(chunk, 2),
        owner: 'jia',
      );
      final jiaKeep = await put(
        cache,
        'https://a.example.com/jia-keep.ts',
        List<int>.filled(chunk, 3),
        owner: 'jia',
      );
      await cache.retainKey(jiaKeep);
      final ming = await put(
        cache,
        'https://a.example.com/ming.ts',
        List<int>.filled(chunk, 4),
        owner: 'ming',
      );
      // 让 jia1 更早被访问，成为最先淘汰的候选。
      await cache.lookup(jia1);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await cache.lookup(jia2);

      final rejected = await cache.compressMemberToQuota(
        'jia',
        quotaMb: 1,
        actingMemberId: 'ming',
      );
      expect(rejected.rejected, isTrue);
      expect(rejected.rejectReason, 'memberChanged');

      final result = await cache.compressMemberToQuota(
        'jia',
        quotaMb: 1,
        actingMemberId: 'jia',
      );
      expect(result.rejected, isFalse);
      expect(result.evictedEntries, 2);
      expect(result.reclaimedBytes, chunk * 2);
      expect(result.remainingBytes, chunk * 2);
      expect(result.memberRemainingBytes, chunk);
      // 剩余超出配额 1MB - 600KB = 424KB，不能靠删除其他档案条目来凑。
      expect(result.excessRemainingBytes, chunk * 2 - 1024 * 1024);
      expect(await cache.lookup(jia1), isNull);
      expect(await cache.lookup(jia2), isNull);
      expect(await cache.lookup(jiaKeep), isNotNull);
      expect(await cache.lookup(ming), isNotNull);

      // 再压缩无本档案可淘汰条目，结果如实为 0。
      final again = await cache.compressMemberToQuota(
        'jia',
        quotaMb: 1,
        actingMemberId: 'jia',
      );
      expect(again.evictedEntries, 0);
      expect(again.reclaimedBytes, 0);
      expect(again.excessRemainingBytes, chunk * 2 - 1024 * 1024);
      expect(await cache.lookup(ming), isNotNull);
      expect(await cache.lookup(jiaKeep), isNotNull);
    });

    test('设备级清理/压缩仅成人可用；默认跳过保留/在播/归属待确认，确认后复核状态', () async {
      final jia = await put(
        cache,
        'https://a.example.com/jia.mp4',
        List<int>.filled(100, 1),
        owner: 'jia',
      );
      final ming = await put(
        cache,
        'https://a.example.com/ming.mp4',
        List<int>.filled(200, 2),
        owner: 'ming',
      );
      final shared = await put(
        cache,
        'https://a.example.com/shared.mp4',
        List<int>.filled(300, 3),
      );
      final retained = await put(
        cache,
        'https://a.example.com/retained.mp4',
        List<int>.filled(400, 4),
        owner: 'jia',
      );
      await cache.retainKey(retained);
      final pinned = await put(
        cache,
        'https://a.example.com/pinned.mp4',
        List<int>.filled(500, 5),
        owner: 'ming',
      );
      cache.pinKey(pinned);

      // 儿童拒绝设备级操作。
      final childPreview = await cache.previewDeviceClear(
        actingMemberId: 'jia',
        isChild: true,
      );
      expect(childPreview.candidateEntries, 3);
      final childClear = await cache.clearDeviceEntries(
        actingMemberId: 'jia',
        isChild: true,
        expected: childPreview.expectations,
      );
      expect(childClear.rejected, isTrue);
      expect(childClear.rejectReason, 'childNotAllowed');
      final childCompress = await cache.compressDeviceToQuota(
        quotaMb: 1,
        actingMemberId: 'jia',
        isChild: true,
      );
      expect(childCompress.rejected, isTrue);
      expect(childCompress.rejectReason, 'childNotAllowed');
      expect(await cache.lookup(jia), isNotNull);

      final preview = await cache.previewDeviceClear(
        actingMemberId: 'jia',
        isChild: false,
      );
      expect(preview.deviceLevel, isTrue);
      expect(preview.candidateEntries, 3);
      expect(preview.candidateBytes, 600);
      expect(preview.retainedSkipped, 1);
      expect(preview.pinnedSkipped, 1);
      expect(preview.sharedEntries, 1);
      expect(preview.otherMemberEntries, 1);

      // 确认期间某个候选被改为保留：重新核验后跳过它。
      expect(await cache.retainKey(ming), isTrue);
      final clear = await cache.clearDeviceEntries(
        actingMemberId: 'jia',
        isChild: false,
        expected: preview.expectations,
      );
      expect(clear.rejected, isFalse);
      expect(clear.clearedEntries, 2);
      expect(clear.reclaimedBytes, 400);
      // 跳过 3 项：预览后被保留的 ming + 原有保留项 + 在播项。
      expect(clear.skippedEntries, 3);
      expect(clear.items.firstWhere((e) => e.key == ming).reason, 'retained');
      expect(await cache.lookup(jia), isNull);
      expect(await cache.lookup(shared), isNull);
      expect(await cache.lookup(ming), isNotNull);
      expect(await cache.lookup(retained), isNotNull);
      expect(await cache.lookup(pinned), isNotNull);
      expect(clear.remainingBytes, 200 + 400 + 500);

      // 设备级压缩：剩余总量在 1MB 配额内，不淘汰任何条目。
      final compressed = await cache.compressDeviceToQuota(
        quotaMb: 1,
        actingMemberId: 'jia',
        isChild: false,
      );
      expect(compressed.evictedEntries, 0);
      expect(compressed.remainingBytes, 1100);
      expect(compressed.excessRemainingBytes, 0);
      // 配额 0 视为未启用，不删除。
      final disabled = await cache.compressDeviceToQuota(
        quotaMb: 0,
        actingMemberId: 'jia',
        isChild: false,
      );
      expect(disabled.evictedEntries, 0);
      expect(await cache.lookup(ming), isNotNull);
    });

    test('设备级压缩淘汰未保留条目，跳过在播与保留项并报告剩余超出', () async {
      const chunk = 600 * 1024;
      final normal = await put(
        cache,
        'https://a.example.com/dev-normal.ts',
        List<int>.filled(chunk, 1),
        owner: 'jia',
      );
      final pinned = await put(
        cache,
        'https://a.example.com/dev-pinned.ts',
        List<int>.filled(chunk, 2),
        owner: 'ming',
      );
      cache.pinKey(pinned);
      final retained = await put(
        cache,
        'https://a.example.com/dev-retained.ts',
        List<int>.filled(chunk, 3),
        owner: 'ming',
      );
      await cache.retainKey(retained);
      await cache.lookup(normal);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await cache.lookup(pinned);
      await cache.lookup(retained);
      final result = await cache.compressDeviceToQuota(
        quotaMb: 1,
        actingMemberId: 'jia',
        isChild: false,
      );
      expect(result.deviceLevel, isTrue);
      expect(result.rejected, isFalse);
      expect(result.evictedEntries, 1);
      expect(result.reclaimedBytes, chunk);
      expect(result.remainingBytes, chunk * 2);
      expect(result.excessRemainingBytes, chunk * 2 - 1024 * 1024);
      expect(await cache.lookup(normal), isNull);
      expect(await cache.lookup(pinned), isNotNull);
      expect(await cache.lookup(retained), isNotNull);
    });
  });

  group('转离线保护：不覆盖用户已有文件、校验/登记失败无残留', () {
    test('目标已存在时拒绝覆盖并保留原文件；成员归属复核', () async {
      final data = List<int>.generate(96, (i) => (i * 7) % 251);
      final key = await put(
        cache,
        'https://a.example.com/protect.mp4',
        data,
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final downloads = Directory(p.join(dir.path, 'downloads'));
      await downloads.create(recursive: true);
      final target = p.join(downloads.path, 'user-existing.mp4');
      const userBytes = [9, 9, 9, 9];
      await File(target).writeAsBytes(userBytes);

      final blocked = await cache.convertToOffline(
        key: key,
        targetPath: target,
        memberId: 'jia',
      );
      expect(blocked.ok, isFalse);
      expect(blocked.failure, 'targetExists');
      expect(await File(target).readAsBytes(), userBytes);
      final leftovers = await downloads
          .list()
          .where((e) => e.path.contains('.part'))
          .toList();
      expect(leftovers, isEmpty);
      var meta = await readMeta(key);
      expect(meta['retained'], isNot(true));
      expect(meta['localCopy'], isNull);

      // 其他成员不能转换该条目；共享条目由转换成员认领。
      final otherTarget = p.join(downloads.path, 'other.mp4');
      final mismatch = await cache.convertToOffline(
        key: key,
        targetPath: otherTarget,
        memberId: 'ming',
      );
      expect(mismatch.ok, isFalse);
      expect(mismatch.failure, 'ownerMismatch');
      expect(File(otherTarget).existsSync(), isFalse);

      final sharedKey = await put(
        cache,
        'https://a.example.com/shared-convert.mp4',
        data,
        persistable: true,
        wholeResource: true,
      );
      final sharedTarget = p.join(downloads.path, 'shared.mp4');
      final claimed = await cache.convertToOffline(
        key: sharedKey,
        targetPath: sharedTarget,
        memberId: 'ming',
      );
      expect(claimed.ok, isTrue, reason: claimed.message);
      meta = await readMeta(sharedKey);
      expect(meta['owner'], 'ming');
      expect(meta['localCopy'], sharedTarget);
      expect(await File(sharedTarget).readAsBytes(), data);
    });

    test('校验失败、元数据写入失败不留目标文件与临时文件', () async {
      final data = List<int>.generate(80, (i) => i % 251);
      final key = await put(
        cache,
        'https://a.example.com/bad.mp4',
        data,
        persistable: true,
        wholeResource: true,
        owner: 'jia',
      );
      final downloads = Directory(p.join(dir.path, 'downloads'));
      await downloads.create(recursive: true);
      // 篡改缓存文件内容（同长度），使复制后 SHA 校验失败。
      final corrupted = List<int>.from(data);
      corrupted[0] = (corrupted[0] + 1) % 251;
      await (await entryFile(key)).writeAsBytes(corrupted);
      final target = p.join(downloads.path, 'verify-fail.mp4');
      final verifyFailed = await cache.convertToOffline(
        key: key,
        targetPath: target,
        memberId: 'jia',
      );
      expect(verifyFailed.ok, isFalse);
      expect(verifyFailed.failure, 'verifyFailed');
      expect(File(target).existsSync(), isFalse);
      expect(
        await downloads.list().where((e) => e.path.contains('.part')).toList(),
        isEmpty,
      );

      // 恢复正确内容；把元数据文件设为只读，模拟登记元数据失败。
      await (await entryFile(key)).writeAsBytes(data);
      final metaPath = (await metaFile(key)).path;
      if (Platform.isWindows) {
        final r = Process.runSync('attrib', ['+R', metaPath]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      } else {
        final r = Process.runSync('chmod', ['444', metaPath]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }
      final metaTarget = p.join(downloads.path, 'meta-fail.mp4');
      CacheOfflineConversion metaFailed;
      try {
        metaFailed = await cache.convertToOffline(
          key: key,
          targetPath: metaTarget,
          memberId: 'jia',
        );
      } finally {
        if (Platform.isWindows) {
          Process.runSync('attrib', ['-R', metaPath]);
        } else {
          Process.runSync('chmod', ['644', metaPath]);
        }
      }
      expect(metaFailed.ok, isFalse);
      expect(metaFailed.failure, 'metaFailed');
      expect(File(metaTarget).existsSync(), isFalse);
      expect(
        await downloads.list().where((e) => e.path.contains('.part')).toList(),
        isEmpty,
      );
      // 原缓存文件仍完好。
      expect(await (await entryFile(key)).readAsBytes(), data);
    });
  });
}
