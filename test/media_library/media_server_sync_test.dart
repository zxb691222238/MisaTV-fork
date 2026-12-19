// 05C 私人服务器：默认关闭、绑定隔离、幂等、失败重试、撤销与能力回退。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/media/media_server_sync.dart';

void main() {
  const binding = MediaServerBinding(
    bindingId: 'bind-1',
    memberId: 'viewer-c',
    serverId: 'server-1',
    serverUserId: 'user-1',
    serverUserName: '小明',
  );

  MediaServerPlaybackReport report({
    String eventId = 'e1',
    String bindingId = 'bind-1',
    String memberId = 'viewer-c',
    String serverId = 'server-1',
    String serverUserId = 'user-1',
    String itemId = 'item-9',
    int positionMs = 120000,
    bool played = false,
    String origin = 'local',
  }) => MediaServerPlaybackReport(
    eventId: eventId,
    bindingId: bindingId,
    memberId: memberId,
    serverId: serverId,
    serverUserId: serverUserId,
    itemId: itemId,
    positionMs: positionMs,
    played: played,
    reportedAtMs: 1,
    origin: origin,
  );

  test('默认关闭时零请求、零入队', () async {
    final queue = MediaServerSyncQueue(binding: binding);
    expect(queue.enqueue(report()), isFalse);
    var calls = 0;
    final outcome = await queue.drain((item) async {
      calls++;
      return true;
    });
    expect(calls, 0);
    expect(outcome.skipped, isTrue);
    expect(outcome.sent, 0);
    expect(queue.pendingCount, 0);
  });

  test('开启后按事件 id 幂等、重复回执不重发', () async {
    final queue = MediaServerSyncQueue(binding: binding, enabled: true);
    expect(queue.enqueue(report()), isTrue);
    expect(queue.enqueue(report()), isFalse);
    expect(queue.enqueue(report(eventId: 'e2', positionMs: 5000)), isTrue);
    expect(queue.pendingCount, 2);

    final sent = <String>[];
    var outcome = await queue.drain((item) async {
      sent.add(item.eventId);
      return true;
    });
    expect(outcome.sent, 2);
    expect(outcome.skipped, isFalse);
    expect(sent, <String>['e1', 'e2']);
    expect(queue.pendingCount, 0);
    expect(queue.enqueue(report()), isFalse);

    outcome = await queue.drain((item) async {
      sent.add(item.eventId);
      return true;
    });
    expect(outcome.sent, 0);
  });

  test('失败保留重试，撤销后不再发送', () async {
    final queue = MediaServerSyncQueue(binding: binding, enabled: true);
    queue.enqueue(report(eventId: 'e1'));
    queue.enqueue(report(eventId: 'e2'));
    var failFirst = true;
    var outcome = await queue.drain((item) async {
      if (item.eventId == 'e1' && failFirst) {
        failFirst = false;
        return false;
      }
      return true;
    });
    expect(outcome.failed, 1);
    expect(outcome.sent, 1);
    expect(queue.pendingCount, 1);

    outcome = await queue.drain((item) async => true);
    expect(outcome.sent, 1);
    expect(queue.pendingCount, 0);

    queue.enqueue(report(eventId: 'e3'));
    queue.revoke();
    expect(queue.pendingCount, 0);
    var calls = 0;
    await queue.drain((item) async {
      calls++;
      return true;
    });
    expect(calls, 0);
  });

  test('成员、服务器、服务器用户四元组隔离，切用户不串发', () async {
    final queue = MediaServerSyncQueue(binding: binding, enabled: true);
    expect(queue.enqueue(report(memberId: 'viewer-d')), isFalse);
    expect(queue.enqueue(report(serverId: 'server-2')), isFalse);
    expect(queue.enqueue(report(serverUserId: 'user-2')), isFalse);
    expect(queue.enqueue(report(bindingId: 'bind-2')), isFalse);
    expect(queue.pendingCount, 0);

    // 另一个用户的队列不会拿到旧用户的待发项。
    final otherUser = MediaServerSyncQueue(
      binding: const MediaServerBinding(
        bindingId: 'bind-1',
        memberId: 'viewer-c',
        serverId: 'server-1',
        serverUserId: 'user-2',
      ),
      enabled: true,
    );
    queue.enqueue(report(eventId: 'old-user'));
    var calls = 0;
    final outcome = await otherUser.drain((item) async {
      calls++;
      return true;
    });
    expect(calls, 0);
    expect(outcome.sent, 0);
    expect(queue.pendingCount, 1);
  });

  test('Jellyfin 能力缺失可回退，同步受用户开关限制', () {
    const full = MediaServerCapabilities({
      MediaServerCapability.chapters,
      MediaServerCapability.trickplay,
      MediaServerCapability.introSegments,
      MediaServerCapability.nativeProgress,
      MediaServerCapability.nativeWatched,
    });
    final enabled = full.plan(userEnabledSync: true);
    expect(enabled.canUseServerVisuals, isTrue);
    expect(enabled.canWriteServerProgress, isTrue);
    final disabled = full.plan(userEnabledSync: false);
    expect(disabled.canUseServerVisuals, isTrue);
    expect(disabled.canWriteServerProgress, isFalse);

    const none = MediaServerCapabilities.none();
    final fallback = none.plan(userEnabledSync: true);
    expect(fallback.canUseServerVisuals, isFalse);
    expect(fallback.canWriteServerProgress, isFalse);
  });

  test('请求体只含稳定条目 id、位置与已看，不含凭据', () {
    final body = encodeMediaServerProgressBody(
      report(positionMs: 120000, played: true),
    );
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    expect(decoded['ItemId'], 'item-9');
    expect(decoded['PositionTicks'], 1200000000);
    expect(decoded['Played'], isTrue);
    expect(body, isNot(contains('token')));
    expect(body, isNot(contains('apiKey')));
    expect(body, isNot(contains('http')));
  });

  test('从服务器拉取的数据（origin=pull）永不回发', () async {
    final queue = MediaServerSyncQueue(binding: binding, enabled: true);
    expect(queue.enqueue(report(origin: 'pull')), isFalse);
    expect(queue.pendingCount, 0);
    expect(queue.enqueue(report()), isTrue);
    var calls = 0;
    final outcome = await queue.drain((item) async {
      calls++;
      return true;
    });
    expect(calls, 1);
    expect(outcome.sent, 1);
  });

  test('队列持久化往返与损坏绑定拒绝', () {
    final queue = MediaServerSyncQueue(binding: binding, enabled: true);
    queue.enqueue(report(origin: 'local'));
    final raw = jsonEncode(queue.toJson());
    final restored = MediaServerSyncQueue.tryFromJson(jsonDecode(raw));
    expect(restored, isNotNull);
    expect(restored!.enabled, isTrue);
    expect(restored.pendingCount, 1);
    expect(restored.binding.serverUserId, 'user-1');
    expect(restored.pending.single.origin, 'local');

    final broken = Map<String, dynamic>.from(
      jsonDecode(raw) as Map<String, dynamic>,
    )..['binding'] = {'bindingId': 'x'};
    expect(MediaServerSyncQueue.tryFromJson(broken), isNull);
  });
}
