// MISA-05-02 A4：中继边播缓存只在完整视频响应上标记可转离线，并记当前档案；
// HLS 分片/音频等保持不可转换，避免下载页把半截分片当整片。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/playback/cache_download_identity.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';

void main() {
  late HttpServer upstream;
  late Directory root;
  late Directory cacheDir;
  late LocalRelay relay;

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('misa-0502-relay-root-');
    cacheDir = Directory.systemTemp.createTempSync('misa-0502-relay-cache-');
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      final res = request.response;
      List<int> bytes;
      switch (request.uri.path) {
        case '/movie.mp4':
          bytes = List<int>.generate(4096, (i) => i % 251);
          res.headers.contentType = ContentType('video', 'mp4');
        case '/seg.ts':
          bytes = List<int>.generate(512, (i) => i % 191);
          res.headers.contentType = ContentType('video', 'mp2t');
        default:
          res.statusCode = HttpStatus.notFound;
          await res.close();
          return;
      }
      res.contentLength = bytes.length;
      res.add(bytes);
      await res.close();
    });
    relay = LocalRelay.instance;
    await relay.start(
      fileRoot: root.path,
      driveTokens: () => const <String, String>{},
      rules: () => const <dynamic>[],
      purifyEnabled: () => false,
      cacheDir: () => cacheDir.path,
      cacheEnabled: () => true,
      cacheLimitMb: () => 64,
    );
    relay.cacheOwnerProvider = () => 'viewer-a';
  });

  tearDownAll(() async {
    await relay.stop();
    await upstream.close(force: true);
    for (final dir in [root, cacheDir]) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> fetch(String url) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      await response.drain<void>();
    } finally {
      client.close(force: true);
    }
  }

  Future<StreamCacheEntryInfo> waitEntry(String contentType) async {
    for (var i = 0; i < 100; i++) {
      final entries = await relay.streamCache!.entries();
      for (final entry in entries) {
        if (entry.contentType.contains(contentType) && entry.complete) {
          return entry;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('缓存条目未生成：$contentType');
  }

  test('完整 mp4 记 owner 且可转离线，mp2t 分片不可转', () async {
    await fetch(relay.playUrl('http://127.0.0.1:${upstream.port}/movie.mp4'));
    final movie = await waitEntry('video/mp4');
    expect(movie.wholeResource, isTrue);
    expect(movie.persistable, isTrue);
    expect(movie.owner, 'viewer-a');
    expect(movie.convertible, isTrue);
    final identity = cacheEntryDownloadIdentity(
      memberId: 'viewer-a',
      subscriptionId: 'sub1',
      cacheKey: movie.key,
    );
    expect(identity.validate(), isNull);
    expect(identity.memberId, 'viewer-a');
    expect(identity.workId, 'cache|${movie.key}');
    expect(cacheEntryDownloadTitle(movie), startsWith('缓存-'));

    await fetch(relay.playUrl('http://127.0.0.1:${upstream.port}/seg.ts'));
    final segment = await waitEntry('video/mp2t');
    expect(segment.wholeResource, isFalse);
    expect(segment.persistable, isFalse);
    expect(segment.owner, isEmpty);
    expect(segment.convertible, isFalse);
    expect(segment.notConvertibleReason, isNotEmpty);
  });
}
