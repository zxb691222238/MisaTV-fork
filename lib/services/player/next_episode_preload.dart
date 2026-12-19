import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../download/download_adapters.dart';
import '../download/download_identity.dart';
import '../download/download_settings.dart';
import '../relay/local_relay.dart';

/// 单次预取结果（只预取首片，绝不标为整集可离线观看）。
class NextEpisodePreloadResult {
  const NextEpisodePreloadResult({
    this.started = false,
    this.firstSegmentFetched = false,
    this.bytesFetched = 0,
    this.requests = 0,
    this.failure = '',
  });

  final bool started;
  final bool firstSegmentFetched;
  final int bytesFetched;
  final int requests;

  /// 空串表示正常完成；否则为失败/跳过原因（如 `live`、`invalidUrl`）。
  final String failure;

  /// 仅首片进入边播缓存，不能视为整集已可离线观看。
  bool get firstSegmentOnly => true;
  bool get wholeEpisodeAvailable => false;

  bool get ok => started && firstSegmentFetched;
}

/// 只读本机中继重写过的点播清单。首片经同一中继进入边播缓存。
class NextEpisodePreload {
  HttpClient? _client;
  bool _attempted = false;
  bool _canceled = false;
  int _requestCount = 0;
  int _bytesFetched = 0;
  int _segmentsFetched = 0;

  bool get attempted => _attempted;
  bool get canceled => _canceled;

  /// 累计发起的 HTTP 请求数（清单 + 首片），用于取消后新增请求统计。
  int get requestCount => _requestCount;

  /// 累计预取字节数（首片实际读取字节）。
  int get bytesFetched => _bytesFetched;
  int get segmentsFetched => _segmentsFetched;

  static bool due(Duration position, Duration duration) =>
      duration > Duration.zero &&
      position < duration &&
      position.inMilliseconds * 5 >= duration.inMilliseconds * 4;

  /// 取消当前预取并禁止后续请求，直到 [reset]。
  void cancel() {
    _canceled = true;
    _client?.close(force: true);
    _client = null;
  }

  void reset() {
    _client?.close(force: true);
    _client = null;
    _attempted = false;
    _canceled = false;
  }

  /// 解除取消状态但保留累计计数与尝试标记：用于同一集重新进入播放时
  /// 恢复预取能力；是否重复请求由上层 [PrefetchController] 的尝试记录决定。
  void resume() {
    _client?.close(force: true);
    _client = null;
    _canceled = false;
  }

  /// 旧接口：每个清单地址在一次 [reset] 周期内只尝试一次。
  Future<void> start(String url) async {
    if (_attempted) return;
    _attempted = true;
    await prefetch(url);
  }

  /// 预取指定点播清单对应的首片（不做登录、付费、网页嗅探或外部应用）。
  Future<NextEpisodePreloadResult> prefetch(String url) async {
    if (_canceled) {
      return const NextEpisodePreloadResult(failure: 'canceled');
    }
    final requestsBefore = _requestCount;
    final bytesBefore = _bytesFetched;
    final relay = LocalRelay.instance;
    final source = Uri.tryParse(url);
    if (!relay.running ||
        source == null ||
        !{'http', 'https'}.contains(source.scheme) ||
        source.host.isEmpty ||
        source.userInfo.isNotEmpty ||
        !source.path.toLowerCase().endsWith('.m3u8') ||
        relay.isRelayUrl(url)) {
      return NextEpisodePreloadResult(
        started: false,
        requests: _requestCount - requestsBefore,
        failure: 'invalidUrl',
      );
    }
    final client = _client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final outcome = await _fetch(
        client,
        Uri.parse(relay.playUrl(url)),
      ).timeout(const Duration(seconds: 12));
      return NextEpisodePreloadResult(
        started: true,
        firstSegmentFetched: outcome.fetched,
        bytesFetched: _bytesFetched - bytesBefore,
        requests: _requestCount - requestsBefore,
        failure: outcome.failure,
      );
    } catch (_) {
      return NextEpisodePreloadResult(
        started: true,
        requests: _requestCount - requestsBefore,
        bytesFetched: _bytesFetched - bytesBefore,
        failure: _canceled ? 'canceled' : 'fetchFailed',
      );
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }

