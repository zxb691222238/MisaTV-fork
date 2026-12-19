// MISA-06-01 T1/T2/T4/T5：电视宿主 + B 真实服务 + C 面板。
//
// 真实回环 HTTP 模拟手机：扫码申请 → 电视本机允许 → 手机动作进入当前
// 播放器目标；未确认、结束后的旧令牌、手机确认穿透都被拒绝。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/playback/tv_assist_action_router.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/tv_assist_host/tv_assist_session_host.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/tv_assist_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(key: 'site', name: '测试源', type: 1, api: '');

class _Source extends SourceService {
  _Source(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
}

class _Target implements TvAssistActionTarget {
  final List<TvAssistActionCommand> received = <TvAssistActionCommand>[];

  @override
  bool canHandle(TvAssistAction action) => true;

  @override
  Future<TvAssistActionOutcome> handle(TvAssistActionCommand command) async {
    received.add(command);
    return TvAssistActionOutcome.done(message: '已执行');
  }
}

Future<AppState> _app() async {
  final http = AppHttp();
  final source = _Source(http);
  final store = await LocalStore.create();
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
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return app;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 40,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
  if (!condition()) {
    throw StateError('等待界面状态超时');
  }
}

/// 真实 HTTP 与测试假时钟并存：请求在真实异步区发出，同时持续 pump
/// 让电视服务端（注册在测试区）继续处理请求，避免两端互相等待。
Future<T> _runHttp<T>(WidgetTester tester, Future<T> Function() action) async {
  T? result;
  Object? failure;
  var done = false;
  await tester.runAsync(() async {
    action().then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object error, StackTrace _) {
        failure = error;
        done = true;
      },
    );
  });
  for (var i = 0; i < 300 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  if (!done) throw StateError('HTTP 等待超时');
  if (failure != null) throw failure!;
  return result as T;
}

