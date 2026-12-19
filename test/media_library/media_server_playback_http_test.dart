// 06C 模拟 Jellyfin：第 16 集已存进度 → 切到第 17 集退出 → 回写/重开/时间轴。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/media_server.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/media/media_server_service.dart';
import 'package:kniephos/services/media/media_server_sync_service.dart';
import 'package:kniephos/services/timeline_preview/media_server_timeline.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockJellyfin {
  late HttpServer server;
  final List<String> requests = [];
  final List<Map<String, dynamic>> progress = [];
  int ep16PositionMs = 120000;
  int ep17PositionMs = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final body = await utf8.decoder.bind(request).join();
    final token = request.headers.value('X-Emby-Token') ?? '';
    var status = token == 'secret' ? 200 : 401;
    Object? payload;
    if (status == 200 && request.method == 'GET') {
      if (path == '/Users/u1/Items/ep16') {
        payload = _progress(ep16PositionMs, 600000, '2026-12-19T09:00:00Z');
      } else if (path == '/Users/u1/Items/ep17') {
        payload = _progress(ep17PositionMs, 600000, '2026-12-19T09:01:00Z');
      } else if (path == '/Users/u1/Items/ep16b') {
        payload = _progress(90000, 600000, '2026-12-19T09:02:00Z');
      } else if (path == '/Items/ep16' || path == '/Items/ep16b') {
        payload = {
          'Id': path.split('/').last,
          'Name': '同名版本 第 16 集',
          'RunTimeTicks': 6000000000,
          'Chapters': [
            {
              'Name': '开场',
              'StartPositionTicks': 0,
              'EndPositionTicks': 3000000000,
              'ImageTag': 'ch-a',
            },
            {
              'Name': '正片',
              'StartPositionTicks': 3000000000,
              'EndPositionTicks': 6000000000,
              'ImageTag': 'ch-b',
            },
          ],
        };
      } else if (path == '/Items/ep16/Trickplay') {
        payload = {
          '0': {
            'Width': 160,
            'Height': 90,
            'TileWidth': 160,
            'TileHeight': 90,
            'Columns': 4,
            'Rows': 4,
            'Interval': 10000,
            'TileCount': 60,
          },
        };
      } else if (path == '/Items/ep16/IntroSegments') {
        payload = {
          'IntroSegments': [
            {'StartTicks': 0, 'EndTicks': 900000000},
          ],
          'Items': [
            {'Type': 'Outro', 'StartTicks': 5700000000, 'EndTicks': 6000000000},
          ],
        };
      } else if (path == '/Items/ep16/MediaSegments') {
        payload = {'Items': <Object>[]};
      } else {
        status = 404;
      }
    } else if (status == 200 &&
        request.method == 'POST' &&
        path == '/Sessions/Playing/Progress') {
      progress.add(jsonDecode(body) as Map<String, dynamic>);
      status = 204;
    } else {
      status = 404;
    }
    requests.add('${request.method} $path $status');
    request.response.statusCode = status;
    if (payload != null) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(payload));
    }
    await request.response.close();
  }

  static Map<String, dynamic> _progress(
    int positionMs,
    int durationMs,
    String date,
  ) => {
    'Id': 'ep',
    'RunTimeTicks': durationMs * 10000,
    'UserData': {
      'PlaybackPositionTicks': positionMs * 10000,
      'Played': false,
      'LastPlayedDate': date,
    },
  };
}

