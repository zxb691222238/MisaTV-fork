// MISA-06-02 A 定向测试的共享辅助：真实 AppState、回环 HTTP、窗口泵。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/tv_assist_host/tv_assist_session_host.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/tv_assist_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const SourceBean testSite = SourceBean(
  key: 'site',
  name: '测试源',
  type: 1,
  api: '',
);

class TestSource extends SourceService {
  TestSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
}

Future<AppState> buildTestApp() async {
  SharedPreferences.setMockInitialValues({});
  final http = AppHttp();
  final source = TestSource(http);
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
  app.debugSetConfig(const SiteConfig(sites: [testSite]));
  return app;
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 60,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
  if (!condition()) throw StateError('等待界面状态超时');
}

/// 真实 socket + 测试假时钟：请求在真实异步区发出，同时持续 pump。
Future<T> runHttp<T>(WidgetTester tester, Future<T> Function() action) async {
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
  for (var i = 0; i < 400 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  if (!done) throw StateError('HTTP 等待超时');
  if (failure != null) throw failure!;
  return result as T;
}

Future<Map<String, dynamic>> postJson(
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

Future<Map<String, dynamic>> getJson(
  int port,
  String path, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    headers.forEach(request.headers.set);
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    final decoded = jsonDecode(text);
    if (decoded is! Map) throw StateError('响应不是 JSON 对象');
    return Map<String, dynamic>.from(decoded);
  } finally {
    client.close(force: true);
  }
}

Future<int> freeLoopbackPort(WidgetTester tester) async {
  final port = await tester.runAsync(() async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final value = probe.port;
    await probe.close();
    return value;
  });
  return port!;
}

Future<HttpServer> serveText(
  WidgetTester tester,
  String text, {
  InternetAddress? bindAddress,
}) async {
  final server = await tester.runAsync(() async {
    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      0,
    );
    server.listen((request) {
      request.response.persistentConnection = false;
      request.response.headers.contentType = ContentType(
        'text',
        'plain',
        charset: 'utf-8',
      );
      request.response.write(text);
      request.response.close();
    });
    return server;
  });
  return server!;
}

/// 本机非回环 IPv4：服务端会拒绝 127/::1，联调夹具必须用局域网地址。
Future<String> lanIPv4(WidgetTester tester) async {
  final ip = await tester.runAsync(() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: false,
    );
    for (final entry in interfaces) {
      for (final address in entry.addresses) {
        if (!address.isLoopback) return address.address;
      }
    }
    return '';
  });
  if (ip == null || ip.isEmpty) {
    throw StateError('没有可用的非回环 IPv4，无法验证服务端目标校验');
  }
  return ip;
}

/// 配对：扫码/短码申请 → 电视本机允许 → 用 pendingToken 换会话令牌。
Future<String> pairPhone(
  WidgetTester tester, {
  required int port,
  required String shortCode,
}) async {
  final apply = await runHttp(
    tester,
    () => postJson(port, '/assist/apply', {
      'protocolVersion': '2',
      'requestId': 'apply-${DateTime.now().microsecondsSinceEpoch}',
      'shortCode': shortCode,
      'phoneLabel': '测试手机',
    }),
  );
  if (apply['ok'] != true) throw StateError('配对申请失败：$apply');
  final pendingToken = (apply['payload'] as Map)['pendingToken'] as String;
  await pumpUntil(
    tester,
    () => find.byKey(const Key('tv-assist-allow')).evaluate().isNotEmpty,
  );
  await tester.tap(find.byKey(const Key('tv-assist-allow')));
  await pumpUntil(
    tester,
    () => find.byKey(const Key('tv-assist-end')).evaluate().isNotEmpty,
  );
  final state = await runHttp(
    tester,
    () => getJson(
      port,
      '/assist/state',
      headers: {'x-misa-pending': pendingToken},
    ),
  );
  final token = state['sessionToken'] as String? ?? '';
  if (token.isEmpty) throw StateError('没有取得会话令牌');
  return token;
}

Future<Map<String, dynamic>> assistAction(
  WidgetTester tester, {
  required int port,
  required String token,
  required String requestId,
  required String action,
  Map<String, dynamic> params = const {},
}) => runHttp(
  tester,
  () => postJson(
    port,
    '/assist/action',
    {
      'protocolVersion': '2',
      'requestId': requestId,
      'sessionId': '',
      'action': action,
      'params': params,
      'clientTimeMs': 0,
    },
    headers: {'x-misa-session': token},
  ),
);

String readShortCode(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('tv-assist-short-code'))).data!;

Widget hostApp(AppState app, {required int port}) => AppScope(
  state: app,
  child: MaterialApp(
    navigatorKey: appNavigatorKey,
    theme: ThemeData.dark(useMaterial3: true),
    home: TvAssistHostPage(
      bindAddress: InternetAddress.loopbackIPv4,
      port: port,
    ),
  ),
);

/// 测试结束前显式收尾：宿主持有真实端口与定时器，必须在组件树销毁前释放。
Future<void> shutdownHost(WidgetTester tester, {AppState? app}) async {
  app?.http.close();
  await tester.runAsync(() => TvAssistSessionHost.instance.shutdown());
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
}
