import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/dav.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/sync/subscription_links.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/sync_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 两台「设备」共用同一个本地 WebDAV 服务时的真实同步流程。
///
/// 覆盖设置页最容易出问题的链路：GET 404 → 合并本机 → MKCOL + PUT，
/// 另一台设备再 GET → 合并进本地历史。
Future<AppState> _newApp() async {
  final http = AppHttp();
  final tokens = <String, String>{};
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(
      driveTokens: () => tokens,
      localSeed: () => <String, String>{},
    ),
    PySpiderService(driveTokens: () => tokens),
    JarSpiderService(
      driveTokens: () => tokens,
      driveSeed: () => <String, String>{},
      http: http,
    ),
  );
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: tokens,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  final files = <String, String>{};
  final dirs = <String>{'/dav'};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_test 默认把 HttpClient 换成「一律失败」的桩。
    HttpOverrides.global = null;
    files.clear();
    dirs
      ..clear()
      ..add('/dav');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      if (req.method == 'MKCOL') {
        final dir = path.replaceAll(RegExp(r'/+$'), '');
        req.response.statusCode = dirs.add(dir) ? 201 : 405;
        await req.response.close();
        return;
      }
      if (req.method == 'PUT') {
        final cut = path.lastIndexOf('/');
        final parent = cut <= 0 ? '' : path.substring(0, cut);
        final body = await utf8.decoder.bind(req).join();
        if (!dirs.contains(parent)) {
          req.response.statusCode = 409;
        } else {
          files[path] = body;
          req.response.statusCode = 201;
        }
        await req.response.close();
        return;
      }
      final body = files[path];
      req.response.statusCode = body == null ? 404 : 200;
      if (body != null) req.response.write(body);
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('手动订阅同步隔离历史文件，保留其他地址并排除本地文件和内嵌账号', () async {
    final app = await _newApp();
    final dav = await app.saveDavServer(
      DavServer(
        id: '',
        name: 'local',
        url: 'http://127.0.0.1:${server.port}/dav',
        username: 'u',
        password: 'p',
      ),
    );
    final links = SubscriptionLinks(app.davService, dav.id, '');
    expect(await links.read(), isEmpty);
    ConfigProfile profile(String url) => ConfigProfile(
      id: url,
      name: '测试',
      url: url,
      rawJson: 'private-config',
      importedAt: DateTime(2026),
    );
    final local = SubscriptionLinks.local([
      profile('https://EXAMPLE.org:443/a.json'),
      profile('file:///local.json'),
      profile('https://user:pass@example.org/resource'),
    ]);
    expect(local, {'https://example.org/a.json': '测试'});
    await links.upload(local);
    await links.upload({'https://example.org/b.json': '第二条'});
    expect(await links.read(), {...local, 'https://example.org/b.json': '第二条'});
    expect(files.containsKey('/dav/MisaTV/sync.json'), isFalse);
    expect(files.values.single, isNot(contains('private-config')));
    files['/dav${links.path}'] = 'invalid';
    await expectLater(links.upload(local), throwsFormatException);
    expect(files['/dav${links.path}'], 'invalid');
  });

  test('两台设备通过 WebDAV 互相同步历史', () async {
    DavServer serverOf() => DavServer(
      id: '',
      name: 'local',
      url: 'http://127.0.0.1:${server.port}/dav',
      username: 'u',
      password: 'p',
    );

    final a = await _newApp();
    final savedA = await a.saveDavServer(serverOf());
    a.history = [
      HistoryItem(
        key: 'demo|1',
        name: '测试影片',
        updatedAt: 1700000000000,
        episodeName: '第1集',
      ),
    ];
    final reportA = await a.syncViaWebDav(serverId: savedA.id);
    expect(reportA.pushed, isTrue);
    expect(files['/dav/MisaTV/sync.json'], contains('测试影片'));
    expect(a.syncSettings.lastSyncAt, greaterThan(0));

    // 模拟另一台全新设备：本地存储清空，只保留同一个 WebDAV 地址。
    SharedPreferences.setMockInitialValues({});
    final b = await _newApp();
    final savedB = await b.saveDavServer(serverOf());
    await b.syncViaWebDav(serverId: savedB.id);
    expect(b.history.any((e) => e.name == '测试影片'), isTrue);
  });

  test('订阅自定义名称随 WebDAV 同步，对端没有该订阅时不导入', () async {
    DavServer serverOf() => DavServer(
      id: '',
      name: 'local',
      url: 'http://127.0.0.1:${server.port}/dav',
      username: 'u',
      password: 'p',
    );

    ConfigProfile profile({
      required String id,
      required String name,
      required String url,
      int? nameUpdatedAt,
    }) => ConfigProfile(
      id: id,
      name: name,
      url: url,
      rawJson: '{"sites":[]}',
      importedAt: DateTime(2026),
      nameUpdatedAt: nameUpdatedAt,
    );

    const urlA = 'https://a.example/config.json';
    const urlB = 'https://b.example/config.json';

    final a = await _newApp();
    final savedA = await a.saveDavServer(serverOf());
    a.profiles = [
      profile(id: 'p1', name: 'a.example.com', url: urlA),
      profile(id: 'p2', name: 'b.example.com', url: urlB),
    ];
    await a.renameProfile('p1', '我的订阅');
    await a.syncViaWebDav(serverId: savedA.id);
    expect(files['/dav/MisaTV/sync.json'], contains('我的订阅'));

    // 另一台设备只有同链接的自动名档案，且没有第二条链接：改名生效、不导入。
    SharedPreferences.setMockInitialValues({});
    final b = await _newApp();
    final savedB = await b.saveDavServer(serverOf());
    b.profiles = [profile(id: 'q1', name: 'a.example.com', url: urlA)];
    final report = await b.syncViaWebDav(serverId: savedB.id);
    expect(report.profileNamesChanged, 1);
    expect(b.profiles.length, 1);
    expect(b.profiles.single.name, '我的订阅');
    expect(b.profiles.single.nameUpdatedAt, isNotNull);

    // 本机改名时间更新时保留本机名字。
    SharedPreferences.setMockInitialValues({});
    final c = await _newApp();
    final savedC = await c.saveDavServer(serverOf());
    c.profiles = [
      profile(
        id: 'r1',
        name: '本机新名',
        url: urlA,
        nameUpdatedAt: DateTime.now().millisecondsSinceEpoch + 60000,
      ),
    ];
    final reportC = await c.syncViaWebDav(serverId: savedC.id);
    expect(reportC.profileNamesChanged, 0);
    expect(c.profiles.single.name, '本机新名');
  });

  testWidgets('只有一个 WebDAV 服务器时同步页自动选中，不再要求手动选择', (tester) async {
    final app = await _newApp();
    await app.saveDavServer(
      DavServer(
        id: '',
        name: 'local',
        url: 'http://127.0.0.1:${server.port}/dav',
        username: 'u',
        password: 'p',
      ),
    );
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: SyncPage()),
      ),
    );
    await tester.pumpAndSettle();
    // 下拉框直接显示唯一服务器（FormField 只在创建时读取 initialValue，
    // 旧实现会让这里保持空白，点「立即同步」只会提示请先选择服务器）。
    expect(find.text('local'), findsOneWidget);
    expect(find.text('立即同步'), findsOneWidget);
    app.profiles = [
      ConfigProfile(
        id: 'one',
        name: '测试订阅',
        url: 'https://example.org/one',
        rawJson: '{}',
        importedAt: DateTime(2026),
      ),
    ];
    await tester.ensureVisible(find.text('上传订阅链接'));
    await tester.tap(find.text('上传订阅链接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('测试订阅'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '上传'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('测试订阅'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '上传'))
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(files, isEmpty);
  });
}
