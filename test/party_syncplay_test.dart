import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/lan/lan_server.dart';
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
}
