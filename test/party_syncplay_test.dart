import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/lan/lan_server.dart';
import 'package:kniephos/services/party/syncplay_client.dart';
import 'package:kniephos/services/party/syncplay_endpoint.dart';
import 'package:kniephos/services/party/watch_party.dart';

void main() {
  group('Syncplay 端点解析', () {
    test('host:port 正常解析', () {
      final e = parseSyncPlayEndpoint('syncplay.pl:8996');
      expect(e, isNotNull);
      expect(e!.host, 'syncplay.pl');
      expect(e.port, 8996);
      expect(e.label, 'syncplay.pl:8996');
    });

    test('IPv6 中括号写法', () {
      final e = parseSyncPlayEndpoint('[::1]:8996');
      expect(e, isNotNull);
      expect(e!.host, '[::1]');
      expect(e.port, 8996);
    });

    test('非法输入返回 null', () {
      expect(parseSyncPlayEndpoint(''), isNull);
      expect(parseSyncPlayEndpoint('nohost'), isNull);
      expect(parseSyncPlayEndpoint('host:'), isNull);
      expect(parseSyncPlayEndpoint('host:0'), isNull);
      expect(parseSyncPlayEndpoint('host:70000'), isNull);
      expect(parseSyncPlayEndpoint('host:abc'), isNull);
      expect(parseSyncPlayEndpoint(':8996'), isNull);
    });

    test('只有官方端点强制 TLS', () {
      expect(
        parseSyncPlayEndpoint(defaultSyncPlayEndpoint)!.isOfficial,
        isTrue,
      );
      for (final ep in officialSyncPlayEndpoints) {
        expect(parseSyncPlayEndpoint(ep)!.isOfficial, isTrue, reason: ep);
      }
      // 自建服务器不在白名单里：由用户自行决定是否加密。
      expect(parseSyncPlayEndpoint('192.168.1.5:8999')!.isOfficial, isFalse);
    });
  });

  group('一起看房间名', () {
    test('带前缀、长度固定、字符集安全', () {
      for (var i = 0; i < 50; i++) {
        final name = generateRoomName();
        expect(name.startsWith('MisaTV-'), isTrue);
        final body = name.substring('MisaTV-'.length);
        expect(body.length, 6);
        // 去掉 0/O/1/I 等容易读错的字符，方便口头传达。
        expect(
          RegExp(r'^[A-HJ-NP-Z2-9]+$').hasMatch(body),
          isTrue,
          reason: body,
        );
      }
    });

    test('连续生成不重复（随机性用够）', () {
      final seen = <String>{};
      for (var i = 0; i < 200; i++) {
        seen.add(generateRoomName());
      }
      // 32^6 ≈ 10 亿，200 次几乎不可能碰撞；真撞了说明随机源有问题。
      expect(seen.length, greaterThan(195));
    });
  });

  group('局域网地址归一（同步 / 流转仍在用）', () {
    test('补协议、去尾斜杠', () {
      expect(
        normalizeLanBase(' 192.168.1.5:9979/ '),
        'http://192.168.1.5:9979',
      );
      expect(normalizeLanBase('http://host:1///'), 'http://host:1');
      expect(normalizeLanBase(''), '');
    });
  });

  group('State 回执（不回执会被服务器移出房间）', () {
    test('收到服务器计数后回执一次，并回显延迟时间戳', () {
      final ack = SyncplayAckTracker();
      expect(ack.takeOutgoing(), isNull);
      ack.observe({
        'ignoringOnTheFly': {'server': 1},
        'ping': {'latencyCalculation': 123.5},
      });
      expect(ack.takeOutgoing(), {'server': 1});
      expect(ack.takeOutgoing(), isNull, reason: '同一条只回执一次');
      expect(ack.takeLatencyCalculation(), 123.5);
      expect(ack.takeLatencyCalculation(), isNull);
    });

    test('新的计数覆盖旧的', () {
      final ack = SyncplayAckTracker();
      ack.observe({
        'ignoringOnTheFly': {'server': 1},
      });
      ack.observe({
        'ignoringOnTheFly': {'server': 2},
      });
      expect(ack.takeOutgoing(), {'server': 2});
    });

    test('只有 client 计数或没有 ping 时不产生回执', () {
      final ack = SyncplayAckTracker();
      ack.observe({
        'ignoringOnTheFly': {'client': 3},
      });
      ack.observe({
        'playstate': {'position': 1},
      });
      expect(ack.takeOutgoing(), isNull);
      expect(ack.takeLatencyCalculation(), isNull);
    });

    test('State 报文带上回执与延迟回显', () {
      final ack = SyncplayAckTracker();
      ack.observe({
        'ignoringOnTheFly': {'server': 2},
        'ping': {'latencyCalculation': 42.5},
      });
      final state = buildSyncplayState(
        position: 12.5,
        paused: false,
        doSeek: true,
        clientLatencyCalculation: 1000.5,
        clientRtt: 0.2,
        ignoringOnTheFly: ack.takeOutgoing(),
        latencyCalculation: ack.takeLatencyCalculation(),
      );
      expect(state['ignoringOnTheFly'], {'server': 2});
      expect((state['ping'] as Map)['latencyCalculation'], 42.5);
      expect((state['playstate'] as Map)['doSeek'], isTrue);

      // 没有回执内容时字段整个不出现，避免发空对象。
      final plain = buildSyncplayState(
        position: 1,
        paused: true,
        doSeek: false,
        clientLatencyCalculation: 1,
        clientRtt: 0,
        ignoringOnTheFly: ack.takeOutgoing(),
        latencyCalculation: ack.takeLatencyCalculation(),
      );
      expect(plain.containsKey('ignoringOnTheFly'), isFalse);
      expect((plain['ping'] as Map).containsKey('latencyCalculation'), isFalse);
      expect((plain['playstate'] as Map).containsKey('doSeek'), isFalse);
    });
  });
}
