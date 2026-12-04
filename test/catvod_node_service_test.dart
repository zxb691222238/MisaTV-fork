// 假 bundle 里的 ${classesJson} 后紧跟分号，花括号是必要的；lint 误判。
// ignore_for_file: unnecessary_brace_in_string_interps
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/js_spider/node_cat_vod.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('猫源 .js.md5 支持 JPEG 伪装的 Node 脚本并导入完整配置', () async {
    final node = await _findNode();
    if (node == null) {
      markTestSkipped('测试机未安装 Node.js');
      return;
    }
    final root = await Directory.systemTemp.createTemp('kniephos-catvod-test-');
    // 假 bundle 必须像真 CatVodOpen 一样**自己起 HTTP 服务**。
    // runner 现在的契约是「以 index.js 为主脚本启动、等它 listen、再走 HTTP
    // 转发」；旧测试按旧契约写成了导出 Rtt(inject 对象)，与当前实现不符。
    // 假 bundle 的行数由传入的分类决定：测试后面会改脚本再拉一次，
    // 用来验证「脚本变了 → runner 重启 → 拿到新配置」。
    String fakeBundle(String classesJson) =>
        '''
import http from 'node:http';

const PORT = Number(process.env.PORT || 9988);
const config = {video: {sites: [{
  key: 'demo', name: '演示源', type: 3, api: '/spider/demo/3',
  searchable: 1, quickSearch: 1, filterable: 1
}]}};
const classes = ${classesJson};

http.createServer((req, res) => {
  res.setHeader('content-type', 'application/json');
  if (req.url === '/config') {
    res.end(JSON.stringify(config));
    return;
  }
  // 只有子路由才算命中：POST /spider/demo/3 本身必须 404，防止宿主漏拼 /home。
  if (req.url === '/spider/demo/3/home') {
    res.end(JSON.stringify({class: classes, list: []}));
    return;
  }
  res.statusCode = 404;
  res.end('{}');
}).listen(PORT, '127.0.0.1');
''';
    const oneClass = '[{"type_id":"movie","type_name":"电影"}]';
    var source = fakeBundle(oneClass);
    var checksum = md5.convert(utf8.encode(source)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('.md5')) {
        request.response.headers.contentType = ContentType.binary;
        request.response.write(checksum);
      } else {
        // 复现真实猫源：响应头声称 JPEG，正文实际是完整 Node bundle。
        request.response.headers.contentType = ContentType('image', 'jpeg');
        request.response.add(utf8.encode(source));
      }
      await request.response.close();
    });
    final service = NodeCatVodService.forTesting(root: root, node: node);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      await root.delete(recursive: true);
    });

    final url = 'http://127.0.0.1:${server.port}/index.js.md5';
    HttpOverrides.global = null;
    final text = await service.loadConfig(url);
    final config = jsonDecode(text) as Map<String, dynamic>;
    // 宿主必须把 CatVodOpen 的分区配置压平为根级 sites，ConfigParser 才认。
    final sites = config['sites'] as List;
    expect(sites, hasLength(1));
    final site = SourceBean.fromJson(
      Map<String, dynamic>.from(sites.first as Map),
    );
    expect(site.api, startsWith('nodecat://'));
    expect(site.api, endsWith('/spider/demo/3'));
    expect(site.isJsSpider, isTrue);

    final home = jsonDecode(await service.invoke(site, 'home', const []));
    expect((home as Map)['class'], hasLength(1));

    source = fakeBundle(
      '[{"type_id":"movie","type_name":"电影"},'
      '{"type_id":"series","type_name":"剧集"}]',
    );
    checksum = md5.convert(utf8.encode(source)).toString();
    await service.loadConfig(url);
    final refreshed = jsonDecode(await service.invoke(site, 'home', const []));
    expect((refreshed as Map)['class'], hasLength(2));
  });
}

Future<String?> _findNode() async {
  for (final candidate in [
    'node',
    if (Platform.isWindows)
      p.join(Directory.current.path, 'runtime', 'node', 'node.exe'),
    if (!Platform.isWindows)
      p.join(Directory.current.path, 'runtime', 'node', 'bin', 'node'),
    r'E:\Cache\npm-global\node.exe',
  ]) {
    try {
      final result = await Process.run(candidate, const ['--version']);
      if (result.exitCode == 0) return candidate;
    } catch (_) {}
  }
  return null;
}
