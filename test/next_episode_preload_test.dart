import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/services/player/next_episode_preload.dart';
import 'package:kniephos/services/relay/local_relay.dart';

void main() {
  test('预加载默认关闭，开启后在 80% 至播放结束前触发', () {
    final settings = PlayerSettings.fromJson({});
    expect(settings.preloadNext, isFalse);
    expect(
      PlayerSettings.fromJson(settings.copyWith(preloadNext: true).toJson())
          .preloadNext,
      isTrue,
    );
    bool due(int pos) => NextEpisodePreload.due(
      Duration(seconds: pos),
      const Duration(seconds: 100),
    );
    expect(due(79), isFalse);
    expect(due(80), isTrue);
    expect(due(100), isFalse);
    expect(NextEpisodePreload.due(Duration.zero, Duration.zero), isFalse);
  });

  test('经本机中继只预取首片一次，播放时命中磁盘缓存，跳过直播', () async {
    final root = await Directory.systemTemp.createTemp('misa-preload');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final relay = LocalRelay.instance;
    final task = NextEpisodePreload();
    final requests = <String>[];
    final base = 'http://127.0.0.1:${server.port}';
    final client = HttpClient();
    addTearDown(() async {
      task.reset();
      client.close(force: true);
      await relay.stop();
      await server.close(force: true);
      await root.delete(recursive: true);
    });
    server.listen((req) async {
      final path = req.uri.path;
      requests.add(path);
      if (path.endsWith('.m3u8')) {
        req.response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        req.response.write('#EXTM3U\n#EXTINF:5,\none.ts\n#EXTINF:5,\ntwo.ts\n');
        if (path == '/vod.m3u8') req.response.write('#EXT-X-ENDLIST\n');
      } else {
        req.response.headers.contentType = ContentType('video', 'mp2t');
        req.response.contentLength = 4;
        req.response.add([1, 2, 3, 4]);
      }
      await req.response.close();
    });
    await relay.start(
      fileRoot: root.path,
      driveTokens: () => {},
      rules: () => [],
      purifyEnabled: () => false,
      cacheDir: () => root.path,
      cacheEnabled: () => true,
    );
    await task.start('$base/live.m3u8');
    expect(requests, ['/live.m3u8']);
    task.reset();
    await task.start('$base/vod.m3u8');
    await task.start('$base/vod.m3u8');
    expect(requests, ['/live.m3u8', '/vod.m3u8', '/one.ts']);
    for (var i = 0; i < 50 && await relay.streamCacheEntryCount() == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final req = await client.getUrl(Uri.parse(relay.playUrl('$base/one.ts')));
    final res = await req.close();
    expect(await res.expand((chunk) => chunk).toList(), [1, 2, 3, 4]);
    expect(requests.where((path) => path == '/one.ts'), hasLength(1));
  });
}
