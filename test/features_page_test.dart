import 'package:material_ui/material_ui.dart';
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
import 'package:kniephos/ui/widgets/drive_share_push.dart';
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
  test('推送区分签名直链、网盘分享、网页和无效输入', () {
    const signed = 'https://cdn.example.org/stream?token=a%2Bb&part=2';
    expect(directPushUrl('  $signed '), signed);
    expect(directPushUrl('http://example.org/电影.m3u8'), isNotNull);
    for (final value in [
      'file:///tmp/a.mp4',
      'https://',
      'https://a:b@example.org/v',
      'https://pan.quark.cn/s/abcdef',
      'https://v.qq.com/x/cover/id.html',
      '随便一段文字',
    ]) {
      expect(directPushUrl(value), isNull, reason: value);
    }
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// 点开某张卡片的标题栏（功能区默认折叠）。
  Future<void> expandCard(WidgetTester tester, String cardTitle) async {
    final title = find.text(cardTitle);
    await tester.scrollUntilVisible(
      title,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(title);
    await tester.pumpAndSettle();
  }

  /// 展开某张卡片再按标题定位它里面的开关。
  ///
  /// 功能页有 3 张卡片、上千像素高，视口外的卡片根本不在树的可命中区域，
  /// 必须先 scrollUntilVisible；按 index 取 first 也会随卡片顺序变化而
  /// 静默指错控件（加卡片时正是这样失效的）。
  Future<SwitchListTile> switchInCard(
    WidgetTester tester,
    String cardTitle,
  ) async {
    await expandCard(tester, cardTitle);
    final card = find
        .ancestor(of: find.text(cardTitle), matching: find.byType(GlassPanel))
        .first;
    return tester.widget<SwitchListTile>(
      find.descendant(of: card, matching: find.byType(SwitchListTile)),
    );
  }

  testWidgets('卡片默认折叠，点标题栏才展开', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    // 折叠时内容不在树里，只留标题与状态摘要。
    expect(find.text('一起看'), findsOneWidget);
    expect(find.text('创建房间'), findsNothing);
    expect(find.text('允许其他设备推送到本机'), findsNothing);

    await expandCard(tester, '一起看');
    expect(find.text('创建房间'), findsOneWidget);
    expect(find.text('加入房间'), findsOneWidget);
  });

  testWidgets('推送入口：默认折叠，展开后可打开输入弹窗', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    expect(find.text('推送'), findsOneWidget);
    // 没绑定任何网盘账号时，卡片右侧直接说明。
    expect(find.text('未绑定账号'), findsOneWidget);

    await expandCard(tester, '推送');
    expect(find.text('推送播放'), findsOneWidget);

    await tester.tap(find.text('推送播放'));
    await tester.pumpAndSettle();
    expect(find.text('视频直链或网盘分享链接'), findsOneWidget);
    expect(find.text('粘贴并播放'), findsOneWidget);
    // 弹窗里逐家标出绑定状态，并说明绑定入口。
    expect(find.text('夸克 未绑定'), findsOneWidget);
    expect(find.text('UC 未绑定'), findsOneWidget);
    expect(find.text('百度 未绑定'), findsOneWidget);
    expect(find.textContaining('还没有绑定任何网盘账号'), findsOneWidget);
  });

  testWidgets('推送弹窗：已绑定的网盘标为已绑定', (tester) async {
    final app = await _app();
    app.driveTokens['quark'] = '__puus=test';
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    // 卡片右侧摘要同步反映绑定情况。
    expect(find.text('已绑定 夸克'), findsOneWidget);

    await expandCard(tester, '推送');
    await tester.tap(find.text('推送播放'));
    await tester.pumpAndSettle();
    expect(find.text('夸克 已绑定'), findsOneWidget);
    expect(find.text('UC 未绑定'), findsOneWidget);
    expect(find.textContaining('未绑定的网盘分享会被拒绝'), findsOneWidget);
  });

  testWidgets('功能页承载接收流转与内容过滤，默认状态正确', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    expect(find.text('功能'), findsOneWidget);
    // 三张卡片的标题都在（折叠态也显示）。
    expect(find.text('一起看'), findsOneWidget);
    expect(find.text('接收设备流转'), findsOneWidget);
    expect(find.text('内容过滤'), findsOneWidget);

    // 接收设备流转：默认不开启，避免应用一启动就在局域网里可见。
    expect((await switchInCard(tester, '接收设备流转')).value, isFalse);
    expect(find.text('允许其他设备推送到本机'), findsOneWidget);

    // 内容过滤：默认关闭。
    expect((await switchInCard(tester, '内容过滤')).value, isFalse);
    expect(find.text('屏蔽 R18 / 成人内容'), findsOneWidget);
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

  testWidgets('Windows 功能页可开关预加载下一集', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    final tile = await switchInCard(tester, '预加载下一集');
    expect(tile.value, isFalse);
    final label = find.text('提前缓存下一集首个分片');
    await tester.ensureVisible(label);
    await tester.pumpAndSettle();
    for (final enabled in [true, false]) {
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(app.playerSettings.preloadNext, enabled);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('网盘免登录直链：默认关闭，开启后开关同步', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const FeaturesPage()));
    await tester.pump();

    expect(find.text('网盘免登录直链'), findsOneWidget);
    await expandCard(tester, '网盘免登录直链');
    final card = find
        .ancestor(of: find.text('网盘免登录直链'), matching: find.byType(GlassPanel))
        .first;
    SwitchListTile tile() => tester.widget<SwitchListTile>(
      find.descendant(of: card, matching: find.byType(SwitchListTile)),
    );

    // 默认关闭：游客接口无保障，必须由用户显式开启。
    expect(tile().value, isFalse);

    await app.setPlayerSettings(
      app.playerSettings.copyWith(driveGuestLinks: true),
    );
    await tester.pumpAndSettle();
    expect(tile().value, isTrue);
    expect(find.text('已开启'), findsWidgets);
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