  Future<({bool fetched, String failure})> _fetch(
    HttpClient client,
    Uri playlist,
  ) async {
    Future<HttpClientResponse> get(Uri url) async {
      _requestCount++;
      final request = await client.getUrl(url);
      request.followRedirects = false;
      return request.close();
    }

    final response = await get(playlist);
    if (response.statusCode != 200) {
      await response.drain<void>();
      return (fetched: false, failure: 'playlistHttp${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 512 * 1024) {
        return (fetched: false, failure: 'playlistTooLarge');
      }
      bytes.addAll(chunk);
    }
    final text = utf8.decode(bytes);
    if (!text.startsWith('#EXTM3U')) {
      return (fetched: false, failure: 'notHls');
    }
    if (!text.contains('#EXT-X-ENDLIST')) {
      return (fetched: false, failure: 'live');
    }
    if (text.contains('#EXT-X-BYTERANGE') ||
        text.contains('#EXT-X-STREAM-INF')) {
      return (fetched: false, failure: 'unsupportedPlaylist');
    }
    final line = const LineSplitter()
        .convert(text)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && !s.startsWith('#'))
        .firstOrNull;
    if (line == null) return (fetched: false, failure: 'emptyPlaylist');
    final segment = Uri.tryParse(line);
    if (segment == null ||
        segment.scheme != playlist.scheme ||
        segment.authority != playlist.authority ||
        segment.path != '/play') {
      return (fetched: false, failure: 'unexpectedSegment');
    }
    final part = await get(segment);
    if (part.statusCode != 200 ||
        part.contentLength <= 0 ||
        part.contentLength > 8 * 1024 * 1024) {
      await part.drain<void>();
      return (fetched: false, failure: 'segmentUnavailable');
    }
    var received = 0;
    await for (final chunk in part) {
      if (_canceled) break;
      received += chunk.length;
      if (received > 8 * 1024 * 1024) break;
    }
    if (_canceled) return (fetched: false, failure: 'canceled');
    _bytesFetched += received;
    _segmentsFetched++;
    return (fetched: received > 0, failure: received > 0 ? '' : 'emptySegment');
  }
}

/// 预取未启动/取消的原因。
enum PrefetchSkipReason {
  none('none', '允许'),
  disabled('disabled', '预取已关闭'),
  notPlaying('notPlaying', '当前未在播放'),
  stalled('stalled', '当前播放卡顿，优先当前播放'),
  memberDisallowed('memberDisallowed', '当前成员不允许预取'),
  unsupportedPlatform('unsupportedPlatform', '当前平台不支持预取'),
  networkNotWifi('networkNotWifi', '仅 Wi-Fi 预取：当前不是 Wi-Fi'),
  networkUnknown('networkUnknown', '仅 Wi-Fi 预取：网络类型未知'),
  budgetUnknown('budgetUnknown', '无法判断空间或流量预算，保守停止'),
  spaceInsufficient('spaceInsufficient', '剩余空间不足'),
  trafficInsufficient('trafficInsufficient', '预取流量超出上限'),
  noNextEpisode('noNextEpisode', '已是最后一集，没有下一集'),
  unsupportedToken('unsupportedToken', '下一集身份不可信'),
  workChanged('workChanged', '已换剧或换集，取消预取'),
  alreadyAttempted('alreadyAttempted', '该集已预取过'),
  canceled('canceled', '预取已取消'),
  unsupportedSource('unsupportedSource', '该来源不支持预取'),
  fetchFailed('fetchFailed', '预取未成功');

  const PrefetchSkipReason(this.wire, this.label);

  final String wire;
  final String label;

  static PrefetchSkipReason fromWire(String? raw) {
    for (final value in PrefetchSkipReason.values) {
      if (value.wire == raw) return value;
    }
    return PrefetchSkipReason.none;
  }
}

