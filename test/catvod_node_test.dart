import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/js_spider/js_spider_script.dart';
import 'package:kniephos/services/js_spider/node_cat_vod.dart';

void main() {
  test('nodecat 站点按 JS 蜘蛛处理，不会误判为 JAR', () {
    const site = SourceBean(
      key: 'nodejs_douban',
      name: '豆瓣',
      type: 3,
      api: 'nodecat://abc123/spider/douban/3',
    );

    expect(site.isJsSpider, isTrue);
    expect(site.isJarSpider, isFalse);
    expect(site.supported, isTrue);
  });

  test('脚本校验拒绝网页、字节码和二进制内容', () {
    expect(
      () => validateCatVodScript(
        '<html>proxy</html>',
        'https://example.test/index.js',
      ),
      throwsA(isA<SourceException>()),
    );
    expect(
      () =>
          validateCatVodScript('//bb binary', 'https://example.test/index.js'),
      throwsA(isA<SourceException>()),
    );
    expect(
      () => validateCatVodScript(
        'abc${String.fromCharCode(0)}def',
        'https://example.test/index.js',
      ),
      throwsA(isA<SourceException>()),
    );
    expect(
      () => validateCatVodScript('var x = 1;', 'https://example.test/index.js'),
      returnsNormally,
    );
  });

  test('Node 错误正文提取结论并移除 URL 查询凭据', () {
    final detail = nodeCatErrorDetail(
      '{"statusCode":403,"error":"java.lang.Exception: 签名服务 HTTP 403",'
          '"debug":"https://user:secret@example.test/sign?token=secret-value"}',
      '',
    );
    expect(detail, 'java.lang.Exception: 签名服务 HTTP 403');
    expect(detail, isNot(contains('secret')));
  });

  test('Node 纯文本错误保留结论但隐藏查询参数', () {
    final detail = nodeCatErrorDetail(
      '请求失败 https://user:password@example.test/sign?token=secret-value&uid=123',
      '',
    );
    expect(detail, contains('example.test/sign'));
    expect(detail, contains('token'));
    expect(detail, isNot(contains('secret-value')));
    expect(detail, isNot(contains('user:password')));
    expect(detail, isNot(contains('uid=123')));
  });

  test('无法识别的 JSON 错误不把完整响应送进日志', () {
    final detail = nodeCatErrorDetail('{"token":"secret-value"}', '');
    expect(detail, isEmpty);
  });

  test('脚本错误信息不暴露 URL 中的账号密码', () {
    expect(
      () => validateCatVodScript(
        '<html></html>',
        'http://user:secret@example.test/index.js',
      ),
      throwsA(
        isA<SourceException>().having(
          (e) => e.message,
          'message',
          allOf(contains('example.test'), isNot(contains('user:secret'))),
        ),
      ),
    );
  });
}
