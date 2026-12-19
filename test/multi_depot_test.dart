import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/config_parser.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/widgets/repo_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeHttp extends AppHttp {
  _FakeHttp(this.responses);

  final Map<String, String> responses;
  final List<String> requests = [];

  @override
  Future<HttpResponseText> getText(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 15),
    bool useDoh = false,
  }) async {
    requests.add(url);
    final body = responses[url];
    if (body == null) throw Exception('404: $url');
    return HttpResponseText(url, body, 200, 'application/json');
  }

  @override
  Future<HttpResponseText?> probeText(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 15),
    int maxBytes = 32 << 10,
    bool useDoh = false,
    bool skipBinaryMedia = false,
  }) async => null;
}

Future<AppState> _newApp(AppHttp http) async {
  final tokens = <String, String>{};
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(driveTokens: () => tokens, localSeed: () => {}),
    PySpiderService(driveTokens: () => tokens),
    JarSpiderService(
      driveTokens: () => tokens,
      driveSeed: () => {},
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

String _siteConfig(String key) => jsonEncode({
  'sites': [
    {
      'key': key,
      'name': key.toUpperCase(),
      'type': 0,
      'api': 'https://$key.example/api',
    },
  ],
});

/// 等后台默认子仓加载完成：导入不再阻塞在第一条子仓上。
Future<void> _waitForFirstChild(AppState app) async {
  for (var i = 0; i < 200; i++) {
    final profile = app.activeProfile;
    if (profile != null && !profile.isLazy) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('多仓默认子仓没有在预期时间内加载');
}

const _depotUrl = 'https://depot.example/dc.txt';
const _aUrl = 'https://a.example/config.json';
const _bUrl = 'https://b.example/config.json';

Map<String, String> _responses() => {
  _depotUrl: jsonEncode({
    'urls': [
      {'name': 'A', 'url': _aUrl},
      {'name': 'B', 'url': _bUrl},
    ],
  }),
  _aUrl: _siteConfig('a'),
  _bUrl: _siteConfig('b'),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('kniephos-depot-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => supportDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await supportDir.delete(recursive: true);
  });

  test('多仓识别兼容 urls 与 sites 并存、顶层数组与外层包裹', () {
    final withSites = ConfigParser.parse(
      jsonEncode({
        'sites': <dynamic>[],
        'urls': [
          {'name': 'A', 'url': _aUrl},
        ],
      }),
    );
    expect(withSites.multiUrls.single.name, 'A');

    final asArray = ConfigParser.parse(
      jsonEncode([
        {'name': 'A', 'url': _aUrl},
        {'url': _bUrl},
      ]),
    );
    expect(asArray.multiUrls.length, 2);

    final asMap = ConfigParser.parse(
      jsonEncode({
        'urls': {
          'A': _aUrl,
          'B': {'url': _bUrl},
        },
      }),
    );
    expect(asMap.multiUrls.map((e) => e.name), ['A', 'B']);

    final wrapped = ConfigParser.parse(
      jsonEncode({
        'data': {
          'urls': [
            {'url': _aUrl},
          ],
        },
      }),
    );
    expect(wrapped.multiUrls.single.url, _aUrl);
  });

  test('多仓导入只拉取第一个子仓，其余保持未加载', () async {
    final http = _FakeHttp(_responses());
    final app = await _newApp(http);

    final outcome = await app.importFromUrl(_depotUrl, name: '测试多仓');
    // 导入立即返回（不阻塞等第一条子仓），首个子仓在后台加载。
    expect(outcome.profile.isLazy, isTrue);
    await _waitForFirstChild(app);

    expect(outcome.depotChildCount, 2);
    expect(app.profiles.length, 2);
    expect(app.activeProfile!.name, 'A');
    expect(app.config!.sites.map((s) => s.key), ['a']);
    expect(app.profiles.where((p) => p.isLazy).length, 1);
    expect(http.requests.where((url) => url == _bUrl), isEmpty);
    expect(app.depotGroups.single.name, '测试多仓');
    expect(app.depotGroups.single.children.length, 2);
  });

  test('首个子仓拉取失败不影响导入，其他子仓仍可切换', () async {
    // A 没有响应（模拟第一条订阅失联），B 正常。
    final http = _FakeHttp({
      _depotUrl: jsonEncode({
        'urls': [
          {'name': 'A', 'url': _aUrl},
          {'name': 'B', 'url': _bUrl},
        ],
      }),
      _bUrl: _siteConfig('b'),
    });
    final app = await _newApp(http);

    final outcome = await app.importFromUrl(_depotUrl);
    expect(outcome.depotChildCount, 2);
    expect(outcome.profile.isLazy, isTrue);
    expect(app.profiles.length, 2);

    // 给后台失败留出时间：A 仍是未加载，但导入已经成功返回。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final a = app.profiles.firstWhere((p) => p.url == _aUrl);
    expect(a.isLazy, isTrue);

    final b = app.profiles.firstWhere((p) => p.url == _bUrl);
    await app.activateProfile(b.id);
    expect(app.config!.sites.map((s) => s.key), ['b']);
  });

  test('切换到未加载子仓时才拉取该子仓', () async {
    final http = _FakeHttp(_responses());
    final app = await _newApp(http);
    await app.importFromUrl(_depotUrl);
    await _waitForFirstChild(app);
    final b = app.profiles.firstWhere((p) => p.url == _bUrl);
    expect(b.isLazy, isTrue);

    await app.activateProfile(b.id);

    final loadedB = app.profiles.firstWhere((p) => p.url == _bUrl);
    expect(loadedB.isLazy, isFalse);
    expect(app.activeProfile!.url, _bUrl);
    expect(app.config!.sites.map((s) => s.key), ['b']);
    expect(http.requests.where((url) => url == _bUrl).length, 1);
  });

  test('多仓预览不拉取任何子仓正文', () async {
    final http = _FakeHttp(_responses());
    final app = await _newApp(http);

    final preview = await app.previewImportFromUrl(_depotUrl);

    expect(preview.isDepot, isTrue);
    expect(preview.depotEntries.length, 2);
    expect(http.requests.where((url) => url == _aUrl), isEmpty);
    expect(http.requests.where((url) => url == _bUrl), isEmpty);
  });

  test('多仓分组与未加载状态落盘后可恢复', () async {
    final http = _FakeHttp(_responses());
    final app = await _newApp(http);
    await app.importFromUrl(_depotUrl, name: '测试多仓');
    await _waitForFirstChild(app);

    final reopened = await _newApp(_FakeHttp({}));
    reopened.profiles = reopened.store.loadProfiles();

    expect(reopened.depotGroups.single.name, '测试多仓');
    expect(reopened.depotGroups.single.children.length, 2);
    expect(reopened.profiles.where((p) => p.isLazy).length, 1);
  });

  test('删除多仓会移除全部子仓档案', () async {
    final http = _FakeHttp(_responses());
    final app = await _newApp(http);
    await app.importFromUrl(_depotUrl);
    await _waitForFirstChild(app);
    final depotId = app.depotGroups.single.id;

    await app.removeDepot(depotId);

    expect(app.profiles, isEmpty);
    expect(app.depotGroups, isEmpty);
    expect(app.activeProfileId, isNull);
  });

  test('改过名的子仓在仓库刷新后保留名字', () async {
    final http = _FakeHttp(_responses());
    final app = await _newApp(http);
    await app.importFromUrl(_depotUrl);
    await _waitForFirstChild(app);

    final b = app.profiles.firstWhere((p) => p.url == _bUrl);
    expect(b.isLazy, isTrue);
    await app.renameProfile(b.id, '我的 B');

    await app.refreshDepot(app.depotGroups.single.id);

    final after = app.profiles.firstWhere((p) => p.url == _bUrl);
    expect(after.name, '我的 B');
    expect(after.nameUpdatedAt, isNotNull);
  });

  testWidgets('TV 仓库面板使用大屏卡片且当前子仓自动聚焦', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final app = await _newApp(_FakeHttp({}));
    app.profiles = [
      ConfigProfile(
        id: 'a',
        name: 'A',
        url: _aUrl,
        rawJson: _siteConfig('a'),
        importedAt: DateTime(2026),
        siteCount: 1,
        depotId: _depotUrl,
        depotName: '测试多仓',
        depotOrder: 0,
      ),
      ConfigProfile(
        id: 'b',
        name: 'B',
        url: _bUrl,
        rawJson: '',
        importedAt: DateTime(2026),
        depotId: _depotUrl,
        depotName: '测试多仓',
        depotOrder: 1,
      ),
    ];
    await app.activateProfile('a');

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showImmersiveRepoPicker(context),
                child: const Text('打开仓库'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开仓库'));
    await tester.pumpAndSettle();

    expect(find.text('切换仓库 / 订阅'), findsOneWidget);
    expect(find.text('未加载 · 切换时拉取'), findsOneWidget);
    final activeTile = find
        .ancestor(of: find.text('A'), matching: find.byType(InkWell))
        .first;
    expect(tester.widget<InkWell>(activeTile).autofocus, isTrue);
  });
}
