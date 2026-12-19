/// MISA-06-02 B：本机多集 HLS 回环夹具与按集计数器（测试/证据/A 复跑用）。
///
/// 边界：
///   · 只绑定 `127.0.0.1`，仅用于自动化测试、证据与 A 的控制器/播放器对照；
///     不参与生产播放路径，生产代码不应引用本文件。
///   · 每个剧集提供一份点播清单（多分片、带 ENDLIST）与固定字节分片；
///     按集记录清单请求、分片请求、已完成分片、客户端中断分片与有效字节。
///   · 可通过 [HlsFixtureServer.setThrottle] 配置分片分块发送与延迟，模拟
///     相同带宽条件，并让取消发生在分片传输中途以核对取消后的新增流量。
///   · [PrefetchFixtureHarness.runComparison] 直接复跑“关闭 / 一集 / 两集 /
///     取消”对照，返回可写证据的脱敏样本（不含地址端口以外的隐私数据）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../player/next_episode_preload.dart';
import '../relay/local_relay.dart';
import 'download_adapters.dart';
import 'download_settings.dart';

/// 单集计数器（按集隔离；当前播放与预取由所在集与调用方区分）。
class HlsEpisodeCounters {
  HlsEpisodeCounters(this.episode, this.segmentCount, this.segmentBytes);

  final int episode;
  final int segmentCount;
  final int segmentBytes;

  int playlistRequests = 0;
  int segmentRequests = 0;
  int segmentsCompleted = 0;
  int abortedSegments = 0;

  /// 实际写给客户端（flush 成功）的字节数：清单文本 + 已完成/部分分片。
  int bytesServed = 0;
  int playlistBytesServed = 0;
  int segmentBytesServed = 0;

  int get requests => playlistRequests + segmentRequests;

  void reset() {
    playlistRequests = 0;
    segmentRequests = 0;
    segmentsCompleted = 0;
    abortedSegments = 0;
    bytesServed = 0;
    playlistBytesServed = 0;
    segmentBytesServed = 0;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'episode': episode,
    'segmentCount': segmentCount,
    'segmentBytes': segmentBytes,
    'playlistRequests': playlistRequests,
    'segmentRequests': segmentRequests,
    'requests': requests,
    'segmentsCompleted': segmentsCompleted,
    'abortedSegments': abortedSegments,
    'bytesServed': bytesServed,
    'playlistBytesServed': playlistBytesServed,
    'segmentBytesServed': segmentBytesServed,
  };
}

/// 本机多集 HLS 夹具服务器。
class HlsFixtureServer {
  HlsFixtureServer({
    this.episodes = 4,
    this.segmentsPerEpisode = 3,
    this.segmentBytes = 16 * 1024,
    this.chunkBytes = 4096,
    this.chunkDelay = const Duration(milliseconds: 2),
    this.playlistDelay = Duration.zero,
    this.port = 0,
  }) {
    if (episodes < 1) throw ArgumentError.value(episodes, 'episodes');
    if (segmentsPerEpisode < 1) {
      throw ArgumentError.value(segmentsPerEpisode, 'segmentsPerEpisode');
    }
    if (segmentBytes < 1) {
      throw ArgumentError.value(segmentBytes, 'segmentBytes');
    }
    _segmentData = Uint8List.fromList(
      List<int>.generate(segmentBytes, (i) => (i * 31 + 17) % 251),
    );
    for (var ep = 1; ep <= episodes; ep++) {
      _counters[ep] = HlsEpisodeCounters(ep, segmentsPerEpisode, segmentBytes);
    }
  }

  final int episodes;
  final int segmentsPerEpisode;
  final int segmentBytes;
  final Duration playlistDelay;
  final int port;

  /// 当前发送分块大小与分块间隔（用于对照“相同带宽”条件）。
  int chunkBytes;
  Duration chunkDelay;
  late final Uint8List _segmentData;
  final Map<int, HlsEpisodeCounters> _counters = <int, HlsEpisodeCounters>{};
  HttpServer? _server;
  int _boundPort = 0;

