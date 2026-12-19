// MISA-04-01 A 侧 C 接入回归：
// 1) C 的限制规则接到主工程内容门禁：受限档案未知分级一律不可见；
// 2) 家庭档案页由真实 ViewerMemberRuntime 驱动，儿童档案禁用管理与导入；
// 3) 未设家长密码时不能离开儿童档案，也不能新建成人档案；
// 4) 已设密码：切回成人必须验证，取消保持儿童；新建成人经验证后真实落库。
import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    as flutter_l10n
    show GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/content_filter.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/family_profiles_page.dart';
import 'package:kniephos/ui/immersive/immersive_favorites_page.dart';
import 'package:kniephos/ui/immersive/immersive_history_page.dart';
import 'package:kniephos/ui/immersive/immersive_library_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _childId = ViewerId('viewer-child');

const _vod = VodItem(
  id: 'X',
  name: '合成剧',
  sourceKey: 'siteA',
  sourceName: '甲源',
);

Future<AppState> _app({String? password}) async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(),
    PySpiderService(),
    JarSpiderService(http: http),
  );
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
  if (password != null) {
    await app.setContentFilter(
      ContentFilterSettings(
        enabled: true,
        keywords: const ['屏蔽词'],
        passwordHash: hashContentFilterPassword(password),
      ),
    );
  }
  return app;
}

Future<ViewerMemberRecord> _addChild(AppState app) async {
  final child = await app.createViewerMember(
    id: _childId.value,
    displayName: '小童',
    kind: ViewerKind.child,
    maxRating: 10,
    allowSearch: false,
    allowDownloads: false,
  );
  expect(child, isNotNull);
  return child!;
}

Widget _wrap(AppState app) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    // C 模块使用 Flutter material，主工程使用 material_ui：
    // 两者各自要求自己的 MaterialLocalizations，测试按生产 app.dart 补齐。
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      flutter_l10n.GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: const FamilyProfilesPage(),
  ),
);

/// 沉浸页面需要完整的高度与同一套本地化。
Widget _wrapHome(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      flutter_l10n.GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(body: home),
  ),
);

/// 请求会先进入 busy（进度圈持续动画），等对话框的流程不能 pumpAndSettle。
Future<void> _pumpDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

/// 主工程按钮来自 material_ui，flutter_test 同时导出 Flutter 同名类型；
/// 用动态读取避免跨包同名类型转换失败。
dynamic _button(WidgetTester tester, Key key) =>
    tester.widget(find.byKey(key)) as dynamic;