class PrefetchDecision {
  const PrefetchDecision({
    required this.allowed,
    required this.reason,
    required this.message,
  });

  final bool allowed;
  final PrefetchSkipReason reason;
  final String message;

  String get reasonWire => reason.wire;
}

/// 预取门控（纯函数，便于开关对照与边界测试）。
class PrefetchGate {
  const PrefetchGate._();

  static PrefetchDecision evaluate({
    required PrefetchSettings settings,
    required PrefetchEnvironment env,
    required int nextIndex,
    required int episodeCount,
    int? bytesNeeded,
  }) {
    PrefetchDecision deny(PrefetchSkipReason reason, [String? message]) =>
        PrefetchDecision(
          allowed: false,
          reason: reason,
          message: message ?? reason.label,
        );
    if (!settings.enabled) return deny(PrefetchSkipReason.disabled);
    if (!env.memberAllowed) {
      return deny(PrefetchSkipReason.memberDisallowed);
    }
    if (!env.platformSupportsPrefetch) {
      return deny(PrefetchSkipReason.unsupportedPlatform);
    }
    if (!env.isPlaying) return deny(PrefetchSkipReason.notPlaying);
    if (env.isStalled) return deny(PrefetchSkipReason.stalled);
    final network = env.networkType.trim().toLowerCase();
    if (settings.wifiOnly) {
      if (network == 'unknown' || network.isEmpty) {
        return deny(PrefetchSkipReason.networkUnknown);
      }
      if (network != 'wifi' && network != 'ethernet') {
        return deny(PrefetchSkipReason.networkNotWifi);
      }
    } else if (network.isEmpty) {
      return deny(PrefetchSkipReason.networkUnknown);
    }
    if (nextIndex < 0 || nextIndex >= episodeCount) {
      return deny(PrefetchSkipReason.noNextEpisode);
    }
    final needed = bytesNeeded ?? settings.estimatedSegmentBytes;
    final free = env.freeBytes;
    final traffic = env.trafficUsedBytes;
    if (free == null || traffic == null) {
      return deny(PrefetchSkipReason.budgetUnknown);
    }
    if (needed <= 0) {
      return deny(PrefetchSkipReason.budgetUnknown);
    }
    if (settings.spaceLimitMb > 0) {
      final limit = settings.spaceLimitMb * 1024 * 1024;
      if (needed > limit) {
        return deny(PrefetchSkipReason.spaceInsufficient);
      }
    }
    if (free < needed) {
      return deny(PrefetchSkipReason.spaceInsufficient);
    }
    if (settings.trafficLimitMb > 0) {
      final limit = settings.trafficLimitMb * 1024 * 1024;
      if (traffic + needed > limit) {
        return deny(PrefetchSkipReason.trafficInsufficient);
      }
    }
    return const PrefetchDecision(
      allowed: true,
      reason: PrefetchSkipReason.none,
      message: '',
    );
  }
}

/// 预取目标（可信剧集 token + 可刷新到点播清单的地址；由宿主按当前作品提供）。
class PrefetchEpisodeTarget {
  const PrefetchEpisodeTarget({
    required this.workId,
    required this.episodeToken,
    required this.url,
  });

  final String workId;
  final String episodeToken;
  final String url;
}

class PrefetchEpisodeOutcome {
  const PrefetchEpisodeOutcome({
    required this.workId,
    required this.episodeToken,
    required this.url,
    required this.decision,
    this.started = false,
    this.firstSegmentFetched = false,
    this.bytesFetched = 0,
    this.requests = 0,
    this.failure = '',
  });

  final String workId;
  final String episodeToken;
  final String url;
  final PrefetchDecision decision;
  final bool started;
  final bool firstSegmentFetched;
  final int bytesFetched;
  final int requests;
  final String failure;

