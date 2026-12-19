import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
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

const _urlOne = 'https://one.example/config.json';
const _urlTwo = 'https://two.example/config.json';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp(
      'kniephos-profile-test-',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => supportDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await supportDir.delete(recursive: true);
  });

  for (final suffix in ['/?ac=list&token=a%2Bb', '']) {
    test('CMS 直链预览、导入、刷新及查询参数 $suffix', () async {
      final url = 'https://cms.example/api.php/provide/vod$suffix';
      const page =
          '{"code":1,"list":[{"vod_id":42,"vod_name":"示例"}],'
          '"class":[{"type_id":3,"type_name":"电影"}]}';
      final http = _FakeHttp({url: page});
      final app = await _newApp(http);
      final preview = await app.previewImportFromUrl(url);
      expect(preview.siteCount, 1);
      expect(preview.text, isNot(contains('vod_name')));
      await app.commitImportPreview(preview);
      final site = app.activeSite!;
      expect(site.type, 1);
      expect(site.api, url);
      expect(site.name, 'cms.example');
      final cms = CmsSource(http);
      expect((await cms.home(site)).classes.single.id, '3');
      final detail = suffix.isEmpty
          ? '$url?ac=detail'
          : url.replaceFirst('ac=list', 'ac=detail');
      http.responses['$detail&t=3&pg=1'] = page;
      http.responses['$detail&ids=42'] = page;
      http.responses['$detail&wd=test'] = page;
      expect((await cms.category(site, '3', '1', {})).items.single.id, '42');
      expect((await cms.detail(site, '42'))!.name, '示例');
      expect((await cms.search(site, 'test')).single.id, '42');
      http.responses[url] = page.replaceFirst('示例', '新片');
      await app.refreshProfile(app.profiles.single.id);
      expect(app.activeSite!.key, site.key);
      expect(app.profiles.single.url, url);
      expect(app.profiles.single.rawJson, isNot(contains('新片')));
    });
  }

  test('CMS 接口报错和普通 JSON 列表不导入，已有 TVBox 配置优先', () async {
    const url = 'https://cms.example/api.php/provide/vod';
    const page = '{"list":[{"vod_id":42,"vod_name":"示例"}]}';
    final http = _FakeHttp({url: '{"code":0,"list":[]}', _urlOne: page});
    final app = await _newApp(http);
    for (final invalid in [url, _urlOne]) {
      await expectLater(
        app.previewImportFromUrl(invalid),
        throwsFormatException,
      );
    }
    http.responses[url] = jsonEncode({
      ...jsonDecode(page) as Map,
      ...jsonDecode(_siteConfig('one')) as Map,
    });
    await app.importFromUrl(url);
    expect(app.activeSite!.key, 'one');
  });

  test('只改名：不发请求、写入名称时间戳', () async {
    final http = _FakeHttp({_urlOne: _siteConfig('one')});
    final app = await _newApp(http);
    await app.importFromUrl(_urlOne);
    final id = app.profiles.single.id;
    http.requests.clear();

    final outcome = await app.updateProfile(id, name: '我的订阅');

    expect(outcome, isNull);
    expect(http.requests, isEmpty);
    expect(app.profiles.single.name, '我的订阅');
    expect(app.profiles.single.nameUpdatedAt, isNotNull);
    expect(app.profiles.single.url, _urlOne);
  });

  test('改地址成功：内容换新、旧墓碑清空、旧内容进订阅历史', () async {
    final http = _FakeHttp({
      _urlOne: _siteConfig('one'),
      _urlTwo: _siteConfig('two'),
    });
    final app = await _newApp(http);
    await app.importFromUrl(_urlOne);
    final id = app.profiles.single.id;
    final oldRawJson = app.profiles.single.rawJson;
    app.profiles = [
      app.profiles.single.copyWith(
        deletedSiteKeys: const ['ghost'],
        addedSiteKeys: const ['local'],
      ),
    ];

    final outcome = await app.updateProfile(id, url: _urlTwo);

    expect(outcome, isNotNull);
    final after = app.profiles.single;
    expect(after.url, _urlTwo);
    expect(after.rawJson, contains('"two"'));
    expect(after.deletedSiteKeys, isEmpty);
    expect(after.addedSiteKeys, isEmpty);
    expect(after.lastRefreshAt, isNotNull);
    expect(app.profileHistory.any((s) => s.rawJson == oldRawJson), isTrue);
    expect(app.profileHistory.first.url, _urlOne);
  });

  test('改地址失败：档案保持原样', () async {
    final http = _FakeHttp({_urlOne: _siteConfig('one')});
    final app = await _newApp(http);
    await app.importFromUrl(_urlOne);
    final id = app.profiles.single.id;
    final before = app.profiles.single;

    await expectLater(
      app.updateProfile(id, url: 'https://missing.example/config.json'),
      throwsA(anything),
    );

    final after = app.profiles.single;
    expect(after.id, before.id);
    expect(after.url, before.url);
    expect(after.rawJson, before.rawJson);
    expect(after.deletedSiteKeys, before.deletedSiteKeys);
    expect(after.addedSiteKeys, before.addedSiteKeys);
  });

  test('改地址失败时名称仍然保存', () async {
    final http = _FakeHttp({_urlOne: _siteConfig('one')});
    final app = await _newApp(http);
    await app.importFromUrl(_urlOne);
    final id = app.profiles.single.id;

    await expectLater(
      app.updateProfile(
        id,
        name: '我的订阅',
        url: 'https://missing.example/config.json',
      ),
      throwsA(anything),
    );

    expect(app.profiles.single.name, '我的订阅');
    expect(app.profiles.single.url, _urlOne);
  });

  test('地址与其它订阅重复时拒绝', () async {
    final http = _FakeHttp({
      _urlOne: _siteConfig('one'),
      _urlTwo: _siteConfig('two'),
    });
    final app = await _newApp(http);
    await app.importFromUrl(_urlOne);
    await app.importFromUrl(_urlTwo);
    final one = app.profiles.firstWhere((p) => p.url == _urlOne);

    await expectLater(
      app.updateProfile(one.id, url: _urlTwo),
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('已存在于订阅'),
        ),
      ),
    );
    expect(app.profiles.firstWhere((p) => p.id == one.id).url, _urlOne);
  });

  test('多仓子仓不允许改地址', () async {
    final app = await _newApp(_FakeHttp({}));
    app.profiles = [
      ConfigProfile(
        id: 'child',
        name: '子仓',
        url: _urlOne,
        rawJson: _siteConfig('one'),
        importedAt: DateTime(2026),
        depotId: 'https://depot.example/dc.txt',
        depotName: '多仓',
      ),
    ];

    await expectLater(
      app.updateProfile('child', url: _urlTwo),
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('多仓子仓'),
        ),
      ),
    );
  });

  test('本地档案只能改名称，传地址时按协议校验拒绝', () async {
    final app = await _newApp(_FakeHttp({}));
    app.profiles = [
      ConfigProfile(
        id: 'local',
        name: '本地配置',
        url: '',
        rawJson: _siteConfig('one'),
        importedAt: DateTime(2026),
      ),
    ];

    final outcome = await app.updateProfile('local', name: '我的本地');
    expect(outcome, isNull);
    expect(app.profiles.single.name, '我的本地');

    await expectLater(
      app.updateProfile('local', url: 'ftp://example.com/config.json'),
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('http'),
        ),
      ),
    );
  });
}
