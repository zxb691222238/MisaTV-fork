import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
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
import 'package:kniephos/ui/immersive/immersive_tokens.dart';
import 'package:kniephos/ui/immersive/immersive_widgets.dart';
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

FocusNode _focusUnder(WidgetTester tester, Finder item) {
  final focus = find.descendant(of: item, matching: find.byType(Focus)).first;
  return tester.widget<Focus>(focus).focusNode!;
}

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

  testWidgets('手机横屏：设置条目不再被头部挤到屏幕外（TV/普通均无溢出）', (tester) async {
    tester.view.physicalSize = const Size(851, 393);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveSettingsPage()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final rows = find.byType(TvSettingRow);
    expect(rows, findsWidgets);
    // 第一条设置必须完整落在可视区内：原来头部（标题 + 四行胶囊）就占满整屏，
    // TV 定义下会触发底部 39px 的 RenderFlex 溢出。
    final first = tester.getRect(rows.first);
    expect(first.top, greaterThanOrEqualTo(0));
    expect(first.bottom, lessThanOrEqualTo(393));
  });

  testWidgets('多尺寸设置页：无溢出、首项可见、遥控器可聚焦并切换分类', (tester) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    for (final size in const [
      Size(851, 393),
      Size(960, 540),
      Size(1280, 720),
      Size(1920, 1080),
      Size(390, 844),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      final app = await _app();
      await tester.pumpWidget(_wrap(app, const ImmersiveSettingsPage()));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull, reason: 'size=$size 不应出现布局溢出');
      final rows = find.byType(TvSettingRow);
      expect(rows, findsWidgets, reason: 'size=$size 应有设置条目');
      final first = tester.getRect(rows.first);
      expect(first.top, greaterThanOrEqualTo(0), reason: 'size=$size 首项顶部可见');
      expect(
        first.bottom,
        lessThanOrEqualTo(size.height),
        reason: 'size=$size 首项底部可见',
      );

      // 前两个分类胶囊无论顶栏滚不滚动都在首屏内：验证遥控器可达、
      // 确定键切换分类，切换后焦点环保持可见。
      Finder pillOf(String title) => find
          .ancestor(
            of: find.text(title),
            matching: find.byType(ImmersiveFocusable),
          )
          .first;
      final firstPill = pillOf('订阅配置');
      final firstNode = _focusUnder(tester, firstPill);
      firstNode.requestFocus();
      await tester.pump();
      expect(firstNode.hasFocus, isTrue, reason: 'size=$size 首个分类胶囊可聚焦');
      final firstPillRect = tester.getRect(firstPill);
      expect(
        firstPillRect.left,
        greaterThanOrEqualTo(0),
        reason: 'size=$size 首个胶囊左侧可见',
      );
      expect(
        firstPillRect.right,
        lessThanOrEqualTo(size.width),
        reason: 'size=$size 首个胶囊右侧可见',
      );

      final pill = pillOf('站点');
      final node = _focusUnder(tester, pill);
      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isTrue, reason: 'size=$size 分类胶囊可聚焦');
      final pillRect = tester.getRect(pill);
      expect(
        pillRect.left,
        greaterThanOrEqualTo(0),
        reason: 'size=$size 胶囊左侧可见',
      );
      expect(
        pillRect.right,
        lessThanOrEqualTo(size.width),
        reason: 'size=$size 胶囊右侧可见',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('可用站点'), findsOneWidget, reason: 'size=$size 应切到站点分类');
      final container = tester.widget<AnimatedContainer>(
        find
            .ancestor(
              of: find.text('站点'),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      final decoration = container.decoration! as BoxDecoration;
      final accent = Theme.of(tester.element(find.text('站点')))
          .colorScheme
          .primary;
      expect(
        decoration.border!.top.color,
        ImmersiveTokens.focusRing(accent),
        reason: 'size=$size 切换分类后焦点环可见',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
