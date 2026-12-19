import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('misa_cache_');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  StreamDiskCache newCache({int limitMb = 1024}) => StreamDiskCache(
    dir: dir.path,
    enabled: () => true,
    limitMb: () => limitMb,
  );

  Future<StreamCacheWriter> put(
    StreamDiskCache cache,
    String key,
    List<int> bytes, {
    bool persistable = true,
    bool wholeResource = false,
    String contentType = 'video/mp2t',
    String reason = '',
    bool commit = true,
  }) async {
    final writer = await cache.open(
      key,
      contentType: contentType,
      length: bytes.length,
      persistable: persistable,
      notPersistableReason: reason,
      wholeResource: wholeResource,
    );
    expect(writer, isNotNull);
    writer!.add(bytes);
    if (commit) await writer.commit();
    return writer;
  }

  test('写入完整长度并记录 SHA-256；截短不提交', () async {
    final cache = newCache();
    final data = List<int>.generate(128, (i) => i);
    final key = StreamDiskCache.keyOf('https://a.example.com/seg0.ts');
    final writer = await put(cache, key, data);
    expect(writer.committed, isTrue);
    expect(writer.failure, isEmpty);
    final entry = await cache.lookup(key);
    expect(entry, isNotNull);
    expect(entry!.length, 128);
    expect(entry.sha256, sha256Hex(data));
    expect(entry.retained, isFalse);
    final info = (await cache.entries()).single;
    expect(info.complete, isTrue);
    expect(info.persistable, isTrue);
    // 分片（video/mp2t）即使完整也不可转为整集离线副本。
    expect(info.convertible, isFalse);
    expect(info.wholeResource, isFalse);
    expect(info.notConvertibleReason, contains('分片'));
    expect(info.sha256, sha256Hex(data));

    final shortKey = StreamDiskCache.keyOf('https://a.example.com/short.ts');
    final shortWriter = await cache.open(
      shortKey,
      contentType: 'video/mp2t',
      length: 20,
    );
    shortWriter!.add(List<int>.filled(10, 1));
    await shortWriter.commit();
    expect(shortWriter.committed, isFalse);
    expect(shortWriter.failure, 'incomplete');
    expect(await cache.lookup(shortKey), isNull);
    expect(await cache.entryCount(), 1);
  });

  test('不可保留的直播/受限流缓存不能转离线并说明原因', () async {
    final cache = newCache();
    final key = StreamDiskCache.keyOf('https://a.example.com/live.ts');
    final data = List<int>.filled(64, 8);
    await put(cache, key, data, persistable: false, reason: '直播流不可保留');
    final info = (await cache.entries()).single;
    expect(info.complete, isTrue);
    expect(info.persistable, isFalse);
    expect(info.notPersistableReason, '直播流不可保留');
    expect(info.convertible, isFalse);
    final target = p.join(dir.path, 'downloads', 'live.ts');
    final result = await cache.convertToOffline(key: key, targetPath: target);
    expect(result.ok, isFalse);
    expect(result.failure, 'notPersistable');
    expect(result.message, contains('直播流不可保留'));
    expect(await File(target).exists(), isFalse);
  });

  test('完整且可保留的缓存可转离线副本并校验摘要、保留原缓存', () async {
    final cache = newCache();
    final key = StreamDiskCache.keyOf('https://a.example.com/full.mp4');
    final data = List<int>.generate(256, (i) => (i * 5) % 251);
    await put(cache, key, data, contentType: 'video/mp4', wholeResource: true);
    final target = p.join(dir.path, 'downloads', 'offline.mp4');
    final result = await cache.convertToOffline(key: key, targetPath: target);
    expect(result.ok, isTrue);
    expect(result.bytes, data.length);
    expect(result.sha256, sha256Hex(data));
    expect(await File(target).readAsBytes(), data);
    expect(await File('$target.part').exists(), isFalse);
    expect(cache.isRetained(key), isTrue);
    final info = (await cache.entries()).single;
    expect(info.retained, isTrue);

    // 重启后保留标记仍在。
    final restarted = newCache();
    final restartedEntries = await restarted.entries();
    expect(restartedEntries.single.retained, isTrue);
    expect(restarted.retainedKeys, contains(key));

    // 不存在的条目无法转换。
    final missing = await restarted.convertToOffline(
      key: StreamDiskCache.keyOf('https://a.example.com/missing.ts'),
      targetPath: p.join(dir.path, 'downloads', 'missing.ts'),
    );
    expect(missing.ok, isFalse);
    expect(missing.failure, 'missing');
  });

  test('清缓存保留保留项、固定项、downloads 与外部原片，并报告实际回收字节', () async {
    final cache = newCache();
    final keys = <String>[];
    final sizes = [100, 200, 300, 400];
    for (var i = 0; i < 4; i++) {
      final key = StreamDiskCache.keyOf('https://a.example.com/e$i.ts');
      keys.add(key);
      await put(cache, key, List<int>.filled(sizes[i], i + 1));
    }
    expect(await cache.totalBytes(), 1000);
    expect(await cache.retainKey(keys[0]), isTrue);
    cache.pinKey(keys[1]);
    await cache.lookup(keys[2]);
    final downloadsDir = Directory(p.join(dir.path, 'downloads'));
    await downloadsDir.create(recursive: true);
    final offlineFile = File(p.join(downloadsDir.path, 'kept.mp4'));
    await offlineFile.writeAsBytes(List<int>.filled(77, 9));
    final external = File(p.join(dir.path, 'external-original.mp4'));
    await external.writeAsBytes(List<int>.filled(55, 7));
    expect(
      (await cache.entries()).map((e) => e.key),
      isNot(contains('external-original.mp4')),
    );

    final reclaimed = await cache.clearWithResult();
    expect(reclaimed, 700);
    expect(await cache.totalBytes(), 300);
    expect(await cache.entryCount(), 2);
    expect(await cache.lookup(keys[0]), isNotNull);
    expect(await cache.lookup(keys[1]), isNotNull);
    expect(await cache.lookup(keys[2]), isNull);
    expect(await cache.lookup(keys[3]), isNull);
    expect(await offlineFile.exists(), isTrue);
    expect(await external.exists(), isTrue);

    // 取消固定后清缓存可删；保留项仍保留。
    cache.unpinKey(keys[1]);
    final reclaimed2 = await cache.clearWithResult();
    expect(reclaimed2, 200);
    expect(await cache.totalBytes(), 100);
    expect(await cache.lookup(keys[0]), isNotNull);
    expect(await cache.lookup(keys[1]), isNull);
    expect(await offlineFile.exists(), isTrue);
    expect(await external.exists(), isTrue);

    // 取消保留后才会被清。
    await cache.releaseKey(keys[0]);
    final reclaimed3 = await cache.clearWithResult();
    expect(reclaimed3, 100);
    expect(await cache.totalBytes(), 0);
    expect(await offlineFile.exists(), isTrue);
    expect(await external.exists(), isTrue);
  });

  test('配额压缩只淘汰未固定/未保留条目并返回实际回收字节', () async {
    var limitMb = 10;
    final cache = StreamDiskCache(
      dir: dir.path,
      enabled: () => true,
      limitMb: () => limitMb,
    );
    const chunk = 400 * 1024;
    final a = StreamDiskCache.keyOf('https://a.example.com/a.ts');
    final b = StreamDiskCache.keyOf('https://a.example.com/b.ts');
    final c = StreamDiskCache.keyOf('https://a.example.com/c.ts');
    await put(cache, a, List<int>.filled(chunk, 1));
    await put(cache, b, List<int>.filled(chunk, 2));
    await put(cache, c, List<int>.filled(chunk, 3));
    expect(await cache.totalBytes(), chunk * 3);
    await cache.retainKey(c);
    cache.pinKey(b);
    await cache.lookup(b);
    await cache.lookup(c);
    limitMb = 1;

    final result = await cache.compressToQuota(quotaMb: 1);
    expect(result.evictedEntries, 1);
    expect(result.reclaimedBytes, chunk);
    expect(result.remainingBytes, chunk * 2);
    expect(await cache.lookup(a), isNull);
    expect(await cache.lookup(b), isNotNull);
    expect(await cache.lookup(c), isNotNull);
    expect(
      await File(p.join(dir.path, a.substring(0, 2), a)).exists(),
      isFalse,
    );
  });

  test('受保护条目占满时压缩停止，不误删保留项/固定项', () async {
    var limitMb = 10;
    final cache = StreamDiskCache(
      dir: dir.path,
      enabled: () => true,
      limitMb: () => limitMb,
    );
    const chunk = 700 * 1024;
    final a = StreamDiskCache.keyOf('https://a.example.com/a.ts');
    final b = StreamDiskCache.keyOf('https://a.example.com/b.ts');
    await put(cache, a, List<int>.filled(chunk, 1));
    await put(cache, b, List<int>.filled(chunk, 2));
    await cache.retainKey(a);
    cache.pinKey(b);
    limitMb = 1;
    final result = await cache.compressToQuota(quotaMb: 1);
    expect(result.evictedEntries, 0);
    expect(result.reclaimedBytes, 0);
    expect(result.remainingBytes, chunk * 2);
    expect(await cache.lookup(a), isNotNull);
    expect(await cache.lookup(b), isNotNull);
  });

  test('写入新分片触发 LRU 淘汰时跳过保留项', () async {
    final cache = newCache(limitMb: 1);
    const big = 600 * 1024;
    final retainedKey = StreamDiskCache.keyOf('https://a.example.com/keep.ts');
    final normalKey = StreamDiskCache.keyOf('https://a.example.com/normal.ts');
    final newKey = StreamDiskCache.keyOf('https://a.example.com/new.ts');
    await put(cache, retainedKey, List<int>.filled(big, 1));
    await cache.retainKey(retainedKey);
    await put(cache, normalKey, List<int>.filled(big, 2));
    // 超限但只有保留项可淘汰 → 保留项不动。
    expect(await cache.lookup(retainedKey), isNotNull);
    expect(await cache.lookup(normalKey), isNotNull);
    await put(cache, newKey, List<int>.filled(200 * 1024, 3));
    final normalFile = File(
      p.join(dir.path, normalKey.substring(0, 2), normalKey),
    );
    for (var i = 0; i < 50 && await normalFile.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(await normalFile.exists(), isFalse);
    expect(await cache.lookup(retainedKey), isNotNull);
    expect(await cache.lookup(newKey), isNotNull);
    expect(await cache.lookup(normalKey), isNull);
    final info = await cache.entries();
    expect(info.any((e) => e.key == retainedKey && e.retained), isTrue);
  });

  test('单条删除尊重保留/固定；取消后可删并返回回收字节', () async {
    final cache = newCache();
    final key = StreamDiskCache.keyOf('https://a.example.com/one.ts');
    await put(cache, key, List<int>.filled(90, 4));
    await cache.retainKey(key);
    expect(await cache.removeEntry(key), 0);
    expect(await cache.lookup(key), isNotNull);
    cache.pinKey(key);
    await cache.releaseKey(key);
    expect(await cache.removeEntry(key), 0);
    cache.unpinKey(key);
    expect(await cache.removeEntry(key), 90);
    expect(await cache.lookup(key), isNull);
  });
}
