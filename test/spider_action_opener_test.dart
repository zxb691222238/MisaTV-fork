import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/ui/spider_action_opener.dart';

VodItem _item({
  String pic = '',
  String name = '',
  String remarks = '',
  String action = '',
}) => VodItem(
  id: 'config-center',
  name: name,
  pic: pic,
  remarks: remarks,
  sourceKey: 'nodejs_baseset',
  action: action,
);

void main() {
  group('catConfigWebsiteOf', () {
    test('中继改写后的二维码海报：url 保留中继前缀，path 为 /website', () {
      const pic =
          'http://127.0.0.1:9978/nodecat/3b1bb5459f439cb955388984f2b109e3'
          '/website/api/config/qr?url=http%3A%2F%2F127.0.0.1%3A19907%2Fwebsite';
      final config = catConfigWebsiteOf(_item(pic: pic, name: '扫码配置'));
      expect(config, isNotNull);
      expect(
        config!.url,
        'http://127.0.0.1:9978/nodecat/3b1bb5459f439cb955388984f2b109e3/website',
      );
      expect(config.path, '/website');
    });

    test('直连 bundle 端口的二维码海报', () {
      const pic =
          'http://127.0.0.1:19907/website/api/config/qr'
          '?url=http%3A%2F%2F127.0.0.1%3A19907%2Fwebsite';
      final config = catConfigWebsiteOf(_item(pic: pic));
      expect(config!.url, 'http://127.0.0.1:19907/website');
      expect(config.path, '/website');
    });

    test('海报带 @Headers 后缀时先剥掉再识别', () {
      const pic =
          'http://127.0.0.1:19907/website/api/config/qr?url=x@Referer=http://ref';
      expect(
        catConfigWebsiteOf(_item(pic: pic))?.url,
        'http://127.0.0.1:19907/website',
      );
    });

    test('url 参数指向外站时仍只用同源路径，不跟着打开外站', () {
      const pic =
          'http://127.0.0.1:19907/website/api/config/qr?url=https://evil.com';
      expect(
        catConfigWebsiteOf(_item(pic: pic))?.url,
        'http://127.0.0.1:19907/website',
      );
    });

    test('普通海报 / 非配置中心路径 / 外站海报不识别', () {
      expect(catConfigWebsiteOf(_item(pic: 'http://img/a.jpg')), isNull);
      expect(
        catConfigWebsiteOf(
          _item(
            pic: 'http://127.0.0.1:19907/api/config/qr?url=https://evil.com',
          ),
        ),
        isNull,
      );
      expect(
        catConfigWebsiteOf(
          _item(pic: 'https://evil.com/website/api/config/qr?url=x'),
        ),
        isNull,
      );
      expect(catConfigWebsiteOf(_item()), isNull);
    });
  });
}
