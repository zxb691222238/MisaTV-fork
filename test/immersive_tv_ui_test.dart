import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/app_variant.dart';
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
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/immersive_shell.dart';
import 'package:kniephos/ui/immersive/immersive_widgets.dart';
import 'package:kniephos/ui/tv_detail_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(
  key: 'tv-ui-test',
  name: '测试片库',
  type: 0,
  api: 'https://example.invalid/api.php/provide/vod',
);

const _detail = VodDetail(
  id: 'vod-1',
  name: '焦点驱动的电影详情',
  year: '2026',
  area: '中国大陆',
  type: '剧情',
  des: '用于验证大屏详情布局、历史续播、收藏和遥控器焦点。',
  flags: ['主线', '备用'],
  episodes: {
    '主线': [Episode(name: '第 1 集', url: 'https://example.invalid/1')],
    '备用': [
      Episode(name: '第 1 集', url: 'https://example.invalid/2-1'),
      Episode(name: '第 2 集', url: 'https://example.invalid/2-2'),
    ],
  },
  sourceKey: 'tv-ui-test',
);

class _UiSourceService extends SourceService {
  _UiSourceService(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async => _detail;
}

Future<AppState> _app() async {
  final http = AppHttp();
  final tokens = <String, String>{};
  final source = _UiSourceService(http);
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: tokens,
  );
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

Future<void> _surface(WidgetTester tester, Size size) async {
  // 只调 setSurfaceSize 不会改 MediaQuery（它来自 View 的物理尺寸），
  // 响应式断点取的是 MediaQuery，所以两边都要设。
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

FocusNode _focusUnder(WidgetTester tester, Finder item) {
  final focus = find.descendant(of: item, matching: find.byType(Focus)).first;
  return tester.widget<Focus>(focus).focusNode!;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('继续观看横卡获得焦点后显示播放图标并接受确定键', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ImmersiveWideCard(
              title: '继续观看',
              subtitle: '第 2 集',
              badge: '断点续播',
              progress: 0.42,
              width: 296,
              onTap: () => taps++,
            ),
          ),
        ),
      ),
    );

    final card = find.byType(ImmersiveWideCard);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    final focus = _focusUnder(tester, card);
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    final scale = tester.widget<AnimatedScale>(
      find.descendant(of: card, matching: find.byType(AnimatedScale)).first,
    );
    expect(scale.scale, greaterThan(1));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('Hero 主按钮聚焦时左右键切推荐、确定键执行且不自动轮播', (tester) async {
    final app = await _app();
    var taps = 0;
    await _surface(tester, const Size(1600, 1000));
    await tester.pumpWidget(
      _wrap(
        app,
        Scaffold(
          body: ImmersiveHero(
            height: 620,
            autoRotate: false,
            items: [
              for (var i = 0; i < 3; i++)
                ImmersiveHeroItem(
                  title: '',
                  subtitle: '推荐 ${i + 1}',
                  actionLabel: '动作 $i',
                  onTap: () => taps++,
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final action = find.ancestor(
      of: find.text('动作 0'),
      matching: find.byType(ImmersiveFocusable),
    );
    final focus = _focusUnder(tester, action);
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(FocusManager.instance.primaryFocus, same(focus));
    expect(
      tester.widget<ImmersiveFocusable>(action.first).onHorizontalStep,
      isNotNull,
    );

    final pageView = find.byType(PageView);
    final controller = tester.widget<PageView>(pageView).controller!;
    expect(controller.page, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.page, closeTo(1, 0.01));
    final nextFocus = _focusUnder(
      tester,
      find.ancestor(
        of: find.text('动作 1'),
        matching: find.byType(ImmersiveFocusable),
      ),
    );
    expect(nextFocus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.page, closeTo(0, 0.01));
    expect(focus.hasFocus, isTrue);

    await tester.pump(const Duration(seconds: 9));
    expect(controller.page, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('沉浸导航支持方向键和确定键，左侧栏按焦点展开、空闲收起', (tester) async {
    final app = await _app();
    await _surface(tester, const Size(1920, 1080));
    await tester.pumpWidget(_wrap(app, const ImmersiveShell()));
    await tester.pump();

    expect(FocusManager.instance.primaryFocus?.debugLabel, 'immersive-tab-0');
    // 左侧栏是竖排：上下键在导航项之间移动。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'immersive-tab-1');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.text('输入片名，跨源检索后可进入沉浸式详情页'), findsOneWidget);

    // 焦点离开导航栏后收起成图标栏；导航始终在屏，不会像旧顶栏那样滑出去。
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final rail = find.byKey(const Key('immersive-rail'));
    expect(rail, findsOneWidget);
    expect(tester.getSize(rail).width, closeTo(76, 0.5));
    if (kMisaTv) {
      expect(find.byTooltip('退出沉浸观影'), findsNothing);
    } else {
      expect(find.byTooltip('退出沉浸观影'), findsOneWidget);
    }

    // 焦点回到导航栏（鼠标点按同样带焦点）后重新展开。
    await tester.tap(find.byIcon(Icons.home_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getSize(rail).width, closeTo(232, 0.5));

    // 矮屏 / 窄屏回落到顶部紧凑栏，不能出现布局溢出。
    await _surface(tester, const Size(960, 540));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('immersive-rail')), findsNothing);
    await _surface(tester, const Size(390, 844));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV 详情恢复历史线路与集数，主按钮自动聚焦且收藏可用', (tester) async {
    final support = Directory.systemTemp.createTempSync('kniephos-tv-ui-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => support.path);
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      await support.delete(recursive: true);
    });

    final app = await _app();
    await tester.runAsync(() async {
      await app.importFromJson(
        jsonEncode({
          'sites': [_site.toJson()],
        }),
      );
      await app.recordHistory(
        detail: _detail,
        site: _site,
        flag: '备用',
        episodeName: '第 2 集',
        episodeIndex: 1,
        url: 'https://example.invalid/2-2',
        rawUrl: 'https://example.invalid/2-2',
        positionMs: 32000,
        durationMs: 120000,
      );
    });
    await _surface(tester, const Size(1920, 1080));
    await tester.pumpWidget(
      _wrap(
        app,
        const TvDetailPage(
          item: VodItem(
            id: 'vod-1',
            name: '焦点驱动的电影详情',
            sourceKey: 'tv-ui-test',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('焦点驱动的电影详情'), findsWidgets);
    expect(find.text('播放线路'), findsOneWidget);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('第 2 集'), findsOneWidget);
    expect(find.text('继续播放'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-detail-play');

    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('已收藏'), findsOneWidget);
    expect(app.isFavorite('tv-ui-test', 'vod-1'), isTrue);

    // 电视横屏和手机窄屏都不能出现布局溢出。
    await _surface(tester, const Size(960, 540));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _surface(tester, const Size(390, 844));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 详情页背景现在走横图补图服务：测试环境拿不到网络，会留下超时定时器，
    // 把时间推过去让它们跑完，否则 teardown 会报「Timer is still pending」。
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  });
}
