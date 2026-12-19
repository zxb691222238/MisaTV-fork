// MISA-06-01 B：预取取消后恢复、尝试记录、同资源去重、显式关闭与预算累计。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/player/next_episode_preload.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:shared_preferences/shared_preferences.dart';

PrefetchEnvironment _env({
  bool playing = true,
  bool stalled = false,
  bool allowed = true,
  bool platform = true,
  String network = 'wifi',
  int? free = 1024 * 1024 * 1024,
  int? traffic = 0,
  String? workId = 'w1',
  String? episodeToken = 'S-E1',
}) => PrefetchEnvironment(
  isPlaying: playing,
  isStalled: stalled,
  memberAllowed: allowed,
  platformSupportsPrefetch: platform,
  networkType: network,
  freeBytes: free,
  trafficUsedBytes: traffic,
  activeWorkId: workId,
  activeEpisodeToken: episodeToken,
);

const _next = PrefetchSettings(mode: PrefetchMode.next);
const _nextTwo = PrefetchSettings(mode: PrefetchMode.nextTwo);

final Map<String, dynamic> _evidence = <String, dynamic>{};

void main() {
  group('预取控制器：取消后恢复与尝试记录', () {
    late Directory root;
    late HttpServer server;
    late List<String> requests;
    late String base;
    var slowPlaylist = false;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('misa_prefetch_restart_');
      requests = <String>[];
      slowPlaylist = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        final path = req.uri.path;
        requests.add(path);
        try {
          if (path.endsWith('.m3u8')) {
            if (slowPlaylist) {
              await Future<void>.delayed(const Duration(milliseconds: 400));
            }
            req.response.headers.contentType = ContentType(
              'application',
              'vnd.apple.mpegurl',
            );
            final name = path.replaceFirst('/', '').replaceFirst('.m3u8', '');
            req.response.write(
              '#EXTM3U\n#EXTINF:5,\n$name-seg.ts\n#EXT-X-ENDLIST\n',
            );
          } else if (path.endsWith('.ts')) {
            req.response.headers.contentType = ContentType('video', 'mp2t');
            req.response.contentLength = 4;
            req.response.add([1, 2, 3, 4]);
          } else {
            req.response.statusCode = 404;
          }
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
        cacheEnabled: () => true,
      );
    });

    tearDown(() async {
      await LocalRelay.instance.stop();
      await server.close(force: true);
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    });

    PrefetchEpisodeTarget target(String workId, String token, String path) =>
        PrefetchEpisodeTarget(
          workId: workId,
          episodeToken: token,
          url: '$base/$path.m3u8',
        );

    test('卡顿取消后同集 startEpisode 解除取消；已尝试资源不重复请求（非无限重试）', () async {
      final controller = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      // 卡顿取消：禁止后续请求。
      expect(controller.updateEnvironment(_env(stalled: true)), isTrue);
      expect(controller.isCanceled, isTrue);
      final canceled = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(stalled: true),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(canceled.single.decision.reason, PrefetchSkipReason.canceled);
      expect(requests, isEmpty);

      // 同集恢复：startEpisode 解除取消（A 在打开剧集时先 cancel 再 startEpisode）。
      controller.startEpisode(workId: 'w1', episodeToken: 'S-E1');
      expect(controller.isCanceled, isFalse);
      final outcomes = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(outcomes.single.ok, isTrue);
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);

      // 再次取消再恢复：同一集已尝试 → 不重复请求，不无限重试。
      controller.cancel();
      controller.startEpisode(workId: 'w1', episodeToken: 'S-E1');
      expect(controller.isCanceled, isFalse);
      final again = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(again.single.decision.reason, PrefetchSkipReason.alreadyAttempted);
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      expect(controller.hasAttempted('w1', 'S-E2'), isTrue);
      _evidence['cancelThenResume'] = {
        'requests': List<String>.from(requests),
        'hasAttempted': controller.hasAttempted('w1', 'S-E2'),
        'stats': controller.stats.toJson(),
      };
      controller.dispose();
    });

    test('在途取消后重启：已发起的集记为已尝试，后续集可继续预取', () async {
      slowPlaylist = true;
      final controller = PrefetchController(settings: _nextTwo)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final future = controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      for (var i = 0; i < 50 && requests.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(requests, ['/vod1.m3u8']);
      controller.cancel();
      final outcomes = await future;
      expect(outcomes.first.decision.allowed, isTrue);
      expect(outcomes.first.started, isTrue);
      expect(outcomes.first.ok, isFalse);
      expect(outcomes.first.failure, 'canceled');
      expect(controller.hasAttempted('w1', 'S-E2'), isTrue);
      // 取消后恢复同一集：已尝试的 E2 不重复请求；E3 未尝试可预取。
      slowPlaylist = false;
      controller.startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final resumed = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(
        resumed.first.decision.reason,
        PrefetchSkipReason.alreadyAttempted,
      );
      // E2 已在尝试集合中，E3 作为下一个可预取目标。
      final next = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 1,
        episodeCount: 3,
      );
      expect(next.single.ok, isTrue);
      expect(requests, ['/vod1.m3u8', '/vod2.m3u8', '/vod2-seg.ts']);
      // 取消中的尝试记录：流量/请求按实际发生统计，取消不算命中；
      // 已发起但被取消的集计入 started 但不计 partial。
      expect(controller.stats.attempts.length, greaterThanOrEqualTo(3));
      expect(controller.stats.episodesStarted, 2);
      expect(controller.stats.episodesPartial, 1);
      expect(controller.stats.misses, 1);
      _evidence['inFlightCancelThenRestart'] = {
        'requests': List<String>.from(requests),
        'stats': controller.stats.toJson(),
      };
      controller.dispose();
    });

    test('不同集指向同一资源地址时不重复请求', () async {
      final controller = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final first = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 4,
      );
      expect(first.single.ok, isTrue);
      final second = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E3', 'vod1')],
        env: _env(),
        currentIndex: 1,
        episodeCount: 4,
      );
      expect(
        second.single.decision.reason,
        PrefetchSkipReason.alreadyAttempted,
      );
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      controller.dispose();
    });

    test('尝试记录与统计输出：含跳过/成功，不含地址', () async {
      final controller = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(network: 'unknown'),
        currentIndex: 0,
        episodeCount: 3,
      );
      await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      final json = controller.stats.toJson();
      final attempts = json['attempts'] as List;
      expect(attempts.length, 2);
      expect(attempts[0]['decision'], 'networkUnknown');
      expect(attempts[0]['started'], isFalse);
      expect(attempts[1]['decision'], 'none');
      expect(attempts[1]['started'], isTrue);
      expect(attempts[1]['firstSegmentFetched'], isTrue);
      expect(attempts[1]['bytesFetched'], 4);
      expect(attempts[1]['requests'], 2);
      final encoded = jsonEncode(json);
      expect(encoded.contains('vod1'), isFalse);
      expect(encoded.contains('127.0.0.1'), isFalse);
      expect(controller.stats.prefetchTrafficBytes, 4);
      expect(controller.stats.prefetchRequests, 2);
      expect(controller.stats.episodesStarted, 1);
      controller.dispose();
    });

    test('预算累计语义：入参流量为调用时刻已统计值，本次消耗内部累加不双计', () async {
      const limit = 1024 * 1024;
      final controller = PrefetchController(
        settings: _nextTwo.copyWith(
          estimatedSegmentBytes: 2,
          trafficLimitMb: 1,
        ),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      // 第 1 次调用：宿主已统计流量 = 上限 - 4，两集预估 4B 恰好可用；
      // 第 1 集实际 4B 后第 2 集无余量。
      final first = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(traffic: limit - 4),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(first.length, 2);
      expect(first[0].ok, isTrue);
      expect(first[1].decision.reason, PrefetchSkipReason.trafficInsufficient);
      expect(controller.stats.prefetchTrafficBytes, 4);
      // 第 2 次调用：宿主把此前预取计入 trafficUsedBytes（= stats 值），
      // 控制器不再额外叠加 stats，只叠加本次调用新消耗。
      requests.clear();
      final second = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E3', 'vod2')],
        env: _env(traffic: controller.stats.prefetchTrafficBytes),
        currentIndex: 1,
        episodeCount: 3,
      );
      expect(second.single.ok, isTrue);
      expect(controller.stats.prefetchTrafficBytes, 8);
      expect(requests, ['/vod2.m3u8', '/vod2-seg.ts']);
      _evidence['budgetAccumulation'] = {
        'first': [for (final o in first) o.toJson()],
        'second': [for (final o in second) o.toJson()],
        'prefetchTrafficBytes': controller.stats.prefetchTrafficBytes,
      };
      controller.dispose();
    });
  });

  tearDownAll(() async {
    final dir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final out = Directory(dir);
    await out.create(recursive: true);
    await File('${out.path}/prefetch-restart-evidence.json').writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'round': 'MISA-06-01',
        'role': 'B',
        'scenario': 'prefetch-cancel-resume-attempts-budget',
        'fixture': 'local-http-hls-4B-first-segment',
        'scenarios': _evidence,
        'note': '本机回环夹具；未测真实带宽/首帧，不填写估计值；PlayerPage 接线由 A 负责。',
        'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  });

  group('预取设置：显式关闭不被旧开关迁移覆盖', () {
    test('已保存显式关闭时 load/migrateLegacy 不越过新设置', () async {
      SharedPreferences.setMockInitialValues({});
      final store = DownloadSettingsStore();
      const explicitOff = DownloadSettings(prefetch: PrefetchSettings());
      await store.save('jia', explicitOff);
      final loaded = await store.load('jia', legacyPreloadNext: true);
      expect(loaded.prefetch.mode, PrefetchMode.off);
      final migrated = await store.migrateLegacy(
        'jia',
        legacyPreloadNext: true,
      );
      expect(migrated.prefetch.mode, PrefetchMode.off);
      // 新成员没有新设置时才按旧开关迁移。
      final fresh = await store.load('ming', legacyPreloadNext: true);
      expect(fresh.prefetch.mode, PrefetchMode.next);
      final savedAgain = await store.load('ming');
      expect(savedAgain.prefetch.mode, PrefetchMode.next);
    });
  });
}