  /// 只命中首片；整集是否可离线观看必须由完整下载校验决定。
  bool get partial => true;
  bool get wholeEpisodeAvailable => false;
  bool get ok => decision.allowed && started && firstSegmentFetched;

  Map<String, dynamic> toJson() => {
    'workId': workId,
    'episodeToken': episodeToken,
    'decision': decision.reasonWire,
    'started': started,
    'firstSegmentFetched': firstSegmentFetched,
    'partial': partial,
    'wholeEpisodeAvailable': wholeEpisodeAvailable,
    'bytesFetched': bytesFetched,
    'requests': requests,
    'failure': failure,
  };
}

/// 预取统计（供开关对照证据：当前流量、预取流量、首帧、卡顿、取消后新增请求与命中）。
class PrefetchStats {
  int currentTrafficBytes = 0;
  int prefetchTrafficBytes = 0;
  int firstFrameMs = 0;
  int stallCount = 0;
  int prefetchRequests = 0;
  int hits = 0;
  int misses = 0;
  int episodesStarted = 0;
  int episodesPartial = 0;
  int cancelEvents = 0;
  int cancelRequestBaseline = 0;
  bool cancelBaselineSet = false;
  final List<Map<String, dynamic>> samples = <Map<String, dynamic>>[];

  /// 逐目标尝试记录（含被门控跳过、取消、失败与成功；不含地址/域名）。
  final List<Map<String, dynamic>> attempts = <Map<String, dynamic>>[];

  /// 宿主在播放器里记录当前播放的流量/首帧/卡顿。
  void recordCurrentPlayback({
    int? trafficBytes,
    int? firstFrameMs,
    int? stallCount,
  }) {
    if (trafficBytes != null) currentTrafficBytes = trafficBytes;
    if (firstFrameMs != null) this.firstFrameMs = firstFrameMs;
    if (stallCount != null) this.stallCount = stallCount;
  }

  /// 宿主在播放器起播时记录是否命中预取首片。
  void recordPlaybackHit({required bool hit}) {
    if (hit) {
      hits++;
    } else {
      misses++;
    }
  }

  void recordCancel(int requestsSoFar) {
    cancelEvents++;
    cancelBaselineSet = true;
    cancelRequestBaseline = requestsSoFar;
  }

  void recordPrefetch({
    required int bytes,
    required int requests,
    required bool hit,
  }) {
    prefetchTrafficBytes += bytes;
    prefetchRequests += requests;
    episodesStarted++;
    if (hit) {
      episodesPartial++;
    } else {
      misses++;
    }
  }

