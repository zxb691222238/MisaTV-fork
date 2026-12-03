import 'package:flutter/material.dart';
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
import 'package:kniephos/ui/immersive/immersive_library_page.dart';
import 'package:kniephos/ui/widgets/library_tabs.dart';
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
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('两个分页的顺序与标签固定：历史在前、收藏在后', () {
    // 顺序决定 IndexedStack 下标与遥控器 Tab 顺序，两套外壳都依赖它。
    expect(LibraryTab.values, [LibraryTab.history, LibraryTab.favorites]);
    expect(LibraryTab.history.label, '历史');
    expect(LibraryTab.favorites.label, '收藏');
  });

  testWidgets('默认停在历史分页，空态给出提示', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveLibraryPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('追片'), findsOneWidget);
    // 历史为空时的空态文案，说明默认分页就是历史。
    expect(find.text('还没有观看记录'), findsOneWidget);
    // 默认焦点落在历史分页的胶囊上，遥控器可以直接左右切换。
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'immersive-library-tab-0',
    );
  });

  testWidgets('确定键切到收藏分页后焦点跟随', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveLibraryPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'immersive-library-tab-1',
    );
    // 收藏分页的空态文案出现，历史分页被 IndexedStack 保留但不显示。
    expect(find.text('还没有收藏'), findsOneWidget);
  });

  testWidgets('窄屏与横屏矮屏都不溢出', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveLibraryPage()));
    await tester.pump();

    for (final size in const [
      Size(1920, 1080),
      Size(960, 540),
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