  bool get running => _server != null;
  int get boundPort => _boundPort;
  String get baseUrl => 'http://127.0.0.1:$_boundPort';

  /// 运行期调整分块节流（例如取消对照时放慢分片传输）。
  void setThrottle({int? chunkBytes, Duration? chunkDelay}) {
    if (chunkBytes != null && chunkBytes > 0) this.chunkBytes = chunkBytes;
    if (chunkDelay != null) this.chunkDelay = chunkDelay;
  }

  String playlistUrl(int episode) => '$baseUrl/ep/$episode/index.m3u8';

  String segmentUrl(int episode, int segment) =>
      '$baseUrl/ep/$episode/seg$segment.ts';

  /// 给 [PrefetchController] 使用的清单地址（与 [playlistUrl] 相同）。
  String urlForEpisode(int episode) => playlistUrl(episode);

  HlsEpisodeCounters episode(int index) {
    final counters = _counters[index];
    if (counters == null) {
      throw RangeError.range(index, 1, episodes, 'episode');
    }
    return counters;
  }

  Iterable<HlsEpisodeCounters> get allEpisodes => _counters.values;

  int get totalRequests =>
      _counters.values.fold<int>(0, (sum, c) => sum + c.requests);

  int get totalBytes =>
      _counters.values.fold<int>(0, (sum, c) => sum + c.bytesServed);

  void resetCounters() {
    for (final counters in _counters.values) {
      counters.reset();
    }
  }

  Map<String, dynamic> snapshot() => <String, dynamic>{
    'episodes': episodes,
    'segmentsPerEpisode': segmentsPerEpisode,
    'segmentBytes': segmentBytes,
    'chunkBytes': chunkBytes,
    'chunkDelayMs': chunkDelay.inMilliseconds,
    'totalRequests': totalRequests,
    'totalBytes': totalBytes,
    'perEpisode': <String, dynamic>{
      for (final counters in _counters.values)
        '${counters.episode}': counters.toJson(),
    },
  };

  String playlistFor(int episode) {
    final buffer = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#EXT-X-VERSION:3')
      ..writeln('#EXT-X-TARGETDURATION:4')
      ..writeln('#EXT-X-MEDIA-SEQUENCE:0');
    for (var i = 0; i < segmentsPerEpisode; i++) {
      buffer
        ..writeln('#EXTINF:4.0,')
        ..writeln('seg$i.ts');
    }
    buffer.writeln('#EXT-X-ENDLIST');
    return buffer.toString();
  }

  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      port,
      shared: false,
    );
    _server = server;
    _boundPort = server.port;
    server.listen((request) {
      unawaited(_handle(request));
    }, onError: (_) {});
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _boundPort = 0;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET') {
        response.statusCode = 405;
        await response.close();
        return;
      }
      final segments = request.uri.pathSegments;
      if (segments.length != 3 || segments[0] != 'ep') {
        response.statusCode = 404;
        await response.close();
        return;
      }
      final ep = int.tryParse(segments[1]);
      if (ep == null || ep < 1 || ep > episodes) {
        response.statusCode = 404;
        await response.close();
        return;
      }
      final counters = _counters[ep]!;
      final name = segments[2];
      if (name == 'index.m3u8') {
        counters.playlistRequests++;
        if (playlistDelay > Duration.zero) {
          await Future<void>.delayed(playlistDelay);
        }
        final bytes = Uint8List.fromList(playlistFor(ep).codeUnits);
        response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.contentLength = bytes.length;
        try {
          response.add(bytes);
          await response.flush();
          counters.playlistBytesServed += bytes.length;
          counters.bytesServed += bytes.length;
          await response.close();
        } catch (_) {
          counters.abortedSegments++;
        }
        return;
      }
      final segMatch = RegExp(r'^seg(\d+)\.ts$').firstMatch(name);
      if (segMatch == null) {
        response.statusCode = 404;
        await response.close();
        return;
      }
      final seg = int.parse(segMatch.group(1)!);
      if (seg < 0 || seg >= segmentsPerEpisode) {
        response.statusCode = 404;
        await response.close();
        return;
      }
      counters.segmentRequests++;
      response.headers.contentType = ContentType('video', 'mp2t');
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.contentLength = segmentBytes;
      var offset = 0;
      try {
        while (offset < segmentBytes) {
          final end = (offset + chunkBytes) > segmentBytes
              ? segmentBytes
              : offset + chunkBytes;
          response.add(Uint8List.sublistView(_segmentData, offset, end));
          await response.flush();
          final written = end - offset;
          counters.segmentBytesServed += written;
          counters.bytesServed += written;
          offset = end;
          if (offset < segmentBytes && chunkDelay > Duration.zero) {
            await Future<void>.delayed(chunkDelay);
          }
        }
        counters.segmentsCompleted++;
        await response.close();
      } catch (_) {
        counters.abortedSegments++;
      }
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }
}

