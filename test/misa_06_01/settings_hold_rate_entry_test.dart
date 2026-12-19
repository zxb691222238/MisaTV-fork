// MISA-06-01 V2：普通设置与沉浸设置都提供「长按快进倍率」，默认 1.5×，
// 选择后写入 AppState 与本地存储；坏值安全回退。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/immersive_settings_page.dart';
import 'package:kniephos/ui/pages/settings_page.dart';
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

  test('默认 1.5×，坏值回退 1.5×，关闭档为 0', () {
    expect(const PlayerSettings().holdToSpeedRate, 1.5);
    expect(PlayerSettings.fromJson(const {}).holdToSpeedRate, 1.5);
    expect(
      PlayerSettings.fromJson(const {'holdToSpeedRate': 'bad'}).holdToSpeedRate,
      1.5,
    );
    expect(
      PlayerSettings.fromJson(const {'holdToSpeedRate': 0}).holdToSpeedRate,
      0,
    );
    expect(
      PlayerSettings.fromJson(const {'holdToSpeedRate': 99}).holdToSpeedRate,
      1.5,
    );
    expect(kHoldToSpeedRateChoices, [0, 1.25, 1.5, 1.75, 2, 2.5, 3]);
    expect(normalizeHoldToSpeedRate(2.5), 2.5);
    // 不在档位表里的值（含负数）回退默认，避免界面出现内核不支持的倍率。
    expect(normalizeHoldToSpeedRate(-1), 1.5);
    expect(holdToSpeedRateLabel(0), '关闭');
    expect(holdToSpeedRateLabel(1.5), '1.5×');
  });

  testWidgets('沉浸设置：播放行为可选长按倍率，立即保存并在新存储实例读回', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    // 高度放大到能一次构建整组条目，避免懒加载导致目标行不在树上。
    tester.view.physicalSize = const Size(1280, 1800);
    addTearDown(tester.view.reset);
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveSettingsPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('播放行为'));
    await tester.pumpAndSettle();
    expect(find.text('长按快进倍率'), findsOneWidget);
    expect(find.textContaining('松开恢复原倍速'), findsOneWidget);
    expect(find.text('1.5×'), findsOneWidget);

    await tester.tap(find.text('长按快进倍率'));
    await tester.pumpAndSettle();
    expect(find.text('长按快进倍率'), findsNWidgets(2));
    await tester.tap(find.text('2×').last);
    await tester.pumpAndSettle();
    expect(app.playerSettings.holdToSpeedRate, 2.0);
    expect(find.text('2×'), findsOneWidget);

    // 重启后仍保留：同一份 SharedPreferences 用新的存储实例读取。
    final reopened = await LocalStore.create();
    expect(reopened.loadPlayerSettings().holdToSpeedRate, 2.0);
  });

  testWidgets('普通设置：播放行为下拉可选 2.5× 并写回', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const SettingsPage()));
    await tester.pumpAndSettle();
    // 播放项在「播放与外观」分页，先切页再滚动。
    await tester.tap(find.text('播放与外观'));
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable).first;
    final section = find.text('播放行为');
    await tester.scrollUntilVisible(section, 320, scrollable: scrollable);
    await tester.tap(section);
    await tester.pumpAndSettle();
    final entry = find.text('长按快进倍率');
    await tester.scrollUntilVisible(entry, 320, scrollable: scrollable);
    expect(entry, findsOneWidget);
    expect(find.textContaining('松开恢复原倍速'), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<double>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2.5×').last);
    await tester.pumpAndSettle();
    expect(app.playerSettings.holdToSpeedRate, 2.5);
    expect(app.store.loadPlayerSettings().holdToSpeedRate, 2.5);
  });
}
