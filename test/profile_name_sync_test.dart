import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/sync/profile_name_sync.dart';

ConfigProfile _profile({
  String id = 'p1',
  String name = '自动名',
  String url = 'https://a.example/config.json',
  int? nameUpdatedAt,
}) => ConfigProfile(
  id: id,
  name: name,
  url: url,
  rawJson: '{"sites":[]}',
  importedAt: DateTime(2026),
  nameUpdatedAt: nameUpdatedAt,
);

void main() {
  group('订阅地址归一化', () {
    test('scheme / host 转小写，去默认端口与 fragment', () {
      expect(
        normalizeProfileUrlKey('HTTPS://A.Example.COM:443/x.json#frag'),
        'https://a.example.com/x.json',
      );
      expect(
        normalizeProfileUrlKey('http://a.example.com:80/x.json'),
        'http://a.example.com/x.json',
      );
    });

    test('保留 path 大小写、query、尾部斜杠与 userinfo', () {
      expect(
        normalizeProfileUrlKey('https://a.example/Sub/Config.json?token=AbC/'),
        'https://a.example/Sub/Config.json?token=AbC/',
      );
      expect(
        normalizeProfileUrlKey('https://u:p@a.example/x.json'),
        'https://u:p@a.example/x.json',
      );
    });

    test('非默认端口保留，http 与 https 不视为同一地址', () {
      expect(
        normalizeProfileUrlKey('https://a.example:8443/x.json'),
        'https://a.example:8443/x.json',
      );
      expect(
        normalizeProfileUrlKey('http://a.example/x.json'),
        isNot(normalizeProfileUrlKey('https://a.example/x.json')),
      );
    });

    test('中文域名转 punycode，空串与无法解析的原文原样返回', () {
      expect(
        normalizeProfileUrlKey('https://影视仓.com/x.json'),
        'https://xn--5mqx81b535a.com/x.json',
      );
      expect(normalizeProfileUrlKey('   '), '');
      expect(normalizeProfileUrlKey('不是地址'), '不是地址');
    });
  });

  group('生成本机要推送的映射', () {
    test('只收有链接、显式命名过、名称非空的档案', () {
      final records = profileNameRecordsOf([
        _profile(id: 'a', name: '我的订阅', nameUpdatedAt: 100),
        _profile(id: 'b', url: 'https://b.example/c.json'),
        _profile(id: 'c', url: '', name: '本地', nameUpdatedAt: 100),
        _profile(
          id: 'd',
          url: 'https://d.example/c.json',
          name: '  ',
          nameUpdatedAt: 100,
        ),
      ]);
      expect(records.keys, ['https://a.example/config.json']);
      expect(records.values.single.name, '我的订阅');
      expect(records.values.single.updatedAt, 100);
    });

    test('同一地址取时间新的', () {
      final records = profileNameRecordsOf([
        _profile(id: 'a', name: '旧', nameUpdatedAt: 100),
        _profile(
          id: 'b',
          name: '新',
          url: 'HTTPS://A.EXAMPLE/config.json',
          nameUpdatedAt: 200,
        ),
      ]);
      expect(records.length, 1);
      expect(records.values.single.name, '新');
      expect(records.values.single.updatedAt, 200);
    });
  });

  group('套用远端映射', () {
    test('远端更新时改名并写入时间戳', () {
      final result = applyProfileNames(
        [_profile(name: 'a.example.com')],
        {
          'https://a.example/config.json': const ProfileNameRecord(
            url: 'https://a.example/config.json',
            name: '我的订阅',
            updatedAt: 500,
          ),
        },
      );
      expect(result.renamed, 1);
      expect(result.touched, 1);
      expect(result.items.single.name, '我的订阅');
      expect(result.items.single.nameUpdatedAt, 500);
    });

    test('本机时间更新时忽略远端', () {
      final result = applyProfileNames(
        [_profile(name: '本机名', nameUpdatedAt: 900)],
        {
          'https://a.example/config.json': const ProfileNameRecord(
            url: 'https://a.example/config.json',
            name: '远端名',
            updatedAt: 500,
          ),
        },
      );
      expect(result.renamed, 0);
      expect(result.touched, 0);
      expect(result.items.single.name, '本机名');
    });

    test('名字相同但时间戳更新时只记 touched', () {
      final result = applyProfileNames(
        [_profile(name: '同名', nameUpdatedAt: 100)],
        {
          'https://a.example/config.json': const ProfileNameRecord(
            url: 'https://a.example/config.json',
            name: '同名',
            updatedAt: 500,
          ),
        },
      );
      expect(result.renamed, 0);
      expect(result.touched, 1);
      expect(result.items.single.nameUpdatedAt, 500);
    });

    test('未匹配的远端条目不新建档案', () {
      final result = applyProfileNames(
        [_profile(name: '本机')],
        {
          'https://other.example/config.json': const ProfileNameRecord(
            url: 'https://other.example/config.json',
            name: '对端独有',
            updatedAt: 500,
          ),
        },
      );
      expect(result.items.length, 1);
      expect(result.items.single.name, '本机');
      expect(result.renamed, 0);
      expect(result.touched, 0);
    });

    test('重复套用同一批映射是幂等的', () {
      const incoming = {
        'https://a.example/config.json': ProfileNameRecord(
          url: 'https://a.example/config.json',
          name: '我的订阅',
          updatedAt: 500,
        ),
      };
      final first = applyProfileNames([_profile()], incoming);
      final second = applyProfileNames(first.items, incoming);
      expect(second.renamed, 0);
      expect(second.touched, 0);
      expect(second.items.single.name, '我的订阅');
    });
  });
}
