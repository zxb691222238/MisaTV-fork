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
import 'package:kniephos/ui/immersive/immersive_features_page.dart';
import 'package:kniephos/ui/immersive/immersive_settings_page.dart';
import 'package:kniephos/ui/immersive/immersive_settings_widgets.dart';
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

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    home: Scaffold(body: home),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('大屏设置页：分类胶囊可切换，条目用 TvSettingRow 渲染', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveSettingsPage()));
    await tester.pumpAndSettle();

    expect(find.text('设置'), findsOneWidget);
    // 分类胶囊都在。
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('关于'), findsOneWidget);
    // 当前分类的条目是 TvSettingRow，不是桌面那套 DropdownButton。
    expect(find.byType(TvSettingRow), findsWidgets);
    expect(find.byType(DropdownButton<int>), findsNothing);

    // 切到「关于」：条目换成版本信息。
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本'), findsOneWidget);
  });

  testWidgets('大屏功能页：默认只展开一个分类，胶囊可切换', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveFeaturesPage()));
    await tester.pumpAndSettle();

    expect(find.text('功能'), findsOneWidget);
    // 五个分类都以胶囊形式常驻，但只有当前分类的条目在树里。
    for (final title in ['一起看', '推送', '接收设备流转', '内容过滤', '隐私与性能']) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.byType(TvSettingRow), findsWidgets);

    await tester.tap(find.text('接收设备流转'));
    await tester.pumpAndSettle();
    expect(find.text('允许其他设备推送到本机'), findsOneWidget);
  });

  testWidgets('手机横屏：设置条目不再被头部挤到屏幕外', (tester) async {
    tester.view.physicalSize = const Size(851, 393);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveSettingsPage()));
    await tester.pumpAndSettle();

    final rows = find.byType(TvSettingRow);
    expect(rows, findsWidgets);
    // 第一条设置必须完整落在可视区内：原来头部（标题 + 四行胶囊）就占满整屏。
    final first = tester.getRect(rows.first);
    expect(first.top, greaterThanOrEqualTo(0));
    expect(first.bottom, lessThanOrEqualTo(393));
  });
}