Future<Map<String, dynamic>> _post(
  int port,
  String path,
  Map<String, dynamic> body, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    request.headers.contentType = ContentType.json;
    headers.forEach(request.headers.set);
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    final decoded = jsonDecode(text);
    if (decoded is! Map) throw StateError('响应不是 JSON 对象');
    return Map<String, dynamic>.from(decoded);
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const windowChannel = MethodChannel('window_manager');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          switch (call.method) {
            case 'isMaximized':
            case 'isFullScreen':
            case 'isPreventClose':
              return false;
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
  });

  testWidgets('扫码申请、电视允许、遥控动作与结束后失效', (tester) async {
    final previousOverride = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousOverride);
    TvAssistActionRouter.clearForTest();
    TvAssistLocalConfirmGuard.resetForTest();
    final target = _Target();
    TvAssistActionRouter.register(target);
    addTearDown(TvAssistActionRouter.clearForTest);

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);
    // 取一个当前空闲端口，停止后必须能重新绑定同一端口。
    // 真实 socket 必须在 runAsync 中执行，否则会被测试假时钟挂起。
    final port = (await tester.runAsync(() async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final value = probe.port;
      await probe.close();
      return value;
    }))!;

    final app = await _app();
    addTearDown(TvAssistSessionHost.instance.debugResetForTest);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: TvAssistHostPage(
            bindAddress: InternetAddress.loopbackIPv4,
            port: port,
          ),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.byType(QrImageView).evaluate().isNotEmpty,
    );
    expect(find.text('手机协助'), findsWidgets);
    expect(find.text('等待扫码'), findsOneWidget);
    // 手机页手输入口使用电视显示的短码；二维码内容不进入日志/断言输出。
    final shortCode = tester
        .widget<Text>(find.byKey(const Key('tv-assist-short-code')))
        .data!;
    expect(shortCode, hasLength(6));
    const sessionId = '';
    final pairingText = tester
        .widget<Text>(find.byKey(const Key('tv-assist-pairing-url')))
        .data;
    expect(pairingText, contains(':$port'));

    // 未确认前动作被拒绝。
    final early = await _runHttp(
      tester,
      () => _post(
        port,
        '/assist/action',
        {
          'protocolVersion': '2',
          'requestId': 'early-1',
          'sessionId': sessionId,
          'action': 'pause',
          'params': <String, dynamic>{},
          'clientTimeMs': 0,
        },
        headers: {'x-misa-session': 'guess'},
      ),
    );
    expect(early['ok'], isFalse);
    expect(early['reason'], isNotNull);
    expect(target.received, isEmpty);

    // 手机提交配对申请（secret 来自二维码）。
    final apply = await _runHttp(
      tester,
      () => _post(port, '/assist/apply', {
        'protocolVersion': '2',
        'requestId': 'apply-1',
        'shortCode': shortCode,
        'phoneLabel': '测试手机',
      }),
    );
    expect(apply['ok'], isTrue);
    expect(apply['state']['phase'], 'waitingConfirm');
    final pendingToken =
        (apply['payload'] as Map)['pendingToken'] as String? ?? '';
    expect(pendingToken, isNotEmpty);
    await _pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-allow')).evaluate().isNotEmpty,
    );
    expect(find.text('等待电视确认'), findsOneWidget);
    expect(find.text('测试手机'), findsOneWidget);

    // 电视本机允许；手机用 pendingToken 换取会话令牌。
    await tester.tap(find.byKey(const Key('tv-assist-allow')));
    await _pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-end')).evaluate().isNotEmpty,
    );
    expect(find.text('已连接'), findsOneWidget);
    final state = await _runHttp(tester, () async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/assist/state'),
        );
        request.headers.set('x-misa-pending', pendingToken);
        final response = await request.close();
        return jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
      } finally {
        client.close(force: true);
      }
    });
    final token = state['sessionToken'] as String? ?? '';
    expect(token, isNotEmpty);

    // 已连接手机暂停，动作进入当前注册的播放器目标。
    final paused = await _runHttp(
      tester,
      () => _post(
        port,
        '/assist/action',
        {
          'protocolVersion': '2',
          'requestId': 'act-1',
          'sessionId': sessionId,
          'action': 'pause',
          'params': <String, dynamic>{},
          'clientTimeMs': 0,
        },
        headers: {'x-misa-session': token},
      ),
    );
    expect(paused['ok'], isTrue);
    expect(target.received.map((c) => c.action), [TvAssistAction.pause]);

    // 手机确认不能穿透电视本机确认框。
    TvAssistLocalConfirmGuard.blocked = true;
    final blocked = await _runHttp(
      tester,
      () => _post(
        port,
        '/assist/action',
        {
          'protocolVersion': '2',
          'requestId': 'act-2',
          'sessionId': sessionId,
          'action': 'confirm',
          'params': <String, dynamic>{},
          'clientTimeMs': 0,
        },
        headers: {'x-misa-session': token},
      ),
    );
    expect(blocked['ok'], isFalse);
    // B 服务在本机确认框打开时直接判目标不可用，不把确认转发给页面。
    expect(blocked['reason'], 'targetUnavailable');
    expect('${blocked['message']}', contains('电视'));
    expect(target.received.length, 1);
    TvAssistLocalConfirmGuard.blocked = false;

    // 电视结束连接：旧令牌立即失效，旧页面不能再操作。
    await tester.tap(find.byKey(const Key('tv-assist-end')));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-closed-message'))
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('已结束'), findsOneWidget);
    final stale = await _runHttp(
      tester,
      () => _post(
        port,
        '/assist/action',
        {
          'protocolVersion': '2',
          'requestId': 'act-3',
          'sessionId': sessionId,
          'action': 'pause',
          'params': <String, dynamic>{},
          'clientTimeMs': 0,
        },
        headers: {'x-misa-session': token},
      ),
    );
    expect(stale['ok'], isFalse);
    expect(stale['reason'], 'unauthorized');
    expect(target.received.length, 1);

    // 重新开启必须能复用同一端口并产生新的二维码。
    await tester.tap(find.byKey(const Key('tv-assist-refresh')));
    await _pumpUntil(
      tester,
      () => find.byType(QrImageView).evaluate().isNotEmpty,
    );
    final shortCode2 = tester
        .widget<Text>(find.byKey(const Key('tv-assist-short-code')))
        .data!;
    expect(shortCode2, isNot(shortCode));
    final pairing2 = tester
        .widget<Text>(find.byKey(const Key('tv-assist-pairing-url')))
        .data;
    expect(pairing2, contains(':$port'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
