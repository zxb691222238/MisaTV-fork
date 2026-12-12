import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/lan/flow_payload.dart';
import 'package:kniephos/services/lan/lan_server.dart';
import 'package:kniephos/services/sync/sync_bundle.dart';

/// 流转端点：推送方既收 `/flow`，也收接收方回传的 `/flow-progress`。
void main() {
  test('流转端点：/flow 带上来源地址，/flow-progress 接收进度回传', () async {
    HttpOverrides.global = null;
    String? flowRemoteHost;
    FlowProgress? gotProgress;
    final server = LanServer(
      deviceName: () => '测试机',
      token: () => '',
      snapshot: () => const SyncBundle(),
      apply: (_) async => const SyncMergeReport(),
      onFlow: (payload, remoteHost) async {
        flowRemoteHost = remoteHost;
        return const FlowAck(accepted: true);
      },
      onFlowProgress: (progress) async => gotProgress = progress,
    );
    addTearDown(server.stop);
    final port = await server.start(port: 0);
    expect(port, greaterThan(0));

    // 1) 推送：接收方拿到来源地址，退出播放后用它回传进度。
    final flow = await LanClient.postJson(
      'http://127.0.0.1:$port/flow',
      FlowPayload(
        vodName: '某剧',
        episodeName: '第1集',
        episodeIndex: 0,
        url: 'https://cdn.example.com/a.m3u8',
        fromDevice: '对方',
        replyPort: port,
      ).toJson(),
    );
    expect(flow['accepted'], isTrue);
    expect(flowRemoteHost, '127.0.0.1');

    // 2) 回传：进度落到 onFlowProgress。
    final res = await LanClient.postJson(
      'http://127.0.0.1:$port/flow-progress',
      const FlowProgress(
        vodName: '某剧',
        episodeName: '第1集',
        episodeIndex: 0,
        positionMs: 610000,
        durationMs: 1200000,
        sourceKey: 'cat_x',
        vodId: '12345',
        fromDevice: '对方',
      ).toJson(),
    );
    expect(res['accepted'], isTrue);
    expect(gotProgress?.positionMs, 610000);
    expect(gotProgress?.durationMs, 1200000);
    expect(gotProgress?.sourceKey, 'cat_x');
    expect(gotProgress?.vodId, '12345');

    // 3) 缺片名的进度直接拒绝，不触发回调。
    gotProgress = null;
    final bad = await LanClient.postJson(
      'http://127.0.0.1:$port/flow-progress',
      const {},
    );
    expect(bad['error'], isNotNull);
    expect(gotProgress, isNull);
  });
}
