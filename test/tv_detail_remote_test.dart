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
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/tv_detail_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(
  key: 'tv-detail-remote',
  name: '测试片库',
  type: 0,
  api: 'https://example.invalid/api.php/provide/vod',
);

/// 主线 20 集（走横向货架），备用 2 集（走网格）。
final _detail = VodDetail(
  id: 'vod-1',
  name: '长剧集测试',
  year: '2026',
  area: '中国大陆',
  type: '剧情',
  des: '用于验证集数横向货架与菜单键切线路。',
  flags: const ['主线', '备用'],
  episodes: {
    '主线': [
      for (var i = 1; i <= 20; i++)
        Episode(name: '第 $i 集', url: 'https://example.invalid/a-$i'),
    ],
    '备用': [
      Episode(name: '备用 1', url: 'https://example.invalid/b-1'),
      Episode(name: '备用 2', url: 'https://example.invalid/b-2'),
    ],
  },
  sourceKey: 'tv-detail-remote',
);

class _LongSeriesSourceService extends SourceService {
  _LongSeriesSourceService(AppHttp http)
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
  final source = _LongSeriesSourceService(http);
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
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

Future<void> _surface(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Finder _horizontalList() => find.byWidgetPredicate(
  (widget) => widget is ListView && widget.scrollDirection == Axis.horizontal,
);

Finder _grid() => find.byType(GridView);

/// 详情页背景走横图补图服务：测试环境没有网络，会留下超时定时器。
Future<void> _flushTimers(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpDetail(WidgetTester tester) async {
    final support = Directory.systemTemp.createTempSync('kniephos-tv-remote-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => support.path);
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      await support.delete(recursive: true);
    });

    final app = await _app();
    // 详情页要按 sourceKey 找站点，必须先导入带该站点的订阅。
    await tester.runAsync(() async {
      await app.importFromJson(
        jsonEncode({
          'sites': [_site.toJson()],
        }),
      );
    });
    await _surface(tester, const Size(1920, 1080));
    await tester.pumpWidget(
      _wrap(
        app,
        const TvDetailPage(
          item: VodItem(
            id: 'vod-1',
            name: '长剧集测试',
            sourceKey: 'tv-detail-remote',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('集数超过 12 集时选集改成横向货架', (tester) async {
    await pumpDetail(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('20 集'), findsOneWidget);
    expect(_horizontalList(), findsOneWidget);
    expect(_grid(), findsNothing);
    // 货架首屏可见第一集；懒加载下后面的集不要求同时存在。
    expect(find.text('第 1 集'), findsOneWidget);

    await _flushTimers(tester);
  });

  testWidgets('货架左右键逐集移动，焦点不出货架，到两端停住', (tester) async {
    await pumpDetail(tester);

    final tile0 = find.byWidgetPredicate(
      (w) => w is Focus && w.focusNode?.debugLabel == 'tv-episode-0',
    );
    expect(tile0, findsOneWidget);
    tester.widget<Focus>(tile0).focusNode!.requestFocus();
    await tester.pump();

    String? label() => FocusManager.instance.primaryFocus?.debugLabel;

    // 右键一次只走一集；即使目标卡片还没构建（懒加载）也要走到。
    for (var i = 1; i <= 19; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(label(), 'tv-episode-$i');
    }
    // 到最后一集后停住，焦点不能跳出货架。
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(label(), 'tv-episode-19');
    }
    // 聚焦卡片必须滚进视口，不能停在看不见的地方。
    final shelf = _horizontalList();
    final shelfRect = tester.getRect(shelf.first);
    final focusedBox =
        FocusManager.instance.primaryFocus!.context!.findRenderObject()!
            as RenderBox;
    expect(shelfRect.contains(focusedBox.localToGlobal(Offset.zero)), isTrue);

    // 左键一路回到第一集，同样停在货架里。
    for (var i = 18; i >= 0; i--) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(label(), 'tv-episode-$i');
    }
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(label(), 'tv-episode-0');
    }

    await _flushTimers(tester);
  });

  testWidgets('上下键仍能离开货架', (tester) async {
    await pumpDetail(tester);

    final tile0 = find.byWidgetPredicate(
      (w) => w is Focus && w.focusNode?.debugLabel == 'tv-episode-0',
    );
    tester.widget<Focus>(tile0).focusNode!.requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-episode-0');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot(startsWith('tv-episode-')),
    );

    await _flushTimers(tester);
  });

  testWidgets('菜单键呼出线路选择器并切换到备用线路', (tester) async {
    await pumpDetail(tester);

    expect(find.text('切换播放线路'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    expect(find.text('切换播放线路'), findsOneWidget);

    // 焦点落在当前线路（主线），下移一项选中备用。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.text('切换播放线路'), findsNothing);
    // 备用线路只有 2 集：回到网格，横向货架消失。
    expect(find.text('2 集'), findsOneWidget);
    expect(find.text('备用 2'), findsOneWidget);
    expect(_horizontalList(), findsNothing);
    expect(_grid(), findsOneWidget);

    await _flushTimers(tester);
  });

  testWidgets('返回键先关闭线路选择器而不退出详情页', (tester) async {
    await pumpDetail(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    expect(find.text('切换播放线路'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('切换播放线路'), findsNothing);
    // 详情页还在，线路没变。
    expect(find.text('20 集'), findsOneWidget);

    await _flushTimers(tester);
  });
}
