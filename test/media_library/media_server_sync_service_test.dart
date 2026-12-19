// 06C 服务器同步：本机真实 HTTP 服务器 + 真实客户端，验证绑定、开关、收发、重试与拉取。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/media_server.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/media/media_server_service.dart';
import 'package:kniephos/services/media/media_server_sync.dart';
import 'package:kniephos/services/media/media_server_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockJellyfin {
  late HttpServer _server;
  final List<String> requests = [];
  final List<String> progressBodies = [];
  int failProgress = 0;
  int remotePositionMs = 300000;
  String remoteDate = '2023-11-14T22:13:20Z';

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final body = await utf8.decoder.bind(request).join();
    final token = request.headers.value('X-Emby-Token') ?? '';
    var status = 200;
    Object? payload;
    if (token != 'secret-token') {
      status = 401;
    } else if (request.method == 'GET' && path == '/System/Info') {
      payload = {
        'ServerName': 'Mock Jellyfin',
        'Version': '10.8.13',
        'Id': 'mock',
      };
    } else if (request.method == 'GET' && path == '/Users/Me') {
      payload = {'Id': 'u1', 'Name': '小明'};
    } else if (request.method == 'GET' && path == '/Users/u1/Items/item9') {
      payload = {
        'Id': 'item9',
        'Name': '剧集 1',
        'RunTimeTicks': 6000000000,
        'UserData': {
          'PlaybackPositionTicks': remotePositionMs * 10000,
          'Played': false,
          'LastPlayedDate': remoteDate,
        },
      };
    } else if (request.method == 'GET' && path == '/Items/item9') {
      payload = {
        'Id': 'item9',
        'Chapters': [
          {'Name': '开场', 'StartPositionTicks': 0},
        ],
        'Trickplay': {'0': 1},
      };
    } else if (request.method == 'GET' &&
        path == '/Items/item9/IntroSegments') {
      payload = {'IntroSegments': []};
    } else if (request.method == 'POST' &&
        path == '/Sessions/Playing/Progress') {
      progressBodies.add(body);
      if (failProgress > 0) {
        failProgress--;
        status = 503;
      } else {
        status = 204;
      }
    } else if (request.method == 'POST' &&
        path == '/Users/u1/PlayedItems/item9') {
      status = 204;
    } else {
      status = 404;
    }
    requests.add(
      '${request.method} $path token=${token.isEmpty ? 'none' : 'present'} status=$status',
    );
    request.response.statusCode = status;
    if (payload != null) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(payload));
    }
    await request.response.close();
  }
}

class _SlowPushClient extends MediaServerService {
  _SlowPushClient(super.store, super.http);

  final Completer<void> gate = Completer<void>();
  int pushCalls = 0;

  @override
  Future<bool> pushProgress(
    MediaServer server,
    String userId,
    MediaServerPlaybackReport report,
  ) async {
    pushCalls++;
    await gate.future;
    return super.pushProgress(server, userId, report);
  }
}