void main() {
  late SharedPreferences prefs;
  late LocalStore store;
  late AppHttp http;
  late MediaServerService client;
  late _MockJellyfin mock;
  late MediaServer server;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    store = LocalStore(prefs);
    http = AppHttp();
    client = MediaServerService(store, http);
    mock = _MockJellyfin();
    await mock.start();
    server = MediaServer(
      id: 'server-1',
      kind: MediaServerKind.jellyfin,
      name: 'Mock',
      baseUrl: mock.baseUrl,
      apiKey: 'secret',
      userId: 'u1',
    );
  });

  tearDown(() async {
    http.close();
    await mock.close();
  });

  test('第 16 集已存进度、切 17 退出：按实际 itemId/位置/已看回写', () async {
    final sync = MediaServerSyncService(store, client);
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    final remote = await client.itemProgress(server, 'ep16', userId: 'u1');
    expect(remote?.positionMs, 120000);

    var outcome = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-a',
      itemId: 'ep16',
      positionMs: 300000,
      played: false,
    );
    expect(outcome.sent, 1);
    outcome = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-a',
      itemId: 'ep17',
      positionMs: 5000,
      played: false,
    );
    expect(outcome.sent, 1);
    expect(mock.progress, hasLength(2));
    expect(mock.progress[0]['ItemId'], 'ep16');
    expect(mock.progress[0]['PositionTicks'], 3000000000);
    expect(mock.progress[0]['Played'], isFalse);
    expect(mock.progress[1]['ItemId'], 'ep17');
    expect(mock.progress[1]['PositionTicks'], 50000000);
    expect(
      mock.requests.where((line) => line.startsWith('POST /Sessions')).length,
      2,
    );

    // 下一次打开第 16 集：远端仍是独立条目，不被第 17 集覆盖。
    final reopened = await client.itemProgress(server, 'ep16', userId: 'u1');
    expect(reopened?.positionMs, 120000);
    // 独立窗口/同名不同版本：ep16b 的进度不串到 ep16。
    final sameName = await client.itemProgress(server, 'ep16b', userId: 'u1');
    expect(sameName?.positionMs, 90000);
  });

  test('离线回写保留待发，恢复后补发且不重复', () async {
    final sync = MediaServerSyncService(store, client);
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    final offline = MediaServer(
      id: 'server-1',
      kind: MediaServerKind.jellyfin,
      name: 'Mock',
      baseUrl: 'http://127.0.0.1:1',
      apiKey: 'secret',
      userId: 'u1',
    );
    var outcome = await sync.reportPlaybackEnded(
      server: offline,
      binding: binding,
      memberId: 'viewer-a',
      itemId: 'ep17',
      positionMs: 8000,
      played: false,
    );
    expect(outcome.failed, 1);
    expect(sync.pendingCount(binding.bindingId), 1);
    outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: 'viewer-a',
    );
    expect(outcome.sent, 1);
    expect(sync.pendingCount(binding.bindingId), 0);
    expect(mock.progress, hasLength(1));
    expect(mock.progress.single['ItemId'], 'ep17');
  });

  test('拉取章节、Trickplay 与片头片尾，缺数据仍可时间/拖动/播放', () async {
    final timeline = await client.fetchTimeline(server, 'ep16');
    expect(timeline.chapters, hasLength(2));
    expect(timeline.trickplay?.tileCount, 60);
    expect(timeline.intro?.reliable, isTrue);
    expect(timeline.outro?.reliable, isTrue);
    final plan = buildMediaServerTimelinePlan(
      data: timeline,
      chapterImages: const {},
      loadSheet: (index, cancel) async => null,
    );
    expect(plan.marks.where((m) => m.kind.name == 'chapter'), hasLength(2));
    expect(plan.skipTargetAt(1000), 90000);
    expect(plan.hasPreview, isTrue); // Trickplay loader 存在，缺图时返回 null。
    final missing = await client.fetchTimeline(server, 'missing');
    expect(missing.chapters, isEmpty);
    expect(missing.issues, isNotEmpty);
    final missingPlan = buildMediaServerTimelinePlan(data: missing);
    expect(missingPlan.source, isNull);
    expect(missingPlan.marks, isEmpty);
    expect(missingPlan.skipTargetAt(0), isNull);
    plan.dispose();
  });

  test('无权限条目时间轴降级：章节为空但时间、拖动与播放不受影响', () async {
    final denied = MediaServer(
      id: 'server-1',
      kind: MediaServerKind.jellyfin,
      name: 'Mock',
      baseUrl: mock.baseUrl,
      apiKey: 'wrong',
      userId: 'u1',
    );
    final data = await client.fetchTimeline(denied, 'ep16');
    expect(data.chapters, isEmpty);
    expect(data.hasTrickplay, isFalse);
    expect(data.issues, isNotEmpty);
    final plan = buildMediaServerTimelinePlan(data: data);
    expect(plan.source, isNull);
    expect(plan.marks, isEmpty);
    expect(plan.skips, isEmpty);
    expect(plan.skipTargetAt(0), isNull);
    plan.dispose();
  });

  test('同名不同条目、冲突与撤权判断使用精确身份', () async {
    final sync = MediaServerSyncService(store, client);
    final binding = await sync.bind(
      memberId: 'viewer-a',
      server: server,
      serverUserId: 'u1',
    );
    await sync.setEnabled(binding.bindingId, true);
    final remote16 = await client.itemProgress(server, 'ep16', userId: 'u1');
    final remote16b = await client.itemProgress(server, 'ep16b', userId: 'u1');
    expect(remote16?.positionMs, 120000);
    expect(remote16b?.positionMs, 90000);
    final same = sync.decide(
      bindingId: binding.bindingId,
      itemId: 'ep16',
      remote: remote16,
      localPositionMs: 120000,
      localUpdatedAtMs: 0,
      localPlayed: false,
    );
    expect(same.action, MediaServerSyncAction.none);

    final switched = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-b',
      itemId: 'ep17',
      positionMs: 1000,
      played: false,
    );
    expect(switched.skipped, isTrue);
    final revoked = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: 'viewer-a',
      itemId: 'ep17',
      positionMs: 1000,
      played: false,
      stillAuthorized: () => false,
    );
    expect(revoked.skipped, isTrue);
    expect(mock.progress, isEmpty);
  });
}