  /// 记录一次预取尝试（无论是否真正发起请求）；流量/请求按实际发生累计，
  /// 成功起播的集数由 [recordEpisodeStarted] 单独累计，避免取消/失败被算作命中。
  void recordAttempt({
    required String workId,
    required String episodeToken,
    required String decision,
    required bool started,
    required bool firstSegmentFetched,
    required int bytes,
    required int requests,
    required String failure,
    String label = '',
  }) {
    prefetchTrafficBytes += bytes;
    prefetchRequests += requests;
    attempts.add(<String, dynamic>{
      'workId': workId,
      'episodeToken': episodeToken,
      'decision': decision,
      'started': started,
      'firstSegmentFetched': firstSegmentFetched,
      'bytesFetched': bytes,
      'requests': requests,
      'failure': failure,
      'label': ?label.isEmpty ? null : label,
      'atMs': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 仅在预取实际发起并返回后调用：累计启动集数与命中/未命中。
  void recordEpisodeStarted({required bool hit}) {
    episodesStarted++;
    if (hit) {
      episodesPartial++;
    } else {
      misses++;
    }
  }

  /// 取消后新增请求数 = 当前累计请求数 - 取消时的基线。
  int requestsAfterCancel(int currentRequests) {
    if (!cancelBaselineSet) return 0;
    return math.max(0, currentRequests - cancelRequestBaseline);
  }

  /// 生成一次开关对照样本（相同样片/带宽/网络条件下记录）。
  Map<String, dynamic> sample({
    required String label,
    required bool prefetchEnabled,
    required int currentRequests,
    String networkType = '',
    int? bandwidthKbps,
    String? sampleId,
  }) {
    final entry = <String, dynamic>{
      'label': label,
      'prefetchEnabled': prefetchEnabled,
      'networkType': networkType,
      'bandwidthKbps': ?bandwidthKbps,
      'sampleId': ?sampleId,
      'currentTrafficBytes': currentTrafficBytes,
      'prefetchTrafficBytes': prefetchTrafficBytes,
      'prefetchRequests': prefetchRequests,
      'firstFrameMs': firstFrameMs,
      'stallCount': stallCount,
      'hits': hits,
      'misses': misses,
      'episodesStarted': episodesStarted,
      'episodesPartial': episodesPartial,
      'cancelEvents': cancelEvents,
      'requestsAfterCancel': requestsAfterCancel(currentRequests),
      'attempts': attempts.length,
      'wholeEpisodeAvailable': false,
      'atMs': DateTime.now().millisecondsSinceEpoch,
    };
    samples.add(entry);
    return entry;
  }

  Map<String, dynamic> toJson() => {
    'currentTrafficBytes': currentTrafficBytes,
    'prefetchTrafficBytes': prefetchTrafficBytes,
    'firstFrameMs': firstFrameMs,
    'stallCount': stallCount,
    'prefetchRequests': prefetchRequests,
    'hits': hits,
    'misses': misses,
    'episodesStarted': episodesStarted,
    'episodesPartial': episodesPartial,
    'cancelEvents': cancelEvents,
    'attempts': attempts,
    'samples': samples,
  };
}

/// 连播预取控制器：门控 + 下一集/后两集 + 取消条件 + 尝试记录 + 统计。
///
/// 由 A 在播放器生命周期中调用：
/// - 打开/切换剧集时先 `cancel()` 再 [startEpisode]（[startEpisode] 会解除
///   取消状态，但保留尝试记录，同一资源不会因恢复而反复请求）；
/// - 播放进度到 80% 时调用 [prefetchAhead]/[requestPrefetch]，传入可信下一集
///   （及下下集）目标；
/// - 卡顿、暂停、换剧/换集、切档、禁用连播、权限收回、空间不足、末集时调用
///   [updateEnvironment] / [cancel] / [updateSettings]；
/// - 临时取消（卡顿/暂停）后同一集恢复可调用 [resume] 或再次 [startEpisode]；
/// - 控件读写 [settings]（[PrefetchSettings]）。
///
/// 流量预算语义：`PrefetchEnvironment.trafficUsedBytes` 是调用时刻宿主已统计
/// 的已用流量（若宿主按 [PrefetchStats.prefetchTrafficBytes] 统计则已含此前
/// 预取）；本次调用内新产生的预取字节由控制器内部累计，不会与入参重复相加。
class PrefetchController {
  PrefetchController({
    PrefetchSettings settings = const PrefetchSettings(),
    PrefetchStats? stats,
  }) : stats = stats ?? PrefetchStats() {
    _settings = settings;
  }

  PrefetchSettings _settings = const PrefetchSettings();
  final PrefetchStats stats;
  final NextEpisodePreload _preload = NextEpisodePreload();
  final Set<String> _attemptedKeys = <String>{};
  final Set<String> _attemptedUrls = <String>{};
  bool _canceled = false;
  String? _workId;
  String? _episodeToken;
  PrefetchEnvironment? _latestEnv;

  PrefetchSettings get settings => _settings;
  bool get isCanceled => _canceled;
  int get requestCount => _preload.requestCount;
  int get bytesFetched => _preload.bytesFetched;
  String? get activeWorkId => _workId;
  String? get activeEpisodeToken => _episodeToken;

  /// 是否已尝试过该集（含取消/失败），用于避免同一资源重复请求。
  bool hasAttempted(String workId, String episodeToken) =>
      _attemptedKeys.contains('$workId|$episodeToken');

  /// 更新设置；关闭预取或关闭连播时立即取消在途预取。
  void updateSettings(PrefetchSettings next) {
    final wasEnabled = _settings.enabled;
    _settings = next;
    if (!next.enabled && wasEnabled) cancel();
  }

  /// 换剧 / 换集 / 新播放会话：解除取消并记录当前作品与集。
  ///
  /// 同一集重新进入（例如卡顿/暂停取消后恢复）只解除取消状态，不重置尝试
  /// 记录；换剧/换集时重置底层预取器（关闭旧连接、解除取消），尝试记录仍
  /// 保留，已尝试过的资源不会再次请求。
  void startEpisode({required String workId, required String episodeToken}) {
    final same = _workId == workId && _episodeToken == episodeToken;
    if (same) {
      if (_canceled) {
        _canceled = false;
        _preload.resume();
      }
    } else {
      _preload.reset();
      _canceled = false;
    }
    _workId = workId;
    _episodeToken = episodeToken;
  }

  /// 解除取消状态（保留尝试记录与累计统计）；用于卡顿/暂停等临时取消后
  /// 同一集恢复。返回是否确实解除了取消。
  bool resume() {
    if (!_canceled) return false;
    _canceled = false;
    _preload.resume();
    return true;
  }

  /// 播放器状态更新：卡顿、暂停播放、权限收回、换剧/换集时立即取消。
  bool updateEnvironment(PrefetchEnvironment env) {
    _latestEnv = env;
    final switched =
        (env.activeWorkId != null &&
            _workId != null &&
            env.activeWorkId != _workId) ||
        (env.activeEpisodeToken != null &&
            _episodeToken != null &&
            env.activeEpisodeToken != _episodeToken);
    if (env.isStalled ||
        !env.isPlaying ||
        !env.memberAllowed ||
        !env.platformSupportsPrefetch ||
        switched) {
      cancel();
      return true;
    }
    return false;
  }

  /// 取消在途预取并禁止后续请求，直到 [startEpisode] 或 [resume]。
  void cancel() {
    if (_canceled) return;
    _canceled = true;
    _preload.cancel();
    stats.recordCancel(_preload.requestCount);
  }

  PrefetchEnvironment _budgetEnv(
    PrefetchEnvironment base, {
    int consumedInCall = 0,
  }) => base.copyWith(
    freeBytes: base.freeBytes == null
        ? null
        : math.max(0, base.freeBytes! - consumedInCall),
    trafficUsedBytes: base.trafficUsedBytes == null
        ? null
        : base.trafficUsedBytes! + consumedInCall,
  );

  void _recordOutcome(PrefetchEpisodeOutcome outcome, {String label = ''}) {
    stats.recordAttempt(
      workId: outcome.workId,
      episodeToken: outcome.episodeToken,
      decision: outcome.decision.reasonWire,
      started: outcome.started,
      firstSegmentFetched: outcome.firstSegmentFetched,
      bytes: outcome.bytesFetched,
      requests: outcome.requests,
      failure: outcome.failure,
      label: label,
    );
  }

  PrefetchEpisodeOutcome _skipped({
    required PrefetchEpisodeTarget target,
    required PrefetchDecision decision,
    String label = '',
  }) {
    final outcome = PrefetchEpisodeOutcome(
      workId: target.workId,
      episodeToken: target.episodeToken,
      url: target.url,
      decision: decision,
    );
    _recordOutcome(outcome, label: label);
    return outcome;
  }

  /// 兼容旧调用：尝试预取单个地址（受门控与取消约束）。
  Future<PrefetchEpisodeOutcome> prefetchOne({
    required PrefetchEpisodeTarget target,
    required PrefetchEnvironment env,
    required int nextIndex,
    required int episodeCount,
    String label = '',
  }) async {
    if (_canceled) {
      return _skipped(
        target: target,
        decision: const PrefetchDecision(
          allowed: false,
          reason: PrefetchSkipReason.canceled,
          message: '预取已取消',
        ),
        label: label,
      );
    }
    final decision = _decide(
      target: target,
      env: env,
      nextIndex: nextIndex,
      episodeCount: episodeCount,
    );
    if (!decision.allowed) {
      return _skipped(target: target, decision: decision, label: label);
    }
    final key = '${target.workId}|${target.episodeToken}';
    _attemptedKeys.add(key);
    final urlKey = target.url.trim();
    if (urlKey.isNotEmpty) _attemptedUrls.add(urlKey);
    final requestsBefore = _preload.requestCount;
    final bytesBefore = _preload.bytesFetched;
    final result = await _preload.prefetch(target.url);
    final requests = _preload.requestCount - requestsBefore;
    final bytes = _preload.bytesFetched - bytesBefore;
    final hit = result.firstSegmentFetched;
    final outcome = PrefetchEpisodeOutcome(
      workId: target.workId,
      episodeToken: target.episodeToken,
      url: target.url,
      decision: decision,
      started: result.started,
      firstSegmentFetched: hit,
      bytesFetched: bytes,
      requests: requests,
      failure: result.failure,
    );
    _recordOutcome(outcome, label: label);
    if (result.started) stats.recordEpisodeStarted(hit: hit);
    return outcome;
  }

  /// 统一预取入口（A 的播放器 80% 进度只调用这一入口）：
  /// 与 [prefetchAhead] 等价，按当前设置预取接下来 1 集或 2 集首片。
  Future<List<PrefetchEpisodeOutcome>> requestPrefetch({
    required List<PrefetchEpisodeTarget> upcoming,
    required PrefetchEnvironment env,
    required int currentIndex,
    required int episodeCount,
  }) => prefetchAhead(
    upcoming: upcoming,
    env: env,
    currentIndex: currentIndex,
    episodeCount: episodeCount,
  );

  /// 按设置预取接下来的 1 集或 2 集（每集仅首片）。
  ///
  /// [upcoming] 为当前集之后的候选（可信 token + 地址），最多取
  /// [PrefetchSettings.maxEpisodes] 个；任何门控失败立即停止。
  /// 预算按“本次计划预取的总集数 × 单集首片预估字节”整体校验空间/流量，
  /// 第 2 集开始前再按第 1 集实际消耗扣减剩余预算，避免两集叠加超限。
  Future<List<PrefetchEpisodeOutcome>> prefetchAhead({
    required List<PrefetchEpisodeTarget> upcoming,
    required PrefetchEnvironment env,
    required int currentIndex,
    required int episodeCount,
  }) async {
    _latestEnv = env;
    final outcomes = <PrefetchEpisodeOutcome>[];
    PrefetchEpisodeTarget fallbackTarget() => upcoming.isNotEmpty
        ? upcoming.first
        : PrefetchEpisodeTarget(
            workId: _workId ?? '',
            episodeToken: _episodeToken ?? '',
            url: '',
          );
    if (_canceled) {
      outcomes.add(
        _skipped(
          target: fallbackTarget(),
          decision: const PrefetchDecision(
            allowed: false,
            reason: PrefetchSkipReason.canceled,
            message: '预取已取消',
          ),
        ),
      );
      return outcomes;
    }
    final maxCount = _settings.maxEpisodes;
    if (maxCount <= 0) {
      final decision = PrefetchGate.evaluate(
        settings: _settings,
        env: env,
        nextIndex: currentIndex + 1,
        episodeCount: episodeCount,
      );
      outcomes.add(_skipped(target: fallbackTarget(), decision: decision));
      return outcomes;
    }
    final remainingEpisodes = episodeCount - (currentIndex + 1);
    if (remainingEpisodes <= 0 || upcoming.isEmpty) {
      final decision = PrefetchGate.evaluate(
        settings: _settings,
        env: env,
        nextIndex: currentIndex + 1,
        episodeCount: episodeCount,
      );
      outcomes.add(_skipped(target: fallbackTarget(), decision: decision));
      return outcomes;
    }
    final plannedCount = math.min(
      math.min(upcoming.length, maxCount),
      remainingEpisodes,
    );
    final estimate = _settings.estimatedSegmentBytes;
    final totalNeeded = estimate > 0 ? estimate * plannedCount : estimate;
    // 先按本次计划预取的总预算做一次整体门控：空间/流量不足以覆盖
    // 一集或两集总预算时整次不启动（不会先发第 1 集再发现第 2 集超限）。
    final totalDecision = PrefetchGate.evaluate(
      settings: _settings,
      env: _budgetEnv(env),
      nextIndex: currentIndex + 1,
      episodeCount: episodeCount,
      bytesNeeded: totalNeeded,
    );
    if (!totalDecision.allowed) {
      outcomes.add(_skipped(target: upcoming.first, decision: totalDecision));
      return outcomes;
    }
    var consumedBytes = 0;
    for (var i = 0; i < plannedCount; i++) {
      final target = upcoming[i];
      final index = currentIndex + 1 + i;
      if (_canceled) {
        outcomes.add(
          _skipped(
            target: target,
            decision: const PrefetchDecision(
              allowed: false,
              reason: PrefetchSkipReason.canceled,
              message: '预取已取消',
            ),
          ),
        );
        break;
      }
      final latest = _latestEnv ?? env;
      // 已实际消耗的预取字节从剩余空间/可用流量中扣除（仅本次调用内累计，
      // 避免与宿主已刷新进 env 的此前预取重复计算）。
      final budgetEnv = _budgetEnv(latest, consumedInCall: consumedBytes);
      final decision = _decide(
        target: target,
        env: budgetEnv,
        nextIndex: index,
        episodeCount: episodeCount,
      );
      if (!decision.allowed) {
        outcomes.add(_skipped(target: target, decision: decision));
        break;
      }
      final outcome = await prefetchOne(
        target: target,
        env: budgetEnv,
        nextIndex: index,
        episodeCount: episodeCount,
      );
      outcomes.add(outcome);
      consumedBytes += outcome.bytesFetched;
      if (_canceled) break;
      if (!outcome.started) break;
      // 首集失败不继续消耗预算。
      if (!outcome.firstSegmentFetched) break;
    }
    return outcomes;
  }

  PrefetchDecision _decide({
    required PrefetchEpisodeTarget target,
    required PrefetchEnvironment env,
    required int nextIndex,
    required int episodeCount,
  }) {
    if (!isTrustedEpisodeToken(target.episodeToken)) {
      return const PrefetchDecision(
        allowed: false,
        reason: PrefetchSkipReason.unsupportedToken,
        message: '下一集身份不可信',
      );
    }
    if (env.activeWorkId != null &&
        env.activeWorkId!.isNotEmpty &&
        target.workId != env.activeWorkId) {
      return const PrefetchDecision(
        allowed: false,
        reason: PrefetchSkipReason.workChanged,
        message: '已换剧，取消预取',
      );
    }
    if (_workId != null && target.workId != _workId) {
      return const PrefetchDecision(
        allowed: false,
        reason: PrefetchSkipReason.workChanged,
        message: '已换剧，取消预取',
      );
    }
    final key = '${target.workId}|${target.episodeToken}';
    if (_attemptedKeys.contains(key)) {
      return const PrefetchDecision(
        allowed: false,
        reason: PrefetchSkipReason.alreadyAttempted,
        message: '该集已预取过',
      );
    }
    final urlKey = target.url.trim();
    if (urlKey.isNotEmpty && _attemptedUrls.contains(urlKey)) {
      return const PrefetchDecision(
        allowed: false,
        reason: PrefetchSkipReason.alreadyAttempted,
        message: '该资源已预取过',
      );
    }
    return PrefetchGate.evaluate(
      settings: _settings,
      env: env,
      nextIndex: nextIndex,
      episodeCount: episodeCount,
    );
  }

  void dispose() {
    cancel();
    _preload.reset();
  }
}