/// 启动一个仅用于预取夹具的中继（清空旧状态，隔离缓存目录）。
Future<void> startPrefetchFixtureRelay(Directory cacheDir) async {
  await LocalRelay.instance.stop();
  await LocalRelay.instance.start(
    fileRoot: cacheDir.path,
    driveTokens: () => const <String, String>{},
    rules: () => const <dynamic>[],
    purifyEnabled: () => false,
    cacheDir: () => cacheDir.path,
    cacheEnabled: () => true,
  );
}

PrefetchEnvironment prefetchFixtureEnv({
  String workId = 'fixture-work',
  String episodeToken = 'S-E1',
  bool playing = true,
  bool stalled = false,
  bool allowed = true,
  String network = 'wifi',
  int freeBytes = 1024 * 1024 * 1024,
  int trafficUsedBytes = 0,
}) => PrefetchEnvironment(
  isPlaying: playing,
  isStalled: stalled,
  memberAllowed: allowed,
  platformSupportsPrefetch: true,
  networkType: network,
  freeBytes: freeBytes,
  trafficUsedBytes: trafficUsedBytes,
  activeWorkId: workId,
  activeEpisodeToken: episodeToken,
);

/// 一次当前播放模拟的结果（直接向夹具取清单与全部片段）。
class FixturePlaybackProbe {
  const FixturePlaybackProbe({
    required this.requests,
    required this.bytes,
    required this.firstFrameMs,
    required this.episode,
  });

  final int requests;
  final int bytes;

  /// 首片首块到达耗时（控制器/夹具级代理值；真实播放器首帧由 A 注入）。
  final int firstFrameMs;
  final int episode;
}

/// 预取夹具对照运行器：同一夹具/片段/带宽下跑关闭、一集、两集与取消。
class PrefetchFixtureHarness {
  const PrefetchFixtureHarness._();

