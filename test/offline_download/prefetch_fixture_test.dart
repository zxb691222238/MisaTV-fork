// MISA-06-02 B2：多集 HLS 回环夹具上的预取对照（关闭/一集/两集/取消）、
// 当前播放与预取区分、限制条件、最后一集与手动切剧。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/hls_fixture.dart';
import 'package:kniephos/services/player/next_episode_preload.dart';
import 'package:kniephos/services/relay/local_relay.dart';

void main() {
  group('多集 HLS 夹具', () {
    test('按集计数互不串集，清单含多分片与 ENDLIST，越界返回 404', () async {
      final fixture = HlsFixtureServer(
        episodes: 3,
        segmentsPerEpisode: 3,
        segmentBytes: 4096,
        chunkBytes: 2048,
        chunkDelay: Duration.zero,
      );
      await fixture.start();
      addTearDown(fixture.stop);
      expect(fixture.baseUrl, startsWith('http://127.0.0.1:'));
      final playlist = fixture.playlistFor(2);
      expect('#EXTM3U'.allMatches(playlist).length, 1);
      expect('seg0.ts'.allMatches(playlist).length, 1);
      expect(playlist.contains('seg2.ts'), isTrue);
      expect(playlist.contains('#EXT-X-ENDLIST'), isTrue);

      final http = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => http.close(force: true));
      Future<int> getStatus(String url) async {
        final res = await (await http.getUrl(Uri.parse(url))).close();
        await res.drain<void>();
        return res.statusCode;
      }

      final probe = await PrefetchFixtureHarness.simulateCurrentPlayback(
        fixture,
        2,
        client: http,
      );
      expect(probe.requests, 4); // 清单 1 + 3 个分片
      expect(probe.bytes, 3 * 4096);
      expect(fixture.episode(2).playlistRequests, 1);
      expect(fixture.episode(2).segmentRequests, 3);
      expect(fixture.episode(2).segmentsCompleted, 3);
      expect(fixture.episode(2).segmentBytesServed, 3 * 4096);
      expect(fixture.episode(1).requests, 0);
      expect(fixture.episode(3).requests, 0);

      expect(await getStatus(fixture.playlistUrl(4)), 404);
      expect(await getStatus('${fixture.baseUrl}/ep/2/seg9.ts'), 404);
      fixture.resetCounters();
      expect(fixture.totalRequests, 0);
      expect(fixture.totalBytes, 0);
      expect(fixture.snapshot()['perEpisode'].keys, ['1', '2', '3']);
    });
  });

  group('预取控制器对照（同片段与带宽）', () {
    test('关闭/一集/两集/取消：请求、有效字节、首帧代理与取消后新增流量', () async {
      final result = await PrefetchFixtureHarness.runComparison(
        episodes: 4,
        segmentsPerEpisode: 3,
        segmentBytes: 8192,
        chunkBytes: 2048,
        chunkDelay: const Duration(milliseconds: 2),
        currentEpisode: 1,
      );
      final runs = <String, Map<String, dynamic>>{
        for (final run in result['runs'] as List)
          (run as Map<String, dynamic>)['label'] as String: run,
      };
      expect(runs.keys, [
        'prefetch-off',
        'prefetch-one',
        'prefetch-two',
        'prefetch-cancel',
      ]);
      final off = runs['prefetch-off']!;
      final one = runs['prefetch-one']!;
      final two = runs['prefetch-two']!;
      final cancel = runs['prefetch-cancel']!;
      Map<String, dynamic> epOf(Map<String, dynamic> run, int ep) =>
          Map<String, dynamic>.from(
            (run['fixturePerEpisode'] as Map)['$ep'] as Map,
          );
      Map<String, dynamic> sampleOf(Map<String, dynamic> run) =>
          Map<String, dynamic>.from(run['sample'] as Map);

      // 关闭：当前播放有流量，预取零请求零字节。
      final offSample = sampleOf(off);
      expect(off['prefetchStarted'], 0);
      expect(offSample['prefetchTrafficBytes'], 0);
      expect(offSample['prefetchRequests'], 0);
      expect(epOf(off, 1)['requests'], 4);
      expect(epOf(off, 1)['segmentBytesServed'], 3 * 8192);
      expect(epOf(off, 2)['requests'], 0);
      expect(epOf(off, 2)['bytesServed'], 0);
      expect(offSample['currentTrafficBytes'], 3 * 8192);
      expect(offSample['wholeEpisodeAvailable'], isFalse);

      // 一集：只预取第 2 集首片（清单 + 首片 2 个请求），当前播放仍是第 1 集。
      final oneSample = sampleOf(one);
      expect(one['prefetchStarted'], 1);
      expect(epOf(one, 2)['playlistRequests'], 1);
      expect(epOf(one, 2)['segmentRequests'], 1);
      expect(epOf(one, 2)['segmentsCompleted'], 1);
      expect(epOf(one, 2)['segmentBytesServed'], 8192);
      expect(epOf(one, 2)['segmentRequests'], lessThan(3));
      expect(epOf(one, 3)['requests'], 0);
      expect(oneSample['prefetchTrafficBytes'], 8192);
      expect(oneSample['prefetchRequests'], 2);
      expect(oneSample['episodesStarted'], 1);
      expect(oneSample['episodesPartial'], 1);
      expect(oneSample['hits'], 1);
      expect(oneSample['currentTrafficBytes'], 3 * 8192);
      expect(oneSample['wholeEpisodeAvailable'], isFalse);
      // 同一夹具/带宽下当前播放首帧代理相近（允许毫秒级调度抖动 ≤40ms）。
      final offFrame = offSample['firstFrameMs'] as int;
      final oneFrame = oneSample['firstFrameMs'] as int;
      expect(offFrame, greaterThan(0));
      expect(oneFrame, greaterThan(0));
      expect((oneFrame - offFrame).abs(), lessThanOrEqualTo(40));
      expect(
        (one['currentPlayback'] as Map)['requests'],
        (off['currentPlayback'] as Map)['requests'],
      );

      // 两集：第 2、3 集各取首片；第 4 集不动。
      final twoSample = sampleOf(two);
      expect(two['prefetchStarted'], 2);
      for (final ep in [2, 3]) {
        expect(epOf(two, ep)['playlistRequests'], 1);
        expect(epOf(two, ep)['segmentRequests'], 1);
        expect(epOf(two, ep)['segmentBytesServed'], 8192);
      }
      expect(epOf(two, 4)['requests'], 0);
      expect(twoSample['prefetchTrafficBytes'], 2 * 8192);
      expect(twoSample['prefetchRequests'], 4);
      expect(twoSample['episodesStarted'], 2);
      expect(twoSample['episodesPartial'], 2);
      expect(twoSample['currentTrafficBytes'], 3 * 8192);
      expect(epOf(two, 1)['requests'], 4);

      // 取消：分片传输中途取消，取消后不再发起新请求、不开始新分片、不开始第 3 集；
      // 已在途的分片可能由服务端继续写入缓冲（至多 1 个分片），如实记录其字节与完成数。
      final cancelInfo = Map<String, dynamic>.from(cancel['cancel'] as Map);
      expect(cancelInfo['partialSegmentBytesAtCancel'] as int, greaterThan(0));
      expect(cancelInfo['partialSegmentBytesAtCancel'] as int, lessThan(8192));
      expect(cancelInfo['requestsAfterCancel'], 0);
      expect(cancelInfo['segmentRequestsAfterCancel'], 0);
      expect(
        cancelInfo['segmentsCompletedAfterCancel'] as int,
        lessThanOrEqualTo(1),
      );
      expect(cancelInfo['bytesAfterCancel'] as int, lessThan(8192));
      expect(cancelInfo['controllerRequestsAfterCancel'], 0);
      expect(cancelInfo['episode3Requests'], 0);
      final cancelSample = sampleOf(cancel);
      expect(cancelSample['requestsAfterCancel'], 0);
      expect(cancelSample['wholeEpisodeAvailable'], isFalse);

      final checks = <Map<String, dynamic>>[
        {
          'check': 'off_no_prefetch_requests',
          'ok': epOf(off, 2)['requests'] == 0,
        },
        {
          'check': 'one_prefetch_first_segment_only',
          'ok': epOf(one, 2)['segmentRequests'] == 1,
        },
        {
          'check': 'two_prefetch_two_first_segments',
          'ok':
              epOf(two, 2)['segmentRequests'] == 1 &&
              epOf(two, 3)['segmentRequests'] == 1 &&
              epOf(two, 4)['requests'] == 0,
        },
        {
          'check': 'current_playback_distinct_from_prefetch',
          'ok':
              epOf(one, 1)['requests'] == 4 &&
              oneSample['prefetchRequests'] == 2 &&
              oneSample['currentTrafficBytes'] == 3 * 8192,
        },
        {
          'check': 'same_fixture_bandwidth_first_frame_proxy',
          'ok':
              offFrame > 0 && oneFrame > 0 && (oneFrame - offFrame).abs() <= 40,
        },
        {
          'check': 'cancel_no_new_requests_bounded_residual_bytes',
          'ok':
              cancelInfo['requestsAfterCancel'] == 0 &&
              cancelInfo['segmentRequestsAfterCancel'] == 0 &&
              (cancelInfo['segmentsCompletedAfterCancel'] as int) <= 1 &&
              (cancelInfo['bytesAfterCancel'] as int) < 8192 &&
              cancelInfo['episode3Requests'] == 0,
        },
        {
          'check': 'never_marks_whole_episode_available',
          'ok': <dynamic>[
            offSample,
            oneSample,
            twoSample,
            cancelSample,
          ].every((s) => (s as Map)['wholeEpisodeAvailable'] == false),
        },
      ];
      expect(checks.every((c) => c['ok'] == true), isTrue, reason: '$checks');

      final evidenceDir = Platform.environment['MISA_EVIDENCE_DIR']?.trim();
      if (evidenceDir != null && evidenceDir.isNotEmpty) {
        final dir = Directory(evidenceDir);
        await dir.create(recursive: true);
        final payload = <String, dynamic>{
          'round': 'MISA-06-02',
          'role': 'B',
          'scenario': 'prefetch-hls-fixture-comparison',
          ...result,
          'checks': checks,
        };
        await File('${dir.path}/prefetch-hls-fixture-evidence.json')
            .writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
      }
    });

    test('限制条件、最后一集、手动切剧与在途取消不产生额外请求', () async {
      final fixture = HlsFixtureServer(
        episodes: 4,
        segmentsPerEpisode: 2,
        segmentBytes: 4096,
        chunkBytes: 1024,
        chunkDelay: const Duration(milliseconds: 1),
      );
      await fixture.start();
      final tempDir = await Directory.systemTemp.createTemp('misa_hls_fx_ctl_');
      await startPrefetchFixtureRelay(tempDir);
      addTearDown(() async {
        await LocalRelay.instance.stop();
        await fixture.stop();
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      });

      PrefetchEpisodeTarget target(
        int ep, {
        String work = 'w1',
        String? token,
      }) => PrefetchEpisodeTarget(
        workId: work,
        episodeToken: token ?? 'S-E$ep',
        url: fixture.playlistUrl(ep),
      );

      // 最后一集：没有下一集，不发起请求。
      final lastCtl = PrefetchController(
        settings: const PrefetchSettings(mode: PrefetchMode.next),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E4');
      final lastOutcomes = await lastCtl.prefetchAhead(
        upcoming: const <PrefetchEpisodeTarget>[],
        env: prefetchFixtureEnv(workId: 'w1', episodeToken: 'S-E4'),
        currentIndex: 3,
        episodeCount: 4,
      );
      expect(
        lastOutcomes.single.decision.reason,
        PrefetchSkipReason.noNextEpisode,
      );
      expect(fixture.totalRequests, 0);
      lastCtl.dispose();

      // 各类限制条件：全部跳过且零请求。
      Future<void> expectSkip(
        PrefetchSettings settings,
        PrefetchEnvironment env,
        PrefetchSkipReason reason, {
        PrefetchEpisodeTarget? overrideTarget,
      }) async {
        final ctl = PrefetchController(settings: settings)
          ..startEpisode(workId: 'w1', episodeToken: 'S-E1');
        final outcomes = await ctl.prefetchAhead(
          upcoming: [overrideTarget ?? target(2)],
          env: env,
          currentIndex: 0,
          episodeCount: 4,
        );
        expect(outcomes.single.decision.reason, reason);
        expect(fixture.totalRequests, 0);
        ctl.dispose();
      }

      const next = PrefetchSettings(mode: PrefetchMode.next);
      await expectSkip(
        const PrefetchSettings(),
        prefetchFixtureEnv(workId: 'w1'),
        PrefetchSkipReason.disabled,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', network: 'mobile'),
        PrefetchSkipReason.networkNotWifi,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', network: 'unknown'),
        PrefetchSkipReason.networkUnknown,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', allowed: false),
        PrefetchSkipReason.memberDisallowed,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', stalled: true),
        PrefetchSkipReason.stalled,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', playing: false),
        PrefetchSkipReason.notPlaying,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', freeBytes: 100),
        PrefetchSkipReason.spaceInsufficient,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1', trafficUsedBytes: 200 * 1024 * 1024),
        PrefetchSkipReason.trafficInsufficient,
      );
      await expectSkip(
        next.copyWith(trafficLimitMb: 1),
        prefetchFixtureEnv(workId: 'w1', trafficUsedBytes: 900 * 1024),
        PrefetchSkipReason.trafficInsufficient,
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1'),
        PrefetchSkipReason.workChanged,
        overrideTarget: target(2, work: 'w2'),
      );
      await expectSkip(
        next,
        prefetchFixtureEnv(workId: 'w1'),
        PrefetchSkipReason.unsupportedToken,
        overrideTarget: PrefetchEpisodeTarget(
          workId: 'w1',
          episodeToken: 'not-a-token',
          url: fixture.playlistUrl(2),
        ),
      );

      // 手动切剧（当前集切到下一集）：先取消，不产生请求；新集开始后可预取再下一集。
      final switchCtl = PrefetchController(
        settings: const PrefetchSettings(mode: PrefetchMode.nextTwo),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      expect(
        switchCtl.updateEnvironment(
          prefetchFixtureEnv(workId: 'w1', episodeToken: 'S-E2'),
        ),
        isTrue,
      );
      expect(switchCtl.isCanceled, isTrue);
      final canceled = await switchCtl.prefetchAhead(
        upcoming: [target(2), target(3)],
        env: prefetchFixtureEnv(workId: 'w1', episodeToken: 'S-E2'),
        currentIndex: 1,
        episodeCount: 4,
      );
      expect(canceled.single.decision.reason, PrefetchSkipReason.canceled);
      expect(fixture.totalRequests, 0);
      switchCtl.startEpisode(workId: 'w1', episodeToken: 'S-E2');
      final afterSwitch = await switchCtl.prefetchAhead(
        upcoming: [target(3)],
        env: prefetchFixtureEnv(workId: 'w1', episodeToken: 'S-E2'),
        currentIndex: 1,
        episodeCount: 4,
      );
      expect(afterSwitch.single.ok, isTrue);
      expect(fixture.episode(2).requests, 0);
      expect(fixture.episode(3).segmentRequests, 1);
      switchCtl.dispose();

      // 在途取消（手动切剧/卡顿）：分片传输中途取消，之后不再新增请求。
      fixture.resetCounters();
      fixture.setThrottle(
        chunkBytes: 1024,
        chunkDelay: const Duration(milliseconds: 20),
      );
      final inflight = PrefetchController(
        settings: const PrefetchSettings(mode: PrefetchMode.nextTwo),
      )..startEpisode(workId: 'w1', episodeToken: 'S-E1');
      final future = inflight.prefetchAhead(
        upcoming: [target(2), target(3)],
        env: prefetchFixtureEnv(workId: 'w1'),
        currentIndex: 0,
        episodeCount: 4,
      );
      for (
        var i = 0;
        i < 200 && fixture.episode(2).segmentBytesServed == 0;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(fixture.episode(2).segmentRequests, 1);
      final requestsAtCancel = fixture.totalRequests;
      expect(
        inflight.updateEnvironment(
          prefetchFixtureEnv(workId: 'w1', episodeToken: 'S-E3'),
        ),
        isTrue,
      );
      final outcomes = await future;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(fixture.totalRequests, requestsAtCancel);
      expect(fixture.episode(3).requests, 0);
      expect(outcomes.every((o) => !o.ok), isTrue);
      expect(inflight.stats.requestsAfterCancel(inflight.requestCount), 0);
      inflight.dispose();
    });
  });
}
