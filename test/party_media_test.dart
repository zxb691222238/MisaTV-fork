import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/party/party_media.dart';

void main() {
  group('一起看共享播放地址', () {
    test('编码解码往返保留地址与头部', () {
      const media = PartyMedia(
        url: 'https://cdn.example.com/a.m3u8?sign=abc',
        headers: {'Referer': 'https://site.example/', 'User-Agent': 'UA'},
        title: '某剧',
        episodeName: '第 3 集',
        flag: '线路一',
        positionMs: 61000,
      );
      final encoded = media.encode();
      expect(encoded, isNotNull);
      expect(encoded!.startsWith(PartyMedia.prefix), isTrue);
      final decoded = PartyMedia.decode(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.url, media.url);
      expect(decoded.headers['Referer'], 'https://site.example/');
      expect(decoded.title, '某剧');
      expect(decoded.episodeName, '第 3 集');
      expect(decoded.positionMs, 61000);
    });

    test('普通文件名不会被误认为载荷', () {
      expect(PartyMedia.decode('某剧 · 第 3 集'), isNull);
      expect(PartyMedia.decode(''), isNull);
      expect(PartyMedia.decode('${PartyMedia.prefix}not-base64!!'), isNull);
    });

    test('空地址不编码', () {
      expect(const PartyMedia(url: '  ').encode(), isNull);
    });

    test('超长地址返回 null 而不是截断', () {
      final media = PartyMedia(url: 'https://x.com/${'a' * 2000}');
      expect(media.encode(), isNull);
    });

    test('Cookie 一类凭据绝不外发', () {
      final cleaned = PartyMedia.sanitizeHeaders({
        'Cookie': 'SESSDATA=secret',
        'Authorization': 'Bearer x',
        'Referer': 'https://ok/',
        'User-Agent': 'UA',
      });
      expect(cleaned.containsKey('Cookie'), isFalse);
      expect(cleaned.containsKey('Authorization'), isFalse);
      expect(cleaned['Referer'], 'https://ok/');
      expect(cleaned['User-Agent'], 'UA');
    });

    test('大小写不同的受禁头部同样被剔除', () {
      final cleaned = PartyMedia.sanitizeHeaders({
        'cookie': 'x',
        'COOKIE': 'y',
        'Set-Cookie': 'z',
      });
      expect(cleaned, isEmpty);
    });
  });

  group('聊天分片通道', () {
    test('分片不超过服务器聊天上限，且能重组回原地址', () {
      const media = PartyMedia(
        url: 'https://cdn.example.com/a.m3u8?sign=abcdefghijklmnopqrstuvwxyz',
        headers: {'Referer': 'https://site.example/'},
        title: '某剧',
        episodeName: '第 3 集',
        flag: '线路一',
      );
      final commands = buildPartyMediaCommands(media);
      expect(commands, isNotEmpty);
      for (final command in commands) {
        // 官方服务器会把聊天消息截断到 150 字符，超限就废了。
        expect(
          '@misa:$command'.length,
          lessThanOrEqualTo(kPartyChatMessageLimit),
        );
      }

      final assembler = PartyMediaAssembler();
      var complete = false;
      for (final command in commands) {
        final chunk = parsePartyMediaCommand(command);
        expect(chunk, isNotNull, reason: command);
        complete = assembler.add(chunk!);
      }
      expect(complete, isTrue);
      final decoded = assembler.take();
      expect(decoded, isNotNull);
      expect(decoded!.url, media.url);
      expect(decoded.headers['Referer'], 'https://site.example/');
      expect(decoded.title, '某剧');
      expect(decoded.episodeName, '第 3 集');
      expect(decoded.flag, '线路一');
      // 取过一次就清空，避免下一轮广播混进旧分片。
      expect(assembler.take(), isNull);
    });

    test('不是分片的控制消息返回 null', () {
      expect(parsePartyMediaCommand('host'), isNull);
      expect(parsePartyMediaCommand('kick:me'), isNull);
      expect(parsePartyMediaCommand('m:'), isNull);
      expect(parsePartyMediaCommand('m:1/2'), isNull);
      expect(parsePartyMediaCommand('m:0/2:xx'), isNull);
      expect(parsePartyMediaCommand('m:3/2:xx'), isNull);
      expect(parsePartyMediaCommand('m:1/2:'), isNull);
      expect(parsePartyMediaCommand('m:a/b:xx'), isNull);
    });

    test('新一轮广播会丢掉上一轮残留', () {
      final assembler = PartyMediaAssembler();
      expect(assembler.add(const PartyMediaChunk(1, 3, 'AAA')), isFalse);
      // 房主重新广播（从第 1 片开始）：旧分片不能混进来。
      expect(assembler.add(const PartyMediaChunk(1, 2, 'BBB')), isFalse);
      expect(assembler.add(const PartyMediaChunk(2, 2, 'CCC')), isTrue);
      expect(assembler.take(), isNull, reason: 'BBBCCC 不是合法载荷');
    });

    test('空地址与超长载荷不切片', () {
      expect(buildPartyMediaCommands(const PartyMedia(url: '  ')), isEmpty);
      expect(
        buildPartyMediaCommands(PartyMedia(url: 'https://x/${'a' * 9000}')),
        isEmpty,
      );
    });
  });
}
