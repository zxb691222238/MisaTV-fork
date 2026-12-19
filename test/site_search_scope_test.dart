import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/matching/source_ranking.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/search_page.dart';
import 'package:kniephos/ui/widgets/site_favorites.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录每次搜索实际下发的站点范围，不真的打源站。
class _RecordingSearchService extends SearchService {
  _RecordingSearchService(super.sourceService);

  final List<List<SourceBean>> calls = [];

  @override
  Stream<SearchProgress> search(
    String keyword,
    List<SourceBean> sites, {
    Set<String> blockedSources = const {},
    AutoSwitchSearchFilter? autoFilter,
  }) {
    calls.add(List<SourceBean>.from(sites));
    return Stream<SearchProgress>.value(
      SearchProgress(
        items: const [],
        perSource: const [],
        done: sites.length,
        total: sites.length,
        finished: true,
      ),
    );
  }
}

Future<({AppState app, _RecordingSearchService search})> _newApp() async {
  final http = AppHttp();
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
  final search = _RecordingSearchService(source);
  final app = AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: search,
    liveService: LiveService(http, source),
    driveTokens: tokens,
  );
  app.profiles = [
    ConfigProfile(
      id: 'p1',
      name: '测试订阅',
      url: '',
      rawJson: jsonEncode({
        'sites': [
          {
            'key': 'a',
            'name': 'A 站',
            'type': 0,
            'api': 'https://a.example/api',
            'searchable': 1,
          },
          {
            'key': 'b',
            'name': 'B 站',
            'type': 0,
            'api': 'https://b.example/api',
            'searchable': 1,
          },
          {
            'key': 'c',
            'name': 'C 站',
            'type': 0,
            'api': 'https://c.example/api',
            'searchable': 0,
          },
        ],
      }),
      importedAt: DateTime(2026),
      siteCount: 3,
    ),
  ];
  await app.activateProfile('p1');
  return (app: app, search: search);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('kniephos-scope-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => supportDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await supportDir.delete(recursive: true);
  });

  test('跨订阅收藏同 key 站点互不影响，已删除站点不显示', () async {
    final app = (await _newApp()).app;
    final other = app.profiles.first.copyWith(id: 'p2');
    app.profiles.add(other);
    await app.toggleFavoriteSite('p1', 'a');
    await app.toggleFavoriteSite('p2', 'a');
    expect(app.favoriteSites().map((e) => e.profile.id), ['p1', 'p2']);
    await app.toggleFavoriteSite('p1', 'a');
    expect(app.isFavoriteSite('a'), isFalse);
    expect((await LocalStore.create()).siteFavorites('p2'), ['a']);
    app.profiles[1] = other.copyWith(deletedSiteKeys: ['a']);
    expect(app.favoriteSites(), isEmpty);
  });

  testWidgets('收藏夹选站同时激活所属订阅和站点', (tester) async {
    final app = (await _newApp()).app;
    app.profiles.add(app.profiles.first.copyWith(id: 'p2', name: '第二份订阅'));
    await app.toggleFavoriteSite('p2', 'b');
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSiteFavorites(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('第二份订阅'), findsOneWidget);
    await tester.tap(find.text('B 站'));
    await tester.pumpAndSettle();
    expect(app.activeProfileId, 'p2');
    expect(app.activeSiteKey, 'b');
    expect(find.text('站点收藏夹'), findsNothing);
  });

  testWidgets('带站点 key 的外部搜索只查该站点', (tester) async {
    final (:app, :search) = await _newApp();
    app.requestSearch('测试', siteKey: 'a');

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(search.calls.length, 1);
    expect(search.calls.single.map((s) => s.key), ['a']);
  });

  testWidgets('不带站点 key 的外部搜索仍然搜全部可搜索站点', (tester) async {
    final (:app, :search) = await _newApp();
    app.requestSearch('测试');

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(search.calls.length, 1);
    expect(search.calls.single.map((s) => s.key), ['a', 'b']);
  });

  testWidgets('指定站点不可搜索时提示且不退化成全源搜索', (tester) async {
    final (:app, :search) = await _newApp();
    app.requestSearch('测试', siteKey: 'c');

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.pumpAndSettle();

    expect(search.calls, isEmpty);
    expect(find.text('当前站点不支持搜索'), findsOneWidget);
  });
}
