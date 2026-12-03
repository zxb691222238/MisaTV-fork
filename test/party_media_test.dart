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
}