Finder _dialogField() => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(TextField),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('受限儿童档案：未知分级一律不可见，切回成人恢复完整判定', () async {
    final app = await _app();
    expect(app.familyRestrictedActive, isFalse);
    expect(app.familyAllowsVod(_vod, surface: 'search'), isTrue);

    await _addChild(app);
    expect(await app.switchViewerMember(_childId), isTrue);
    expect(app.familyRestrictedActive, isTrue);
    for (final surface in const [
      'search',
      'recommend',
      'history',
      'favorite',
      'follow',
      'download',
      'reminder',
      'push',
    ]) {
      expect(
        app.familyAllowsVod(_vod, surface: surface),
        isFalse,
        reason: '受限档案下 $surface 不应可见未知分级内容',
      );
    }
    expect(
      app.familyAllowsFavorite(
        const FavoriteItem(
          key: 'siteA|X',
          name: '合成剧',
          createdAt: 1,
          updatedAt: 1,
          vodId: 'X',
        ),
      ),
      isFalse,
    );
    expect(
      app.familyAllowsHistory(
        const HistoryItem(
          key: 'siteA|X',
          name: '合成剧',
          updatedAt: 1,
          vodId: 'X',
        ),
      ),
      isFalse,
    );

    final adultId = app.viewerMembers.firstWhere((m) => m.isDefault).id;
    expect(await app.switchViewerMember(adultId), isTrue);
    expect(app.familyRestrictedActive, isFalse);
    expect(app.familyAllowsVod(_vod, surface: 'search'), isTrue);
  });

  testWidgets('儿童档案：禁用创建/编辑/导入，无密码不能离开儿童档案', (tester) async {
    final app = await _app();
    final adultId = app.activeViewerId.value;
    await _addChild(app);
    await app.switchViewerMember(_childId);

    await tester.pumpWidget(_wrap(app));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-profiles-panel')), findsOneWidget);
    expect(find.byKey(Key('family-member-$adultId')), findsOneWidget);
    expect(find.byKey(Key('family-member-${_childId.value}')), findsOneWidget);
    expect(
      find.byKey(const Key('family-panel-password-warning')),
      findsOneWidget,
    );
    expect(_button(tester, const Key('family-create')).onPressed, isNull);
    expect(_button(tester, const Key('family-import')).onPressed, isNull);
    expect(_button(tester, const Key('family-export')).onPressed, isNotNull);
    expect(
      find.byKey(Key('family-edit-${_childId.value}')),
      findsNothing,
      reason: '儿童档案不能编辑自身限制',
    );

    await tester.ensureVisible(find.byKey(Key('family-member-$adultId')));
    await tester.tap(find.byKey(Key('family-member-$adultId')));
    await _pumpDialog(tester);
    expect(find.byKey(const Key('family-password-explain-ok')), findsOneWidget);
    await tester.tap(find.byKey(const Key('family-password-explain-ok')));
    await tester.pumpAndSettle();
    expect(app.activeViewerId, _childId);
    expect(app.familyRestrictedActive, isTrue);
  });

  testWidgets('已设家长密码：切回成人验证通过才切换，取消保持儿童', (tester) async {
    final app = await _app(password: '2468');
    final adultId = app.activeViewerId.value;
    await _addChild(app);
    await app.switchViewerMember(_childId);

    await tester.pumpWidget(_wrap(app));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('family-panel-password-warning')),
      findsNothing,
    );

    await tester.ensureVisible(find.byKey(Key('family-member-$adultId')));
    await tester.tap(find.byKey(Key('family-member-$adultId')));
    await _pumpDialog(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(app.activeViewerId, _childId);

    await tester.tap(find.byKey(Key('family-member-$adultId')));
    await _pumpDialog(tester);
    await tester.enterText(_dialogField(), '0000');
    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await _pumpDialog(tester);
    expect(find.text('密码不正确'), findsOneWidget);
    expect(app.activeViewerId, _childId);

    await tester.enterText(_dialogField(), '2468');
    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await tester.pumpAndSettle();
    expect(app.activeViewerId.value, adultId);
    expect(app.familyRestrictedActive, isFalse);
  });

  testWidgets('未设密码：新建成人档案被拒绝且不落库', (tester) async {
    final app = await _app();
    final before = app.viewerMembers.length;

    await tester.pumpWidget(_wrap(app));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('family-editor-name')), '爸爸');
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await _pumpDialog(tester);

    expect(find.byKey(const Key('family-password-explain-ok')), findsOneWidget);
    await tester.tap(find.byKey(const Key('family-password-explain-ok')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-editor-error')), findsOneWidget);
    await tester.tap(find.byKey(const Key('family-editor-cancel')));
    await tester.pumpAndSettle();
    expect(app.viewerMembers.length, before);
  });

  testWidgets('已设密码：新建成人档案经家长验证后真实写入成员表', (tester) async {
    final app = await _app(password: '2468');
    final before = app.viewerMembers.length;

    await tester.pumpWidget(_wrap(app));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('family-editor-name')), '爸爸');
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await _pumpDialog(tester);

    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.enterText(_dialogField(), '2468');
    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await tester.pumpAndSettle();

    expect(app.viewerMembers.length, before + 1);
    expect(
      app.viewerMembers.any((m) => m.displayName == '爸爸'),
      isTrue,
      reason: '验证通过后应真实创建成员',
    );
    expect(find.textContaining('已保存新档案'), findsOneWidget);
  });

  testWidgets('沉浸收藏/历史/分页计数与普通页面共用权限过滤', (tester) async {
    final app = await _app();
    final adultId = app.activeViewerId.value;
    await _addChild(app);

    const favorite = FavoriteItem(
      key: 'siteA|X',
      name: '合成剧',
      createdAt: 1,
      updatedAt: 1,
      vodId: 'X',
    );
    const history = HistoryItem(
      key: 'siteA|X',
      name: '合成剧',
      updatedAt: 1,
      vodId: 'X',
    );

    // 成人档案：收藏与历史正常可见。
    app.favorites = [favorite];
    app.history = [history];
    await tester.pumpWidget(_wrapHome(app, const ImmersiveFavoritesPage()));
    await tester.pumpAndSettle();
    expect(find.text('合成剧'), findsOneWidget);

    // 儿童档案：同一份数据先过滤再渲染，空状态与计数都不泄露。
    expect(await app.switchViewerMember(_childId), isTrue);
    app.favorites = [favorite];
    app.history = [history];
    await tester.pumpWidget(_wrapHome(app, const ImmersiveFavoritesPage()));
    await tester.pumpAndSettle();
    expect(find.text('合成剧'), findsNothing);
    expect(find.text('还没有收藏'), findsOneWidget);

    await tester.pumpWidget(_wrapHome(app, const ImmersiveHistoryPage()));
    await tester.pumpAndSettle();
    expect(find.text('合成剧'), findsNothing);
    expect(find.text('还没有观看记录'), findsOneWidget);

    await tester.pumpWidget(_wrapHome(app, const ImmersiveLibraryPage()));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('immersive-library-count-favorites')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('immersive-library-count-history')),
      findsNothing,
    );
    expect(find.text('还没有观看记录'), findsOneWidget);

    // 切回成人：计数恢复可见。
    expect(await app.switchViewerMember(ViewerId(adultId)), isTrue);
    app.favorites = [favorite];
    app.history = [history];
    await tester.pumpWidget(_wrapHome(app, const ImmersiveLibraryPage()));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('immersive-library-count-favorites')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('immersive-library-count-history')),
      findsOneWidget,
    );
    // 让海报补图定时器在测试结束前完成，避免 pending timer 断言。
    await tester.pump(const Duration(milliseconds: 500));
  });
}