  /// 直接向夹具请求某集清单与全部分片，模拟“当前播放”流量与首片耗时。
  static Future<FixturePlaybackProbe> simulateCurrentPlayback(
    HlsFixtureServer fixture,
    int episode, {
    HttpClient? client,
  }) async {
    final http = client ?? (HttpClient()..findProxy = (_) => 'DIRECT');
    final owned = client == null;
    try {
      final sw = Stopwatch()..start();
      var firstFrameMs = 0;
      var requests = 0;
      final playlistResponse = await (await http.getUrl(
        Uri.parse(fixture.playlistUrl(episode)),
      )).close();
      requests++;
      final playlistText = await _readResponseText(playlistResponse);
      final lines = playlistText
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && !line.startsWith('#'))
          .toList();
      var bytes = 0;
      for (var i = 0; i < lines.length; i++) {
        final segmentUri = Uri.parse(fixture.playlistUrl(episode))
            .resolve(lines[i]);
        final response = await (await http.getUrl(segmentUri)).close();
        requests++;
        var firstChunk = true;
        await for (final chunk in response) {
          if (firstChunk) {
            firstChunk = false;
            if (i == 0) firstFrameMs = sw.elapsedMilliseconds;
          }
          bytes += chunk.length;
        }
      }
      return FixturePlaybackProbe(
        requests: requests,
        bytes: bytes,
        firstFrameMs: firstFrameMs,
        episode: episode,
      );
    } finally {
      if (owned) http.close(force: true);
    }
  }

  /// 复跑四组对照并返回脱敏样本。
  ///
  /// 每组使用同一夹具（同一片段地址与字节数）、同一分块节流配置与同一集数；
  /// 每次重新启动隔离缓存目录的中继，避免上一组的中继缓存影响夹具计数。
  static Future<Map<String, dynamic>> runComparison({
    int episodes = 4,
    int segmentsPerEpisode = 3,
    int segmentBytes = 16 * 1024,
    int chunkBytes = 4096,
    Duration chunkDelay = const Duration(milliseconds: 2),
    int currentEpisode = 1,
    String workId = 'fixture-work',
    String currentToken = 'S-E1',
    String nextToken = 'S-E2',
    String secondNextToken = 'S-E3',
    List<Directory> cleanupDirs = const <Directory>[],
  }) async {
    final fixture = HlsFixtureServer(
      episodes: episodes,
      segmentsPerEpisode: segmentsPerEpisode,
      segmentBytes: segmentBytes,
      chunkBytes: chunkBytes,
      chunkDelay: chunkDelay,
    );
    await fixture.start();
    final runs = <Map<String, dynamic>>[];
    final tempDirs = <Directory>[];
    Future<Map<String, dynamic>> runOnce({
      required String label,
      required PrefetchSettings settings,
      required bool enabled,
      required int prefetchCount,
    }) async {
      final cacheDir = await Directory.systemTemp.createTemp('misa_hls_fx_');
      tempDirs.add(cacheDir);
      await startPrefetchFixtureRelay(cacheDir);
      fixture.resetCounters();
      final controller = PrefetchController(settings: settings)
        ..startEpisode(workId: workId, episodeToken: currentToken);
      final env = prefetchFixtureEnv(
        workId: workId,
        episodeToken: currentToken,
      );
      final currentProbe = await simulateCurrentPlayback(
        fixture,
        currentEpisode,
      );
      controller.stats.recordCurrentPlayback(
        trafficBytes: currentProbe.bytes,
        firstFrameMs: currentProbe.firstFrameMs,
        stallCount: 0,
      );
      final targets = <PrefetchEpisodeTarget>[
        PrefetchEpisodeTarget(
          workId: workId,
          episodeToken: nextToken,
          url: fixture.playlistUrl(currentEpisode + 1),
        ),
        PrefetchEpisodeTarget(
          workId: workId,
          episodeToken: secondNextToken,
          url: fixture.playlistUrl(currentEpisode + 2),
        ),
      ];
      final prefetchWatch = Stopwatch()..start();
      final outcomes = await controller.requestPrefetch(
        upcoming: targets,
        env: env,
        currentIndex: currentEpisode - 1,
        episodeCount: episodes,
      );
      final prefetchElapsedMs = prefetchWatch.elapsedMilliseconds;
      final prefetched = outcomes.where((o) => o.ok).length;
      controller.stats.recordPlaybackHit(hit: prefetched > 0);
      final currentCounters = fixture.episode(currentEpisode);
      final prefetchCounters = <String, dynamic>{};
      for (var ep = currentEpisode + 1; ep <= episodes; ep++) {
        prefetchCounters['$ep'] = fixture.episode(ep).toJson();
      }
      final sample = controller.stats.sample(
        label: label,
        prefetchEnabled: enabled,
        currentRequests: currentCounters.requests,
        networkType: 'wifi',
        bandwidthKbps: _approxBandwidthKbps(chunkBytes, chunkDelay),
        sampleId: 'hls-fixture-ep$currentEpisode',
      );
      final run = <String, dynamic>{
        'label': label,
        'prefetchEnabled': enabled,
        'plannedEpisodes': prefetchCount,
        'prefetchStarted': prefetched,
        'prefetchElapsedMs': prefetchElapsedMs,
        'currentPlayback': <String, dynamic>{
          'episode': currentEpisode,
          'requests': currentCounters.requests,
          'bytes': currentCounters.segmentBytesServed,
          'firstFrameMs': currentProbe.firstFrameMs,
          'probeRequests': currentProbe.requests,
        },
        'fixturePerEpisode': <String, dynamic>{
          for (final counters in fixture.allEpisodes)
            '${counters.episode}': counters.toJson(),
        },
        'prefetchEpisodes': prefetchCounters,
        'outcomes': <Map<String, dynamic>>[
          for (final outcome in outcomes) outcome.toJson(),
        ],
        'sample': sample,
      };
      controller.dispose();
      await LocalRelay.instance.stop();
      return run;
    }

    try {
      final off = await runOnce(
        label: 'prefetch-off',
        settings: const PrefetchSettings(),
        enabled: false,
        prefetchCount: 0,
      );
      runs.add(off);
      final one = await runOnce(
        label: 'prefetch-one',
        settings: const PrefetchSettings(mode: PrefetchMode.next),
        enabled: true,
        prefetchCount: 1,
      );
      runs.add(one);
      final two = await runOnce(
        label: 'prefetch-two',
        settings: const PrefetchSettings(mode: PrefetchMode.nextTwo),
        enabled: true,
        prefetchCount: 2,
      );
      runs.add(two);

      // 取消对照：放慢分片传输，在首片传输中途取消，核对取消后无新增流量。
      final slowCache = await Directory.systemTemp.createTemp('misa_hls_fx_');
      tempDirs.add(slowCache);
      await startPrefetchFixtureRelay(slowCache);
      fixture.resetCounters();
      fixture.setThrottle(
        chunkBytes: 2048,
        chunkDelay: const Duration(milliseconds: 25),
      );
      final cancelController = PrefetchController(
        settings: const PrefetchSettings(mode: PrefetchMode.nextTwo),
      )..startEpisode(workId: workId, episodeToken: currentToken);
      final cancelEnv = prefetchFixtureEnv(
        workId: workId,
        episodeToken: currentToken,
      );
      final cancelFuture = cancelController.requestPrefetch(
        upcoming: <PrefetchEpisodeTarget>[
          PrefetchEpisodeTarget(
            workId: workId,
            episodeToken: nextToken,
            url: fixture.playlistUrl(currentEpisode + 1),
          ),
          PrefetchEpisodeTarget(
            workId: workId,
            episodeToken: secondNextToken,
            url: fixture.playlistUrl(currentEpisode + 2),
          ),
        ],
        env: cancelEnv,
        currentIndex: currentEpisode - 1,
        episodeCount: episodes,
      );
      final nextCounters = fixture.episode(currentEpisode + 1);
      for (var i = 0; i < 200; i++) {
        if (nextCounters.segmentRequests >= 1 &&
            nextCounters.segmentBytesServed > 0) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final requestsAtCancel = fixture.totalRequests;
      final bytesAtCancel = fixture.totalBytes;
      final partialBytesAtCancel = nextCounters.segmentBytesServed;
      final segmentRequestsAtCancel = nextCounters.segmentRequests;
      final segmentsCompletedAtCancel = nextCounters.segmentsCompleted;
      cancelController.cancel();
      final cancelOutcomes = await cancelFuture;
      final cancelRecordedAt = cancelController.requestCount;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final requestsAfter = fixture.totalRequests - requestsAtCancel;
      final bytesAfter = fixture.totalBytes - bytesAtCancel;
      final cancelSample = cancelController.stats.sample(
        label: 'prefetch-cancel',
        prefetchEnabled: true,
        currentRequests: fixture.episode(currentEpisode).requests,
        networkType: 'wifi',
        bandwidthKbps: _approxBandwidthKbps(
          2048,
          const Duration(milliseconds: 25),
        ),
        sampleId: 'hls-fixture-ep$currentEpisode',
      );
      runs.add(<String, dynamic>{
        'label': 'prefetch-cancel',
        'prefetchEnabled': true,
        'plannedEpisodes': 2,
        'cancel': <String, dynamic>{
          'requestsAtCancel': requestsAtCancel,
          'bytesAtCancel': bytesAtCancel,
          'partialSegmentBytesAtCancel': partialBytesAtCancel,
          'controllerRequestsAtCancel': cancelRecordedAt,
          'requestsAfterCancel': requestsAfter,
          'bytesAfterCancel': bytesAfter,
          'segmentRequestsAfterCancel':
              nextCounters.segmentRequests - segmentRequestsAtCancel,
          'segmentsCompletedAfterCancel':
              nextCounters.segmentsCompleted - segmentsCompletedAtCancel,
          'controllerRequestsAfterCancel': cancelController.stats
              .requestsAfterCancel(cancelController.requestCount),
          'abortedSegments': nextCounters.abortedSegments,
          'episode3Requests': fixture.episode(currentEpisode + 2).requests,
        },
        'fixturePerEpisode': <String, dynamic>{
          for (final counters in fixture.allEpisodes)
            '${counters.episode}': counters.toJson(),
        },
        'outcomes': <Map<String, dynamic>>[
          for (final outcome in cancelOutcomes) outcome.toJson(),
        ],
        'sample': cancelSample,
      });
      cancelController.dispose();
      await LocalRelay.instance.stop();
      fixture.setThrottle(chunkBytes: chunkBytes, chunkDelay: chunkDelay);
      return <String, dynamic>{
        'sampleId': 'hls-fixture-ep$currentEpisode',
        'fixture': <String, dynamic>{
          'episodes': episodes,
          'segmentsPerEpisode': segmentsPerEpisode,
          'segmentBytes': segmentBytes,
          'chunkBytes': chunkBytes,
          'chunkDelayMs': chunkDelay.inMilliseconds,
          'approxBandwidthKbps': _approxBandwidthKbps(chunkBytes, chunkDelay),
          'networkType': 'wifi',
          'transport': 'loopback HTTP + LocalRelay /play (same URLs per run)',
        },
        'runs': runs,
        'note':
            '本机回环夹具对照：当前播放由夹具直接取清单与全部分片模拟，预取由 PrefetchController 经中继取下一集首片；'
            'firstFrameMs 为夹具级首片首块耗时代理，真实播放器首帧由 A 通过 recordCurrentPlayback 注入。',
        'recordedAtMs': DateTime.now().millisecondsSinceEpoch,
      };
    } finally {
      await LocalRelay.instance.stop();
      await fixture.stop();
      for (final dir in <Directory>[...tempDirs, ...cleanupDirs]) {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  static int _approxBandwidthKbps(int chunkBytes, Duration chunkDelay) {
    final ms = chunkDelay.inMilliseconds;
    if (ms <= 0) return 0;
    // bytes/ms = KB/s; *8 = kbps.
    return (chunkBytes / ms * 8).round();
  }
}

/// 简单读取响应体文本（夹具模拟当前播放用）。
Future<String> _readResponseText(HttpClientResponse response) async {
  final chunks = <int>[];
  await for (final chunk in response) {
    chunks.addAll(chunk);
  }
  return utf8.decode(chunks);
}
