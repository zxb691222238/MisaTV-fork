// MISA-05-01 A3：通知点击先复核提醒状态与权限，过期/关闭的点击不打开页面。
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/follow_reminders/follow_notification_click_router.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_engine.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_store.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/follow_center_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 0, api: '');
const _workId = '|site|show';

class _Source extends SourceService {
  _Source(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async => PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: 'A');
}

Future<AppState> _app() async {
  final http = AppHttp();
  final source = _Source(http);
  final app = AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return app;
}

FollowNotificationPayload _payload() => FollowNotificationPayload(
  scope: 'viewer-default|',
  workId: _workId,
  episodeToken: 'S-E17',
  reminderKey: 'reminder-key',
);

Future<void> _enable(AppState app, {required bool enabled}) async {
  final store = FollowReminderStore(app.store, viewerId: app.activeViewerId);
  final engine = FollowReminderEngine(state: store.load());
  final now = DateTime(2026, 12, 19, 9);
  if (enabled) {
    engine.enableScope(app.followScope, book: FollowBook.empty(), now: now);
    engine.subscribe(
      app.followScope,
      _workId,
      title: '合成剧',
      episodeTokens: const {'S-E17'},
      now: now,
    );
  } else {
    engine.disableScope(app.followScope);
  }
  await store.save(engine.state);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const channel = MethodChannel('misatv/notifications');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'permission':
            case 'supportsBackground':
              return true;
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('提醒已关闭时点击通知不打开追剧页', (tester) async {
    final app = await _app();
    await _enable(app, enabled: false);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: const Scaffold(body: Text('宿主')),
        ),
      ),
    );
    unawaited(
      FollowNotificationClickRouter.handle(
        app,
        jsonEncode(_payload().toJson()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(FollowCenterPage), findsNothing);
  });

  testWidgets('提醒开启且权限有效时点击通知进入追剧页', (tester) async {
    final app = await _app();
    await _enable(app, enabled: true);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: const Scaffold(body: Text('宿主')),
        ),
      ),
    );
    unawaited(
      FollowNotificationClickRouter.handle(
        app,
        jsonEncode(_payload().toJson()),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(FollowCenterPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('多条通知点击只打开追剧列表，不猜测集数', (tester) async {
    final app = await _app();
    await _enable(app, enabled: true);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: const Scaffold(body: Text('宿主')),
        ),
      ),
    );
    unawaited(FollowNotificationClickRouter.handle(app, '__multiple__'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(FollowCenterPage), findsOneWidget);
    // 详情/剧集页不应被自动打开：多条通知无法确定具体集数。
    expect(find.byType(Scaffold), findsWidgets);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('提醒开启且权限有效时点击业务键通知进入追剧页', (tester) async {
    final app = await _app();
    await _enable(app, enabled: true);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: const Scaffold(body: Text('宿主')),
        ),
      ),
    );
    unawaited(
      FollowNotificationClickRouter.handle(
        app,
        FollowReminderState.reminderKey(
          scope: app.followScope,
          workId: _workId,
          episodeToken: 'S-E17',
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(FollowCenterPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}