void main() {
  late SharedPreferences prefs;
  late LocalStore store;
  late AppHttp http;
  late MediaServerService client;
  late MediaServerSyncService sync;
  late _MockJellyfin mock;
  late MediaServer server;

  MediaServer serverWith(String baseUrl, {String key = 'secret-token'}) =>
      MediaServer(
        id: 'server-1',
        kind: MediaServerKind.jellyfin,
        name: 'Mock',
        baseUrl: baseUrl,
        apiKey: key,
        userId: 'u1',
        userName: '小明',
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    store = LocalStore(prefs);
    http = AppHttp();
    client = MediaServerService(store, http);
    sync = MediaServerSyncService(store, client);
    mock = _MockJellyfin();
    await mock.start();
    server = serverWith(mock.baseUrl);
  });

  tearDown(() async {
    MediaServerSyncService.incognitoProbe = null;
    http.close();
    await mock.close();
  });

  test('默认关闭零请求；开启后真实发送且重复回执不重发', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
      serverUserName: '小明',
    );
    expect(sync.isEnabled(binding.bindingId), isFalse);
    expect(
      sync.reportLocal(
        memberId: 'viewer-a',
        binding: binding,
        itemId: 'item9',
        positionMs: 120000,
        played: false,
        eventId: 'e1',
      ),
      isFalse,
    );
    var outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
    );
    expect(outcome.skipped, isTrue);
    expect(mock.requests, isEmpty);

    await sync.setEnabled(binding.bindingId, true);
    expect(
      sync.reportLocal(
        memberId: 'viewer-a',
        binding: binding,
        itemId: 'item9',
        positionMs: 120000,
        played: false,
        eventId: 'e1',
      ),
      isTrue,
    );
    outcome = await sync.flush(server: server, bindingId: binding.bindingId);
    expect(outcome.sent, 1);
    expect(outcome.failed, 0);
    expect(sync.pendingCount(binding.bindingId), 0);
    expect(
      mock.requests.any(
        (line) =>
            line.startsWith('POST /Sessions/Playing/Progress token=present'),
      ),
      isTrue,
    );
    final body = jsonDecode(mock.progressBodies.single) as Map<String, dynamic>;
    expect(body['ItemId'], 'item9');
    expect(body['PositionTicks'], 1200000000);
    expect(body['IsPaused'], isTrue);
    expect(mock.progressBodies.single, isNot(contains('secret-token')));
    expect(mock.progressBodies.single, isNot(contains('http')));

    final before = mock.progressBodies.length;
    outcome = await sync.flush(server: server, bindingId: binding.bindingId);
    expect(outcome.sent, 0);
    expect(mock.progressBodies.length, before);

    // 队列与状态持久化不含令牌、地址或请求头。
    final stored = store.readRawMeta(MediaServerSyncService.documentKey) ?? '';
    expect(stored, isNotEmpty);
    expect(stored, isNot(contains('secret-token')));
    expect(stored, isNot(contains('http://')));
    // 脱敏审计：只记录方法、路径、是否带令牌与状态码。
    // ignore: avoid_print
    print('MOCK_REQUESTS ${mock.requests.join(' | ')}');
  });

  test('服务器拒绝保留待重试；离线后重连补发', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 90000,
      played: false,
      eventId: 'retry-1',
    );
    mock.failProgress = 1;
    var outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
    );
    expect(outcome.failed, 1);
    expect(sync.pendingCount(binding.bindingId), 1);
    expect(sync.statusOf(binding.bindingId).lastError, isNotEmpty);

    outcome = await sync.flush(server: server, bindingId: binding.bindingId);
    expect(outcome.sent, 1);
    expect(sync.pendingCount(binding.bindingId), 0);

    // 模拟服务器离线：连接被拒绝时保留队列；恢复地址后补发。
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 100000,
      played: false,
      eventId: 'offline-1',
    );
    final offlineServer = serverWith('http://127.0.0.1:1');
    outcome = await sync.flush(
      server: offlineServer,
      bindingId: binding.bindingId,
    );
    expect(outcome.failed, 1);
    expect(sync.pendingCount(binding.bindingId), 1);

    outcome = await sync.flush(server: server, bindingId: binding.bindingId);
    expect(outcome.sent, 1);
    expect(sync.pendingCount(binding.bindingId), 0);
  });

  test('拉取远端进度、比较新旧且不回发拉取数据', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    final remote = await sync.pull(
      server: server,
      bindingId: binding.bindingId,
      itemId: 'item9',
    );
    expect(remote, isNotNull);
    expect(remote!.positionMs, 300000);
    expect(sync.statusOf(binding.bindingId).lastError, isEmpty);

    final same = sync.decide(
      bindingId: binding.bindingId,
      itemId: 'item9',
      remote: remote,
      localPositionMs: 300000,
      localUpdatedAtMs: 0,
      localPlayed: false,
    );
    expect(same.action, MediaServerSyncAction.none);
    expect(same.reason, isNotEmpty);

    final localNewer = sync.decide(
      bindingId: binding.bindingId,
      itemId: 'item9',
      remote: remote,
      localPositionMs: 400000,
      localUpdatedAtMs: remote.updatedAtMs + 1,
      localPlayed: false,
    );
    expect(localNewer.action, MediaServerSyncAction.push);

    final remoteNewer = sync.decide(
      bindingId: binding.bindingId,
      itemId: 'item9',
      remote: remote,
      localPositionMs: 200000,
      localUpdatedAtMs: remote.updatedAtMs - 1,
      localPlayed: false,
    );
    expect(remoteNewer.action, MediaServerSyncAction.pull);

    // 远端已看完、本地未看完 → 拉取，不把本地进度推回。
    final remotePlayed = MediaServerRemoteProgress(
      itemId: 'item9',
      positionMs: 600000,
      durationMs: 600000,
      played: true,
      updatedAtMs: remote.updatedAtMs + 10,
    );
    final replay = sync.decide(
      bindingId: binding.bindingId,
      itemId: 'item9',
      remote: remotePlayed,
      localPositionMs: 5000,
      localUpdatedAtMs: remote.updatedAtMs,
      localPlayed: false,
    );
    expect(replay.action, MediaServerSyncAction.choose);
    expect(replay.reason, contains('看完'));

    expect(
      sync.reportLocal(
        memberId: 'viewer-a',
        binding: binding,
        itemId: 'item9',
        positionMs: 400000,
        played: false,
        eventId: 'push-newer',
      ),
      isTrue,
    );
    final outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
    );
    expect(outcome.sent, 1);
    final body = jsonDecode(mock.progressBodies.single) as Map<String, dynamic>;
    expect(body['PositionTicks'], 4000000000);

    // 拉取数据本身不会入队（服务只记录快照，不入队 origin=pull）。
    expect(sync.pendingCount(binding.bindingId), 0);
    final decisionAfter = sync.decide(
      bindingId: binding.bindingId,
      itemId: 'item9',
      remote: remote,
      localPositionMs: 300000,
      localUpdatedAtMs: 0,
      localPlayed: false,
    );
    expect(decisionAfter.action, MediaServerSyncAction.none);
  });

  test('切服务器用户/解绑/无痕：不读取也不发送旧队列', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 5000,
      played: false,
      eventId: 'old-user',
    );
    expect(sync.pendingCount(binding.bindingId), 1);

    final switched = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u2',
    );
    expect(switched.bindingId, isNot(binding.bindingId));
    expect(sync.pendingCount(switched.bindingId), 0);
    expect(
      sync.reportLocal(
        memberId: 'viewer-a',
        binding: binding,
        itemId: 'item9',
        positionMs: 6000,
        played: false,
        eventId: 'stale',
      ),
      isFalse,
    );
    final outcome = await sync.flush(
      server: server,
      bindingId: switched.bindingId,
    );
    expect(outcome.sent, 0);
    expect(mock.requests, isEmpty);

    await sync.unbind(switched.bindingId);
    expect(sync.bindingFor(memberId: 'viewer-a', serverId: server.id), isNull);

    final again = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(again.bindingId, true);
    expect(
      sync.reportLocal(
        memberId: 'viewer-a',
        binding: again,
        itemId: 'item9',
        positionMs: 7000,
        played: false,
        eventId: 'incognito',
        allowReport: false,
      ),
      isFalse,
    );
    MediaServerSyncService.incognitoProbe = () => true;
    expect(
      sync.reportLocal(
        memberId: 'viewer-a',
        binding: again,
        itemId: 'item9',
        positionMs: 8000,
        played: false,
        eventId: 'incognito-hook',
      ),
      isFalse,
    );
    MediaServerSyncService.incognitoProbe = null;
    expect(mock.requests, isEmpty);
  });

  test('认证失败/条目缺失保留本地记录；能力探测覆盖 Jellyfin 与 Emby', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    final bad = serverWith(mock.baseUrl, key: 'bad-token');
    final failed = await sync.pull(
      server: bad,
      bindingId: binding.bindingId,
      itemId: 'item9',
    );
    expect(failed, isNull);
    expect(sync.statusOf(binding.bindingId).lastError, isNotEmpty);

    final missing = await sync.pull(
      server: server,
      bindingId: binding.bindingId,
      itemId: 'missing-item',
    );
    expect(missing, isNull);
    expect(sync.statusOf(binding.bindingId).lastError, isNotEmpty);

    final capabilities = await client.probeCapabilities(
      server,
      itemId: 'item9',
    );
    expect(capabilities.has(MediaServerCapability.nativeProgress), isTrue);
    expect(capabilities.has(MediaServerCapability.nativeWatched), isTrue);
    expect(capabilities.has(MediaServerCapability.chapters), isTrue);
    expect(capabilities.has(MediaServerCapability.trickplay), isTrue);
    expect(capabilities.has(MediaServerCapability.introSegments), isTrue);

    final emby = MediaServer(
      id: 'server-emby',
      kind: MediaServerKind.emby,
      name: 'Mock Emby',
      baseUrl: mock.baseUrl,
      apiKey: 'secret-token',
      userId: 'u1',
    );
    final embyCapabilities = await client.probeCapabilities(
      emby,
      itemId: 'item9',
    );
    expect(embyCapabilities.has(MediaServerCapability.nativeProgress), isTrue);
    expect(
      mock.requests.every((line) => !line.contains('secret-token')),
      isTrue,
    );
  });

  test('发送前逐项复核成员、授权、无痕与解锁状态', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 10000,
      played: false,
      eventId: 'guard-1',
    );

    var outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-b',
    );
    expect(outcome.skipped, isTrue);
    expect(outcome.reason, contains('成员'));
    expect(mock.requests, isEmpty);

    outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
      stillAuthorized: () => false,
    );
    expect(outcome.skipped, isTrue);
    expect(outcome.reason, contains('授权'));
    expect(mock.requests, isEmpty);

    outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
      allowReport: false,
    );
    expect(outcome.skipped, isTrue);
    expect(mock.requests, isEmpty);
    expect(sync.pendingCount(binding.bindingId), 1);

    outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
    );
    expect(outcome.sent, 1);
    expect(sync.pendingCount(binding.bindingId), 0);
  });

  test('关闭前已有待发：不发送、不丢队列，重新开启后补发', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 15000,
      played: false,
      eventId: 'pending-before-off',
    );
    await sync.setEnabled(binding.bindingId, false);
    var outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
    );
    expect(outcome.skipped, isTrue);
    expect(outcome.reason, contains('关闭'));
    expect(sync.pendingCount(binding.bindingId), 1);
    expect(mock.requests, isEmpty);

    await sync.setEnabled(binding.bindingId, true);
    outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
    );
    expect(outcome.sent, 1);
    expect(sync.pendingCount(binding.bindingId), 0);
    expect(mock.progressBodies, hasLength(1));
  });

  test('发送中解绑：已发出的不回滚，剩余项不再发送', () async {
    final slow = _SlowPushClient(store, http);
    final slowSync = MediaServerSyncService(store, slow);
    final binding = await slowSync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await slowSync.setEnabled(binding.bindingId, true);
    slowSync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 1000,
      played: false,
      eventId: 'slow-1',
    );
    slowSync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item10',
      positionMs: 2000,
      played: false,
      eventId: 'slow-2',
    );
    final future = slowSync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
    );
    for (var i = 0; i < 50 && slow.pushCalls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(slow.pushCalls, 1);
    await slowSync.unbind(binding.bindingId);
    slow.gate.complete();
    final outcome = await future;
    expect(outcome.sent, 1);
    expect(outcome.remaining, 1);
    expect(mock.progressBodies, hasLength(1));
    expect(
      slowSync.bindingFor(memberId: 'viewer-a', serverId: server.id),
      isNull,
    );
  });

  test('失败队列重启后仍在原绑定下重试', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 7000,
      played: false,
      eventId: 'restart-1',
    );
    mock.failProgress = 1;
    var outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
    );
    expect(outcome.failed, 1);
    expect(sync.pendingCount(binding.bindingId), 1);

    final restarted = MediaServerSyncService(store, client);
    expect(restarted.pendingCount(binding.bindingId), 1);
    expect(restarted.isEnabled(binding.bindingId), isTrue);
    outcome = await restarted.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
    );
    expect(outcome.sent, 1);
    expect(restarted.pendingCount(binding.bindingId), 0);
  });

  test('两集事件各自按 itemId 发送，拉取后的相同进度不回传', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item10',
      positionMs: 120000,
      played: false,
      eventId: 'ep-2',
    );
    sync.reportLocal(
      memberId: 'viewer-a',
      binding: binding,
      itemId: 'item9',
      positionMs: 60000,
      played: false,
      eventId: 'ep-1',
    );
    final outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
    );
    expect(outcome.sent, 2);
    final bodies = [
      for (final body in mock.progressBodies)
        jsonDecode(body) as Map<String, dynamic>,
    ];
    expect(bodies.map((body) => body['ItemId']).toList(), ['item10', 'item9']);
    expect(bodies.first['PositionTicks'], 1200000000);
    expect(bodies.last['PositionTicks'], 600000000);

    final remote = await sync.pull(
      server: server,
      bindingId: binding.bindingId,
      itemId: 'item9',
      expectedMemberId: 'viewer-a',
    );
    expect(remote, isNotNull);
    expect(
      sync.shouldReportProgress(
        bindingId: binding.bindingId,
        itemId: 'item9',
        positionMs: remote!.positionMs,
        played: false,
      ),
      isFalse,
    );
    expect(
      sync.shouldReportProgress(
        bindingId: binding.bindingId,
        itemId: 'item9',
        positionMs: remote.positionMs + 5000,
        played: false,
      ),
      isTrue,
    );
    expect(
      sync.shouldReportProgress(
        bindingId: binding.bindingId,
        itemId: 'item9',
        positionMs: remote.positionMs,
        played: true,
      ),
      isTrue,
    );
  });

  test('播放结束按实际 itemId 回写；切档或撤权时不发', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    final outcome = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-a',
      itemId: 'item10',
      positionMs: 90000,
      played: false,
    );
    expect(outcome.sent, 1);
    expect(mock.progressBodies, hasLength(1));
    final body = jsonDecode(mock.progressBodies.single) as Map<String, dynamic>;
    expect(body['ItemId'], 'item10');

    final switched = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-b',
      itemId: 'item9',
      positionMs: 10000,
      played: false,
    );
    expect(switched.skipped, isTrue);
    expect(mock.progressBodies, hasLength(1));

    final revoked = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-a',
      itemId: 'item9',
      positionMs: 10000,
      played: false,
      stillAuthorized: () => false,
    );
    expect(revoked.skipped, isTrue);
    expect(mock.progressBodies, hasLength(1));
  });

  test('拉取也复核成员、授权与无痕，不向失效绑定发请求', () async {
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    expect(
      await sync.pull(
        server: server,
        bindingId: binding.bindingId,
        itemId: 'item9',
        expectedMemberId: 'viewer-b',
      ),
      isNull,
    );
    expect(
      await sync.pull(
        server: server,
        bindingId: binding.bindingId,
        itemId: 'item9',
        stillAuthorized: () => false,
      ),
      isNull,
    );
    expect(
      await sync.pull(
        server: server,
        bindingId: binding.bindingId,
        itemId: 'item9',
        allowReport: false,
      ),
      isNull,
    );
    expect(mock.requests, isEmpty);
    MediaServerSyncService.incognitoProbe = () => true;
    expect(
      await sync.pull(
        server: server,
        bindingId: binding.bindingId,
        itemId: 'item9',
      ),
      isNull,
    );
    MediaServerSyncService.incognitoProbe = null;
    expect(mock.requests, isEmpty);
  });
}
