// MISA-06-01 B 证据：缓存成员归属/保留/本地副本分离、按范围清理与设备级清理。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:path/path.dart' as p;

Future<String> _put(
  StreamDiskCache cache,
  String url,
  int size, {
  String owner = '',
  bool persistable = true,
  bool wholeResource = true,
}) async {
  final key = StreamDiskCache.keyOf(url);
  final data = List<int>.generate(size, (i) => (i * 3 + 7) % 251);
  final writer = await cache.open(
    key,
    contentType: 'video/mp4',
    length: data.length,
    persistable: persistable,
    wholeResource: wholeResource,
    owner: owner,
  );
  writer!.add(data);
  await writer.commit();
  return key;
}

Future<String> _sha(File file) async {
  final bytes = await file.readAsBytes();
  return sha256Hex(bytes);
}

void main() {
  test('generate cache-scope evidence', () async {
    final outDir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
    if (outDir == null || outDir.isEmpty) return;
    final dir = await Directory.systemTemp.createTemp('misa_cache_ev_');
    final offlineDir = Directory(p.join(dir.path, 'offline'));
    await offlineDir.create(recursive: true);
    final cache = StreamDiskCache(
      dir: dir.path,
      enabled: () => true,
      limitMb: () => 1024,
    );
    final jiaA = await _put(
      cache,
      'https://a.example.com/jia-a.mp4',
      1000,
      owner: 'jia',
    );
    final jiaB = await _put(
      cache,
      'https://a.example.com/jia-b.mp4',
      500,
      owner: 'jia',
    );
    final jiaRetained = await _put(
      cache,
      'https://a.example.com/jia-ret.mp4',
      1200,
      owner: 'jia',
    );
    final jiaPinned = await _put(
      cache,
      'https://a.example.com/jia-pin.mp4',
      1400,
      owner: 'jia',
    );
    final ming = await _put(
      cache,
      'https://a.example.com/ming.mp4',
      1600,
      owner: 'ming',
    );
    final shared = await _put(cache, 'https://a.example.com/shared.mp4', 1800);
    final legacy = await _put(
      cache,
      'https://a.example.com/legacy.mp4',
      2000,
      owner: 'jia',
    );
    final legacyMeta = File(
      p.join(dir.path, legacy.substring(0, 2), '$legacy.json'),
    );
    final rawMeta = jsonDecode(await legacyMeta.readAsString());
    final metaMap = Map<String, dynamic>.from(rawMeta as Map);
    metaMap['owner'] = p.join(offlineDir.path, 'legacy-original.mp4');
    await legacyMeta.writeAsString(jsonEncode(metaMap));

    await cache.retainKey(jiaRetained);
    cache.pinKey(jiaPinned);
    final migration = await cache.migrateLegacyMetadata();
    final migrationAgain = await cache.migrateLegacyMetadata();
    final entriesBefore = await cache.entries();

    // 转离线：不覆盖已存在目标；成功时写 localCopy 不覆盖成员归属。
    final existingTarget = File(p.join(offlineDir.path, 'existing.mp4'));
    await existingTarget.writeAsBytes([9, 8, 7, 6]);
    final existingSha = await _sha(existingTarget);
    final conversionBlocked = await cache.convertToOffline(
      key: jiaA,
      targetPath: existingTarget.path,
      memberId: 'jia',
    );
    final blockedTargetSha = await _sha(existingTarget);
    final offlineTarget = p.join(offlineDir.path, 'jia-a-offline.mp4');
    final conversionOk = await cache.convertToOffline(
      key: jiaA,
      targetPath: offlineTarget,
      memberId: 'jia',
    );
    final convertedEntry = (await cache.entries()).firstWhere(
      (e) => e.key == jiaA,
    );
    final offlineSha = await _sha(File(offlineTarget));

    // 其他成员/保留/共享/在播/待确认条目摘要基线。
    final mingFile = File(p.join(dir.path, ming.substring(0, 2), ming));
    final mingShaBefore = await _sha(mingFile);
    final retainedFile = File(
      p.join(dir.path, jiaRetained.substring(0, 2), jiaRetained),
    );
    final retainedShaBefore = await _sha(retainedFile);

    final preview = await cache.previewMemberClear('jia');
    final memberClear = await cache.clearMemberEntries(
      'jia',
      actingMemberId: 'jia',
      expected: preview.expectations,
    );
    final entriesAfterMember = await cache.entries();
    final mingShaAfterMember = await _sha(mingFile);

    // 设备级清理：需显式包含待确认旧条目；保留/在播不动。
    final devicePreview = await cache.previewDeviceClear(
      actingMemberId: 'jia',
      isChild: false,
      includeRetained: false,
      includeUncertain: false,
    );
    final deviceClear = await cache.clearDeviceEntries(
      actingMemberId: 'jia',
      isChild: false,
      includeRetained: false,
      includeUncertain: false,
      expected: devicePreview.expectations,
    );
    final entriesAfterDevice = await cache.entries();

    // 重启后重新扫描同一目录：剩余条目与归属一致。
    final restarted = StreamDiskCache(
      dir: dir.path,
      enabled: () => true,
      limitMb: () => 1024,
    );
    final entriesAfterRestart = await restarted.entries();
    final mingClearedByDevice = !mingFile.existsSync();
    final retainedShaAfter = await _sha(retainedFile);
    final blockedTargetShaAfter = await _sha(existingTarget);

    Map<String, dynamic> entryJson(StreamCacheEntryInfo e) => {
      'key': e.key,
      'owner': e.owner,
      'ownerUncertain': e.ownerUncertain,
      'retained': e.retained,
      'pinned': e.pinned,
      'sizeBytes': e.sizeBytes,
      'hasLocalCopy': e.localCopy.isNotEmpty,
      'convertible': e.convertible,
    };

    final payload = <String, dynamic>{
      'round': 'MISA-06-01',
      'role': 'B',
      'scenario': 'cache-ownership-scope-cleanup',
      'migration': migration,
      'migrationSecondRun': migrationAgain,
      'entriesBefore': [for (final e in entriesBefore) entryJson(e)],
      'conversion': {
        'targetExistsBlocked': conversionBlocked.toJson(),
        'targetExistsBlockedNoOverwrite':
            !conversionBlocked.ok &&
            conversionBlocked.failure == 'targetExists',
        'existingTargetUnchanged':
            existingSha == blockedTargetSha &&
            blockedTargetSha == blockedTargetShaAfter,
        'ok': conversionOk.toJson(),
        'convertedRetained': convertedEntry.retained,
        'offlineCopyShaMatchesCache': offlineSha == convertedEntry.sha256,
        'convertedMeta': entryJson(convertedEntry),
        'noPartLeftovers': !offlineDir.listSync().any(
          (f) => f.path.endsWith('.part'),
        ),
      },
      'memberClear': {
        'preview': preview.toJson(),
        'result': memberClear.toJson(),
        'entriesAfter': [for (final e in entriesAfterMember) entryJson(e)],
        'otherMemberFileUnchanged': mingShaBefore == mingShaAfterMember,
        'retainedFileUnchanged': retainedShaBefore == retainedShaAfter,
      },
      'deviceClear': {
        'preview': devicePreview.toJson(),
        'result': deviceClear.toJson(),
        'entriesAfter': [for (final e in entriesAfterDevice) entryJson(e)],
      },
      'restart': {
        'entriesAfterRestart': [
          for (final e in entriesAfterRestart) entryJson(e),
        ],
        'remainingKeys': [for (final e in entriesAfterRestart) e.key],
      },
      'safety': {
        'otherMemberUntouchedByMemberClear': entriesAfterMember.any(
          (e) => e.key == ming,
        ),
        'otherMemberClearedByDeviceScope': mingClearedByDevice,
        'sharedUntouchedByMemberClear': entriesAfterMember.any(
          (e) => e.key == shared,
        ),
        'memberOwnedUnretainedCleared': !entriesAfterMember.any(
          (e) => e.key == jiaB,
        ),
        'sharedClearedByDeviceScope': !entriesAfterRestart.any(
          (e) => e.key == shared,
        ),
        'retainedUntouched': entriesAfterRestart.any(
          (e) => e.key == jiaRetained,
        ),
        'uncertainUntouchedByDefault': entriesAfterRestart.any(
          (e) => e.key == legacy && e.ownerUncertain,
        ),
      },
      'limits': {
        'realDiskCache': true,
        'note': '真实临时目录文件读写；未接真实播放器/中继整片判定（由 A 接线）。',
      },
      'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    final out = Directory(outDir);
    await out.create(recursive: true);
    await File(p.join(out.path, 'cache-scope-evidence.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    await dir.delete(recursive: true);
  });
}
