// 假 bundle 里的 ${classesJson} 后紧跟分号，花括号是必要的；lint 误判。
// ignore_for_file: unnecessary_brace_in_string_interps
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/js_spider/node_cat_vod.dart';
import 'package:kniephos/services/relay/local_relay.dart';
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

    // 可选动作的子路由不存在（404）时返回空串，不抛错：真实猫源 bundle 大量
    // 不注册 homeVod / search，抛错会把首页 / 搜索整页拖垮。
    expect(await service.invoke(site, 'homeVod', const []), isEmpty);
    expect(await service.invoke(site, 'search', const ['关键词']), isEmpty);
    // 必需动作仍然要报错，不能被当成「没有结果」。
    await expectLater(
      service.invoke(site, 'category', const ['tid', '1', true, {}]),
      throwsA(isA<SourceException>()),
    );

    source = fakeBundle(
      '[{"type_id":"movie","type_name":"电影"},'
      '{"type_id":"series","type_name":"剧集"}]',
    );
    checksum = md5.convert(utf8.encode(source)).toString();
    await service.loadConfig(url);
    final refreshed = jsonDecode(await service.invoke(site, 'home', const []));
    expect((refreshed as Map)['class'], hasLength(2));
  });

  test('bundle 自指地址改写成中继路由，并可经中继取回', () async {
    final node = await _findNode();
    if (node == null) {
      markTestSkipped('测试机未安装 Node.js');
      return;
    }
    final root = await Directory.systemTemp.createTemp(
      'kniephos-catvod-relay-',
    );
    // 真实猫源会把「指向自己端口的绝对地址」写进响应（封面 / 播放代理）。
    const source = '''
import http from 'node:http';

const PORT = Number(process.env.PORT || 9988);
const config = {video: {sites: [{
  key: 'demo', name: '演示源', type: 3, api: '/spider/demo/3', searchable: 1
}]}};

http.createServer((req, res) => {
  if (req.url === '/config') {
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify(config));
    return;
  }
  if (req.url === '/spider/demo/3/home') {
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify({
      class: [], list: [],
      self: 'http://127.0.0.1:' + PORT + '/imageProxy?url=a'
    }));
    return;
  }
  if (req.url.startsWith('/imageProxy')) {
    res.end('IMAGE-BYTES');
    return;
  }
  res.statusCode = 404;
  res.end('{}');
}).listen(PORT, '127.0.0.1');
''';
    final checksum = md5.convert(utf8.encode(source)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('.md5')) {
        request.response.write(checksum);
      } else {
        request.response.add(utf8.encode(source));
      }
      await request.response.close();
    });
    final service = NodeCatVodService.forTesting(root: root, node: node);
    await LocalRelay.instance.start(
      fileRoot: root.path,
      driveTokens: () => const {},
      rules: () => const [],
      purifyEnabled: () => false,
      catVodPort: (id) => service.ensurePort(id),
    );
    service.relayBaseUrl = () => LocalRelay.instance.baseUrl;
    addTearDown(() async {
      await service.dispose();
      await LocalRelay.instance.stop();
      await server.close(force: true);
      await root.delete(recursive: true);
    });

    HttpOverrides.global = null;
    final url = 'http://127.0.0.1:${server.port}/index.js.md5';
    final text = await service.loadConfig(url);
    final site = SourceBean.fromJson(
      Map<String, dynamic>.from(
        (jsonDecode(text) as Map<String, dynamic>)['sites'].first as Map,
      ),
    );

    final home = jsonDecode(await service.invoke(site, 'home', const []));
    final self = (home as Map)['self'] as String;
    // 地址不再绑定随机端口，而是稳定的中继路由。
    expect(self, startsWith('${LocalRelay.instance.baseUrl}/nodecat/'));
    expect(self, contains('/imageProxy?url=a'));

    // 经中继取回：即使此刻进程端口与写进地址时不同也能拿到内容。
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(self));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, 200);
      expect(body, 'IMAGE-BYTES');
    } finally {
      client.close(force: true);
    }
  });

  test('新式猫源（CJS 导出 start/stop）由宿主调用 start() 后导入', () async {
    final node = await _findNode();
    if (node == null) {
      markTestSkipped('测试机未安装 Node.js');
      return;
    }
    final root = await Directory.systemTemp.createTemp('kniephos-catpaw-test-');
    // 新一代猫源（CatPaw / panzy）：bundle 是 CJS，导出 {start, stop}，**绝不自
    // 启动**，而且只认 DEV_HTTP_PORT / DEV_HTTP_HOST（不读 PORT）。宿主必须
    // require 之后调用 start()，否则服务永远不 listen —— 表现为导入一直转圈。
    const source = '''
const http = require('node:http');

let server = null;

function start() {
  return new Promise((resolve) => {
    server = http.createServer((req, res) => {
      res.setHeader('content-type', 'application/json');
      if (req.url === '/config') {
        res.end(JSON.stringify({video: {sites: [{
          key: 'demo', name: '演示源', type: 3, api: '/spider/demo/3',
          searchable: 1, quickSearch: 1
        }]}}));
        return;
      }
      if (req.url === '/spider/demo/3/home') {
        res.end(JSON.stringify({
          class: [{type_id: 'movie', type_name: '电影'}], list: []
        }));
        return;
      }
      res.statusCode = 404;
      res.end('{}');
    }).listen(
      Number(process.env.DEV_HTTP_PORT || 0),
      process.env.DEV_HTTP_HOST || '127.0.0.1',
      resolve
    );
  });
}

function stop() {
  return new Promise((resolve) => {
    if (!server) { resolve(); return; }
    server.close(() => resolve());
  });
}

module.exports = { start, stop };
''';
    final checksum = md5.convert(utf8.encode(source)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('.md5')) {
        request.response.write(checksum);
      } else {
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

    HttpOverrides.global = null;
    final url = 'http://127.0.0.1:${server.port}/index.js.md5';
    final text = await service.loadConfig(url);
    final config = jsonDecode(text) as Map<String, dynamic>;
    final sites = config['sites'] as List;
    expect(sites, hasLength(1));
    final site = SourceBean.fromJson(
      Map<String, dynamic>.from(sites.first as Map),
    );
    expect(site.api, startsWith('nodecat://'));
    expect(site.api, endsWith('/spider/demo/3'));

    final home = jsonDecode(await service.invoke(site, 'home', const []));
    expect((home as Map)['class'], hasLength(1));
  });

  test('Dart 定制版新式猫源依赖 catServerFactory / catDartServerPort 全局也能启动', () async {
    final node = await _findNode();
    if (node == null) {
      markTestSkipped('测试机未安装 Node.js');
      return;
    }
    final root = await Directory.systemTemp.createTemp('kniephos-catpaw-dart-');
    // 这类 bundle 的 start() 直接引用宿主注入的全局：catServerFactory 用来建
    // HTTP 服务器，catDartServerPort() 返回 Dart 消息桥端口（桌面端没有，返回 0
    // 表示不启用）；并且会读传入的 start(config) 里的 config.color。
    // runner 不补齐这两个全局时，start() 直接抛
    // `catServerFactory is not defined`，导入报「猫源 Node 服务启动失败」。
    const source = '''
const http = require('node:http');

let server = null;

function start(config) {
  return new Promise((resolve) => {
    const color = config.color || [];
    server = catServerFactory((req, res) => {
      res.setHeader('content-type', 'application/json');
      if (req.url === '/config') {
        res.end(JSON.stringify({
          color,
          video: {sites: [{
            key: 'demo', name: '演示源', type: 3, api: '/spider/demo/3',
            searchable: 1, quickSearch: 1
          }]}
        }));
        return;
      }
      if (req.url === '/spider/demo/3/home') {
        res.end(JSON.stringify({
          class: [{type_id: 'movie', type_name: '电影'}], list: [],
          dartPort: catDartServerPort()
        }));
        return;
      }
      res.statusCode = 404;
      res.end('{}');
    }, {});
    server.listen(
      Number(process.env.DEV_HTTP_PORT || 0),
      process.env.DEV_HTTP_HOST || '127.0.0.1',
      resolve
    );
  });
}

function stop() {
  return new Promise((resolve) => {
    if (!server) { resolve(); return; }
    server.close(() => resolve());
  });
}

module.exports = { start, stop };
''';
    final checksum = md5.convert(utf8.encode(source)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('.md5')) {
        request.response.write(checksum);
      } else {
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

    HttpOverrides.global = null;
    final url = 'http://127.0.0.1:${server.port}/index.js.md5';
    final text = await service.loadConfig(url);
    final config = jsonDecode(text) as Map<String, dynamic>;
    final sites = config['sites'] as List;
    expect(sites, hasLength(1));
    final site = SourceBean.fromJson(
      Map<String, dynamic>.from(sites.first as Map),
    );
    expect(site.api, startsWith('nodecat://'));
    expect(site.api, endsWith('/spider/demo/3'));

    final home =
        jsonDecode(await service.invoke(site, 'home', const [])) as Map;
    expect(home['class'], hasLength(1));
    expect(home['dartPort'], 0);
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
