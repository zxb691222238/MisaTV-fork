import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/features_page.dart';
import 'package:kniephos/ui/widgets/glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _app() async {
  final http = AppHttp();
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(),
    PySpiderService(),
    JarSpiderService(http: http),
  );
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
}

/// 生产环境里功能页始终挂在 AppShell / ImmersiveShell 的 Scaffold 下，
/// ListTile 依赖它提供 Material 祖先；测试里补一个同样的外壳。
Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    home: Scaffold(body: home),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// 滚到某张卡片再按标题定位它里面的开关。
  ///
  /// 功能页有 3 张卡片、上千像素高，视口外的卡片根本不在树的可命中区域，
  /// 必须先 scrollUntilVisible；按 index 取 first 也会随卡片顺序变化而
  /// 静默指错控件（加卡片时正是这样失效的）。
  Future<SwitchListTile> switchInCard(
    WidgetTester tester,
    String cardTitle,
  ) async {
    final title = find.text(cardTitle);
    await tester.scrollUntilVisible(
      title,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    final card = find
        .ancestor(of: title, matching: find.byType(GlassPanel))
        .first;
    return tester.widget<SwitchListTile>(
      find.descendant(of: card, matching: find.byType(SwitchListTile)),
    );
  }

  testWidgets('功能页承载接收流转与内容过滤，默认状态正确', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    expect(find.text('功能'), findsOneWidget);
    // 三张卡片都在：一起看 / 接收设备流转 / 内容过滤。
    // 顺序按当前布局，视口外的卡片由 switchInCard 负责滚动。
    expect(find.text('一起看'), findsOneWidget);
    expect(find.text('创建房间'), findsOneWidget);
    expect(find.text('加入房间'), findsOneWidget);

    // 接收设备流转：默认不开启，避免应用一启动就在局域网里可见。
    expect(find.text('接收设备流转'), findsOneWidget);
    expect(find.text('允许其他设备推送到本机'), findsOneWidget);
    expect((await switchInCard(tester, '接收设备流转')).value, isFalse);

    // 内容过滤：默认关闭。
    await tester.scrollUntilVisible(
      find.text('屏蔽 R18 / 成人内容'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('屏蔽 R18 / 成人内容'), findsOneWidget);
    expect((await switchInCard(tester, '内容过滤')).value, isFalse);
  });

  testWidgets('内容过滤开启后开关与状态同步', (tester) async {
    final app = await _app();
    // 直接写入已开启且带密码的配置，绕过密码弹窗（弹窗本身由人工流程覆盖）。
    await app.setContentFilter(
      app.contentFilter.copyWith(enabled: true, passwordHash: 'scrypt\$x\$y'),
    );
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    expect((await switchInCard(tester, '内容过滤')).value, isTrue);
  });

  // 真实的 HTTP 服务不能在 testWidgets 的 fake_async 里启动（会留下
  // _HttpServer 的 idleTimeout 定时器，测试结束时被判为 pending timer）。
  // 这里用 test() 走真实 IO，只验证状态机本身。
  test('接收流转开关切换状态且可关闭', () async {
    final app = await _app();
    addTearDown(app.stopLanSyncServer);

    expect(app.flowReceiveEnabled, isFalse);
    await app.setFlowReceiveEnabled(true);
    expect(app.flowReceiveEnabled, isTrue);

    await app.setFlowReceiveEnabled(false);
    expect(app.flowReceiveEnabled, isFalse);
  });

  testWidgets('窄屏与宽屏都不溢出', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    for (final size in const [
      Size(1920, 1080),
      Size(800, 600),
      Size(390, 844),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull, reason: 'size=$size');
    }
    await tester.binding.setSurfaceSize(null);
  });
}
