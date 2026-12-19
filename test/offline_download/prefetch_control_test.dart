import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/player/next_episode_preload.dart';
import 'package:kniephos/services/relay/local_relay.dart';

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

void main() {
  group('预取门控（纯函数）', () {
    test('默认关闭；关闭时不启动', () {
      final d = PrefetchGate.evaluate(
        settings: const PrefetchSettings(),
        env: _env(),
        nextIndex: 1,
        episodeCount: 3,
      );
      expect(d.allowed, isFalse);
      expect(d.reason, PrefetchSkipReason.disabled);
    });

    test('权限/平台/播放/卡顿条件', () {
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(allowed: false),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.memberDisallowed,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(platform: false),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.unsupportedPlatform,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(playing: false),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.notPlaying,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(stalled: true),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.stalled,
      );
    });

    test('仅 Wi-Fi：网络未知/移动网络不启动，以太网允许', () {
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(network: 'unknown'),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.networkUnknown,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(network: 'mobile'),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.networkNotWifi,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(network: 'ethernet'),
          nextIndex: 1,
          episodeCount: 3,
        ).allowed,
        isTrue,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next.copyWith(wifiOnly: false),
          env: _env(network: 'mobile'),
          nextIndex: 1,
          episodeCount: 3,
        ).allowed,
        isTrue,
      );
    });

    test('预算未知保守停止；空间/流量上限生效', () {
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(free: null),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.budgetUnknown,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(traffic: null),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.budgetUnknown,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(free: 1024),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.spaceInsufficient,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(traffic: 200 * 1024 * 1024),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.trafficInsufficient,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next.copyWith(spaceLimitMb: 1),
          env: _env(),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.spaceInsufficient,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next.copyWith(trafficLimitMb: 1),
          env: _env(),
          nextIndex: 1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.trafficInsufficient,
      );
    });

    test('末集没有下一集时不启动', () {
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(),
          nextIndex: 3,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.noNextEpisode,
      );
      expect(
        PrefetchGate.evaluate(
          settings: _next,
          env: _env(),
          nextIndex: -1,
          episodeCount: 3,
        ).reason,
        PrefetchSkipReason.noNextEpisode,
      );
    });
  });

  group('预取控制器（本机中继夹具）', () {
    late Directory root;
    late HttpServer server;
    late List<String> requests;
    late String base;
    var slowPlaylist = false;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('misa_prefetch_ctl_');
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

    test('关闭模式不发起任何请求', () async {
      final controller = PrefetchController(settings: const PrefetchSettings())
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final outcomes = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(outcomes.single.decision.reason, PrefetchSkipReason.disabled);
      expect(requests, isEmpty);
      expect(controller.requestCount, 0);
      expect(controller.stats.prefetchTrafficBytes, 0);
      controller.dispose();
    });

    test('下一集模式只预取首片并标记为部分命中，不标整集可离线', () async {
      final controller = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final outcomes = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(outcomes.length, 1);
      final outcome = outcomes.single;
      expect(outcome.ok, isTrue);
      expect(outcome.firstSegmentFetched, isTrue);
      expect(outcome.partial, isTrue);
      expect(outcome.wholeEpisodeAvailable, isFalse);
      expect(outcome.bytesFetched, 4);
      expect(outcome.requests, 2);
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      expect(controller.stats.prefetchTrafficBytes, 4);
      expect(controller.stats.prefetchRequests, 2);
      expect(controller.stats.episodesStarted, 1);
      expect(controller.stats.episodesPartial, 1);

      // 同一集重复触发不重复请求。
      final again = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(again.single.decision.reason, PrefetchSkipReason.alreadyAttempted);
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      controller.dispose();
    });

    test('后两集模式依次预取两集首片', () async {
      final controller = PrefetchController(settings: _nextTwo)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final outcomes = await controller.prefetchAhead(
        upcoming: [
          target('w1', 'S-E2', 'vod1'),
          target('w1', 'S-E3', 'vod2'),
          target('w1', 'S-E4', 'vod3'),
        ],
        env: _env(),
        currentIndex: 0,
        episodeCount: 4,
      );
      expect(outcomes.length, 2);
      expect(
        outcomes.every((o) => o.ok && o.wholeEpisodeAvailable == false),
        isTrue,
      );
      expect(outcomes.map((o) => o.episodeToken), ['S-E2', 'S-E3']);
      expect(requests, [
        '/vod1.m3u8',
        '/vod1-seg.ts',
        '/vod2.m3u8',
        '/vod2-seg.ts',
      ]);
      expect(controller.stats.episodesStarted, 2);
      controller.dispose();
    });

    test('网络未知/移动/预算未知/末集/权限收回/卡顿都不发起请求', () async {
      Future<void> expectSkip(
        PrefetchEnvironment env, {
        required PrefetchSkipReason reason,
        int currentIndex = 0,
        int episodeCount = 3,
      }) async {
        final controller = PrefetchController(settings: _next)
          ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
        final outcomes = await controller.prefetchAhead(
          upcoming: [target('w1', 'S-E2', 'vod1')],
          env: env,
          currentIndex: currentIndex,
          episodeCount: episodeCount,
        );
        expect(outcomes.single.decision.reason, reason);
        controller.dispose();
      }

      await expectSkip(
        _env(network: 'unknown'),
        reason: PrefetchSkipReason.networkUnknown,
      );
      await expectSkip(
        _env(network: 'mobile'),
        reason: PrefetchSkipReason.networkNotWifi,
      );
      await expectSkip(
        _env(free: null),
        reason: PrefetchSkipReason.budgetUnknown,
      );
      await expectSkip(
        _env(traffic: null),
        reason: PrefetchSkipReason.budgetUnknown,
      );
      await expectSkip(
        _env(free: 100),
        reason: PrefetchSkipReason.spaceInsufficient,
      );
      await expectSkip(
        _env(traffic: 200 * 1024 * 1024),
        reason: PrefetchSkipReason.trafficInsufficient,
      );
      await expectSkip(
        _env(),
        reason: PrefetchSkipReason.noNextEpisode,
        currentIndex: 2,
      );
      await expectSkip(
        _env(allowed: false),
        reason: PrefetchSkipReason.memberDisallowed,
      );
      await expectSkip(_env(stalled: true), reason: PrefetchSkipReason.stalled);
      expect(requests, isEmpty);
    });

    test('卡顿/换剧/换集/禁用连播/权限收回时取消，取消后不新增请求', () async {
      // 卡顿取消
      final stalledCtl = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      expect(stalledCtl.updateEnvironment(_env(stalled: true)), isTrue);
      expect(stalledCtl.isCanceled, isTrue);
      final stalledOutcomes = await stalledCtl.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(stalled: true),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(
        stalledOutcomes.single.decision.reason,
        PrefetchSkipReason.canceled,
      );
      expect(stalledCtl.stats.requestsAfterCancel(stalledCtl.requestCount), 0);
      stalledCtl.dispose();

      // 换剧取消
      final switchCtl = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      expect(
        switchCtl.updateEnvironment(_env(workId: 'w2', episodeToken: 'S-E1')),
        isTrue,
      );
      expect(switchCtl.isCanceled, isTrue);
      switchCtl.dispose();

      // 权限收回取消
      final revokedCtl = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      expect(revokedCtl.updateEnvironment(_env(allowed: false)), isTrue);
      expect(revokedCtl.isCanceled, isTrue);
      revokedCtl.dispose();

      // 禁用连播（设置改为关闭）取消
      final disabledCtl = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      disabledCtl.updateSettings(const PrefetchSettings());
      expect(disabledCtl.isCanceled, isTrue);
      expect(disabledCtl.settings.enabled, isFalse);
      disabledCtl.dispose();

      expect(requests, isEmpty);
    });

    test('在途预取被取消后不继续请求后续分片/剧集', () async {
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
      expect(controller.isCanceled, isTrue);
      expect(controller.stats.requestsAfterCancel(controller.requestCount), 0);
      expect(outcomes.every((o) => !o.ok), isTrue);
      expect(requests.contains('/vod2.m3u8'), isFalse);
      controller.dispose();
    });

    test('一集与两集的总预算分别校验：两集超流量/空间时整次不启动', () async {
      // 单集预估 600KB，流量上限 1MB：一集可预取，两集总预算 1.2MB 超限。
      final one = PrefetchController(
        settings: _next.copyWith(
          estimatedSegmentBytes: 600 * 1024,
          trafficLimitMb: 1,
        ),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final oneOutcomes = await one.requestPrefetch(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(oneOutcomes.single.ok, isTrue);
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      one.dispose();
      requests.clear();

      final twoTraffic = PrefetchController(
        settings: _nextTwo.copyWith(
          estimatedSegmentBytes: 600 * 1024,
          trafficLimitMb: 1,
        ),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final twoTrafficOutcomes = await twoTraffic.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(twoTrafficOutcomes.length, 1);
      expect(
        twoTrafficOutcomes.single.decision.reason,
        PrefetchSkipReason.trafficInsufficient,
      );
      expect(requests, isEmpty);
      expect(twoTraffic.requestCount, 0);
      twoTraffic.dispose();

      // 两集空间不足：剩余 900KB，两集需 1.2MB，整次不启动。
      final twoSpace = PrefetchController(
        settings: _nextTwo.copyWith(estimatedSegmentBytes: 600 * 1024),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final twoSpaceOutcomes = await twoSpace.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(free: 900 * 1024),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(
        twoSpaceOutcomes.single.decision.reason,
        PrefetchSkipReason.spaceInsufficient,
      );
      expect(requests, isEmpty);
      twoSpace.dispose();
    });

    test('第 1 集实际消耗超出预估时第 2 集按剩余预算停止', () async {
      const limitBytes = 1024 * 1024;
      final controller = PrefetchController(
        settings: _nextTwo.copyWith(
          estimatedSegmentBytes: 2,
          trafficLimitMb: 1,
        ),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      // 两集预估 4B 恰好落在上限内；第 1 集实际返回 4B 后第 2 集无余量。
      final outcomes = await controller.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(traffic: limitBytes - 4),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(outcomes.length, 2);
      expect(outcomes[0].ok, isTrue);
      expect(outcomes[0].bytesFetched, 4);
      expect(
        outcomes[1].decision.reason,
        PrefetchSkipReason.trafficInsufficient,
      );
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      controller.dispose();
    });

    test('统一入口 requestPrefetch 与旧接口行为一致；旧设置迁移', () async {
      expect(
        PrefetchSettings.migrated(legacyPreloadNext: false).mode,
        PrefetchMode.off,
      );
      expect(
        PrefetchSettings.migrated(legacyPreloadNext: true).mode,
        PrefetchMode.next,
      );
      final controller = PrefetchController(
        settings: PrefetchSettings.migrated(legacyPreloadNext: true),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final outcomes = await controller.requestPrefetch(
        upcoming: [target('w1', 'S-E2', 'vod1'), target('w1', 'S-E3', 'vod2')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(outcomes.length, 1);
      expect(outcomes.single.ok, isTrue);
      expect(requests, ['/vod1.m3u8', '/vod1-seg.ts']);
      controller.dispose();
      requests.clear();
    });

    test('开关对照记录：当前流量/预取流量/首帧/卡顿/取消后请求/命中', () async {
      // 关闭组
      final offCtl = PrefetchController(settings: const PrefetchSettings())
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      offCtl.stats.recordCurrentPlayback(
        trafficBytes: 50000,
        firstFrameMs: 180,
        stallCount: 1,
      );
      await offCtl.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      offCtl.stats.recordPlaybackHit(hit: false);
      final offSample = offCtl.stats.sample(
        label: 'prefetch-off',
        prefetchEnabled: false,
        currentRequests: offCtl.requestCount,
        networkType: 'wifi',
        bandwidthKbps: 2000000,
        sampleId: 'fixture-vod-3seg',
      );
      offCtl.dispose();

      // 开启组（相同样片、带宽与网络条件）
      final onCtl = PrefetchController(settings: _next)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      onCtl.stats.recordCurrentPlayback(
        trafficBytes: 50000,
        firstFrameMs: 120,
        stallCount: 0,
      );
      final outcomes = await onCtl.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod1')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(outcomes.single.ok, isTrue);
      onCtl.stats.recordPlaybackHit(hit: true);
      onCtl.cancel();
      final onSample = onCtl.stats.sample(
        label: 'prefetch-on',
        prefetchEnabled: true,
        currentRequests: onCtl.requestCount,
        networkType: 'wifi',
        bandwidthKbps: 2000000,
        sampleId: 'fixture-vod-3seg',
      );
      onCtl.dispose();

      // 后两集组（相同样片/带宽/网络条件）
      requests.clear();
      final twoCtl = PrefetchController(settings: _nextTwo)
        ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      twoCtl.stats.recordCurrentPlayback(
        trafficBytes: 50000,
        firstFrameMs: 110,
        stallCount: 0,
      );
      final twoOutcomes = await twoCtl.prefetchAhead(
        upcoming: [target('w1', 'S-E2', 'vod3'), target('w1', 'S-E3', 'vod4')],
        env: _env(),
        currentIndex: 0,
        episodeCount: 3,
      );
      expect(twoOutcomes.length, 2);
      expect(twoOutcomes.every((o) => o.ok), isTrue);
      expect(requests, [
        '/vod3.m3u8',
        '/vod3-seg.ts',
        '/vod4.m3u8',
        '/vod4-seg.ts',
      ]);
      twoCtl.stats.recordPlaybackHit(hit: true);
      final twoSample = twoCtl.stats.sample(
        label: 'prefetch-next-two',
        prefetchEnabled: true,
        currentRequests: twoCtl.requestCount,
        networkType: 'wifi',
        bandwidthKbps: 2000000,
        sampleId: 'fixture-vod-3seg',
      );
      twoCtl.dispose();

      expect(offSample['prefetchTrafficBytes'], 0);
      expect(offSample['hits'], 0);
      expect(onSample['prefetchTrafficBytes'], 4);
      expect(onSample['hits'], 1);
      expect(onSample['firstFrameMs'], 120);
      expect(onSample['stallCount'], 0);
      expect(onSample['requestsAfterCancel'], 0);
      expect(onSample['wholeEpisodeAvailable'], isFalse);
      expect(twoSample['prefetchTrafficBytes'], 8);
      expect(twoSample['prefetchRequests'], 4);
      expect(twoSample['episodesStarted'], 2);
      expect(twoSample['wholeEpisodeAvailable'], isFalse);
      expect(
        offSample.keys,
        containsAll(<String>[
          'currentTrafficBytes',
          'prefetchTrafficBytes',
          'firstFrameMs',
          'stallCount',
          'requestsAfterCancel',
          'hits',
          'misses',
        ]),
      );

      final evidenceDir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
      if (evidenceDir != null && evidenceDir.isNotEmpty) {
        final dir = Directory(evidenceDir);
        await dir.create(recursive: true);
        final payload = <String, dynamic>{
          'sampleId': 'fixture-vod-3seg',
          'bandwidthKbps': 2000000,
          'networkType': 'wifi',
          'fixture': 'local-http-hls-3seg-4B-first-segment',
          'runs': [offSample, onSample, twoSample],
          'platformCapabilities': {
            'windows': '单码率 HLS 首片预取（本机中继同源点播清单）',
            'androidIosMacosWeb': '不支持后台预取，门控返回 unsupportedPlatform',
            'tv': '保持 TV 裁剪，不启用预取入口',
          },
          'networkControlled': false,
          'note': '本机回环夹具对照，非真实公网带宽测量；首帧/卡顿由宿主记录注入。',
          'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
        };
        await File('${dir.path}/prefetch-comparison.json')
            .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
      }
    });
  });
}
