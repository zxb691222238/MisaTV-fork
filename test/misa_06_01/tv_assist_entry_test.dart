// MISA-06-01 T1：电视首页空态与设置「订阅配置」两个手机协助入口；
// 无订阅时突出手机导入，已有订阅但片源为空时改为切源/搜索，不误导重复导入。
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
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/immersive_home_page.dart';
import 'package:kniephos/ui/immersive/immersive_settings_widgets.dart';
import 'package:kniephos/ui/immersive/settings/group_content.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 1, api: '');

class _EmptySource extends SourceService {
  _EmptySource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  @override
  Future<CmsResult> home(SourceBean site) async => const CmsResult();
}

Future<AppState> _app({bool withSite = false}) async {
  final http = AppHttp();
  final source = _EmptySource(http);
  final store = await LocalStore.create();
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final runtime = await ViewerMemberRuntime.bootstrap(store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  app.debugSetConfig(
    withSite ? const SiteConfig(sites: [_site]) : const SiteConfig(),
  );
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const windowChannel = MethodChannel('window_manager');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          switch (call.method) {
            case 'isMaximized':
            case 'isFullScreen':
            case 'isPreventClose':
              return false;
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
  });

  testWidgets('空电视首页提供“手机协助导入”，设置订阅组也有手机协助', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final app = await _app();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: const Scaffold(body: ImmersiveHomePage()),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('手机协助导入'), findsOneWidget);
    expect(find.textContaining('先在设置里导入订阅'), findsOneWidget);

    final group = subscriptionGroup(app);
    expect(group.title, '订阅配置');
    final first = group.items.first;
    expect(first, isA<TvActionItem>());
    expect((first as TvActionItem).title, '手机协助');
    expect(first.hint, contains('电视本机预览并确认'));
  });

  testWidgets('已有订阅但片源为空：提示切换源/搜索，不再突出手机导入', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final app = await _app(withSite: true);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: const Scaffold(body: ImmersiveHomePage()),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('当前源没有内容'), findsOneWidget);
    expect(find.textContaining('在右上角切换其它源'), findsOneWidget);
    expect(find.text('手机协助导入'), findsNothing);
  });
}
