// MISA-07-01 B1 定向测试：订阅导入会话绑定、EPG 目标绑定、播放推送回执。
//
// 只验证本轮改动的三个流程；不跑全量回归。
import 'dart:async';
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
import 'package:kniephos/services/tv_assist_host/tv_assist_local_confirm_guard.dart';
import 'package:kniephos/services/tv_assist_host/tv_assist_session_host.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source extends SourceService {
  _Source(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
}

const SourceBean _testSite = SourceBean(
  key: 'site',
  name: '测试源',
  type: 1,
  api: '',
);

Future<AppState> _buildApp() async {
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
  app.debugSetConfig(const SiteConfig(sites: [_testSite]));
  return app;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 100,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
  if (!condition()) throw StateError('等待界面状态超时');
}

Future<Map<String, dynamic>> _postJson(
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
    return Map<String, dynamic>.from(jsonDecode(text) as Map);
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, dynamic>> _getJson(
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
    return Map<String, dynamic>.from(jsonDecode(text) as Map);
  } finally {
    client.close(force: true);
  }
}

Future<int> _freePort(WidgetTester tester) async {
  final port = await tester.runAsync(() async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final value = probe.port;
    await probe.close();
    return value;
  });
  return port!;
}

Future<String> _lanIPv4(WidgetTester tester) async {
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
  if (ip == null || ip.isEmpty) throw StateError('没有可用的局域网 IPv4');
  return ip;
}

Future<HttpServer> _serveText(WidgetTester tester, String text) async {
  final server = await tester.runAsync(() async {
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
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

/// 配对一台手机：扫码申请 → 电视本机允许 → 用 pendingToken 换会话令牌。
Future<String> _pairPhone(WidgetTester tester, int port) async {
  final host = TvAssistSessionHost.instance;
  final shortCode = host.pairing!.shortCode;
  final apply = await tester.runAsync(
    () => _postJson(port, '/assist/apply', {
      'protocolVersion': '2',
      'requestId': 'apply-${DateTime.now().microsecondsSinceEpoch}',
      'shortCode': shortCode,
      'phoneLabel': '测试手机',
    }),
  );
  expect(apply!['ok'], isTrue, reason: '$apply');
  final pendingToken = (apply['payload'] as Map)['pendingToken'] as String;
  await _pumpUntil(tester, () => host.pending.isNotEmpty);
  await tester.runAsync(() => host.approve(host.pending.first.requestId));
  await tester.pump(const Duration(milliseconds: 40));
  final state = await tester.runAsync(
    () => _getJson(
      port,
      '/assist/state',
      headers: {'x-misa-pending': pendingToken},
    ),
  );
  final token = state!['sessionToken'] as String? ?? '';
  expect(token.isNotEmpty, isTrue, reason: '$state');
  return token;
}

Future<Map<String, dynamic>> _action(
  WidgetTester tester, {
  required int port,
  required String token,
  required String requestId,
  required String action,
  Map<String, dynamic> params = const {},
}) async {
  final result = await tester.runAsync(
    () => _postJson(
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
  return result!;
}

Widget _hostApp(AppState app) => AppScope(
  state: app,
  child: MaterialApp(
    navigatorKey: appNavigatorKey,
    theme: ThemeData.dark(useMaterial3: true),
    home: const Scaffold(body: SizedBox.shrink()),
  ),
);

Finder get _confirmButton => find.byKey(const Key('tv-assist-local-confirm'));
Finder get _cancelButton => find.byKey(const Key('tv-assist-local-cancel'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  HttpOverrides? previousOverrides;

  setUp(() async {
    await TvAssistSessionHost.instance.debugResetForTest();
    TvAssistActionRouter.clearForTest();
    TvAssistLocalConfirmGuard.resetForTest();
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    // 本套用例要访问测试内的本机 HTTP 夹具（订阅、EPG），先于 AppHttp 创建放开。
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    supportDir = Directory.systemTemp.createTempSync('misa0701-host-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => supportDir.path,
        );
  });

  tearDown(() async {
    await TvAssistSessionHost.instance.debugResetForTest();
    TvAssistActionRouter.clearForTest();
    HttpOverrides.global = previousOverrides;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    try {
      supportDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> startHost(WidgetTester tester, AppState app) async {
    final port = await _freePort(tester);
    await tester.pumpWidget(_hostApp(app));
    await tester.runAsync(
      () => TvAssistSessionHost.instance.openPanel(
        app,
        bindAddress: InternetAddress.loopbackIPv4,
        port: port,
      ),
    );
    await _pumpUntil(
      tester,
      () =>
          TvAssistSessionHost.instance.isConnected == false &&
          TvAssistSessionHost.instance.service?.running == true,
    );
  }

  Future<void> shutdown(WidgetTester tester, AppState app) async {
    app.http.close();
    await tester.runAsync(
      () => TvAssistSessionHost.instance.shutdown().timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('订阅导入确认绑定原会话/请求/档案：换机、结束、超时后旧确认失效且不写入', (tester) async {
    final lan = await _lanIPv4(tester);
    final fixture = await _serveText(
      tester,
      jsonEncode({
        'sites': [
          {
            'key': 'demo',
            'name': '手机导入源',
            'type': 1,
            'api': 'http://192.0.2.10:9/api.php/provide/vod/',
          },
        ],
      }),
    );
    addTearDown(() => fixture.close(force: true));
    final app = await _buildApp();
    final host = TvAssistSessionHost.instance;
    await startHost(tester, app);
    final port = host.service!.port;
    final url = 'http://$lan:${fixture.port}/sub.json';
    final originalSites = app.config!.sites.length;

    // 1) 确认框打开时换机（新手机接管）→ 旧确认自动关闭，配置保持原值。
    var token = await _pairPhone(tester, port);
    final submit1 = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'imp-switch-1',
      action: 'submitImport',
      params: {'url': url},
    );
    expect(submit1['ok'], isTrue, reason: '$submit1');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    expect(find.textContaining('确认导入订阅'), findsOneWidget);

    await tester.runAsync(() async {
      await host.refreshPairing();
    });
    final newToken = await _pairPhone(tester, port);
    expect(newToken.isNotEmpty, isTrue);
    await _pumpUntil(tester, () => _confirmButton.evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 120));
    expect(app.config!.sites.length, originalSites);
    expect(app.config!.sites.any((s) => s.name == '手机导入源'), isFalse);
    expect(host.isConnected, isTrue);

    // 2) 确认框打开时电视结束连接 → 旧确认失效，不写入。
    token = newToken;
    final submit2 = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'imp-end-1',
      action: 'submitImport',
      params: {'url': url},
    );
    expect(submit2['ok'], isTrue, reason: '$submit2');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    await tester.runAsync(() => host.endSession());
    await _pumpUntil(tester, () => _confirmButton.evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 120));
    expect(app.config!.sites.length, originalSites);

    // 3) 确认框打开时连接超时/被服务结束 → 旧确认失效，不写入。
    await tester.runAsync(() async {
      await host.refreshPairing();
    });
    await _pumpUntil(tester, () => host.pairing != null);
    token = await _pairPhone(tester, port);
    final submit3 = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'imp-timeout-1',
      action: 'submitImport',
      params: {'url': url},
    );
    expect(submit3['ok'], isTrue, reason: '$submit3');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    await tester.runAsync(() => host.service!.revokeSession(reason: 'expired'));
    await _pumpUntil(tester, () => _confirmButton.evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 120));
    expect(app.config!.sites.length, originalSites);

    // 4) 正常路径：同一会话确认后才写入。
    await tester.runAsync(() async {
      await host.refreshPairing();
    });
    await _pumpUntil(tester, () => host.pairing != null);
    token = await _pairPhone(tester, port);
    final submit4 = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'imp-ok-1',
      action: 'submitImport',
      params: {'url': url},
    );
    expect(submit4['ok'], isTrue, reason: '$submit4');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    await tester.tap(_confirmButton);
    await _pumpUntil(
      tester,
      () => app.config!.sites.any((s) => s.name == '手机导入源'),
    );
    await shutdown(tester, app);
  });

  testWidgets('EPG 绑定预览时的直播源：切换激活源/同名异源需重新确认，列表重排仍写对源，重复批准只写一次', (
    tester,
  ) async {
    final lan = await _lanIPv4(tester);
    final epgServer = await _serveText(
      tester,
      '<?xml version="1.0" encoding="UTF-8"?><tv>'
      '<channel id="c1"><display-name>频道A</display-name></channel>'
      '<programme start="20261219120000 +0800" stop="20261219130000 +0800" '
      'channel="c1"><title>节目一</title></programme></tv>',
    );
    addTearDown(() => epgServer.close(force: true));
    final epgUrl = 'http://$lan:${epgServer.port}/epg.xml';
    final app = await _buildApp();
    const liveA = LiveBean(
      name: '央视频道',
      api: '',
      type: '0',
      url: 'http://192.0.2.10:9/a.m3u',
    );
    const liveB = LiveBean(
      name: '央视频道',
      api: '',
      type: '0',
      url: 'http://192.0.2.11:9/b.m3u',
    );
    // 两条同名但不同地址的本地直播源（upsertLocalLive 会按名称替换，这里直接落列表）。
    app.localLives = [liveA, liveB];
    await app.setActiveLive(liveA);
    final host = TvAssistSessionHost.instance;
    await startHost(tester, app);
    final port = host.service!.port;
    final token = await _pairPhone(tester, port);

    // 1) 预览后切换到另一条同名但不同地址的直播源 → 确认自动关闭、拒绝，
    //    两条源的 EPG 都保持原值。
    final submit1 = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'epg-switch-1',
      action: 'submitEpg',
      params: {'url': epgUrl},
    );
    expect(submit1['ok'], isTrue, reason: '$submit1');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    expect(find.textContaining('央视频道'), findsWidgets);
    await tester.runAsync(() => app.setActiveLive(liveB));
    await _pumpUntil(tester, () => _confirmButton.evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 120));
    expect(app.lives.every((l) => l.epg.isEmpty), isTrue);
    final receipt1 = host.service!.operationReceipt('epg-switch-1');
    expect(receipt1, isNotNull);
    expect(receipt1!.ok, isFalse);
    expect(receipt1.result, TvAssistResult.rejected);

    // 2) 列表重排但激活源仍是同一条：确认后写入正确的源（按身份而非旧下标）。
    await tester.runAsync(() async {
      final moved = app.localLives.removeLast();
      app.localLives.insert(0, moved);
      // ignore: invalid_use_of_protected_member
      app.notifyListeners();
    });
    final submit2 = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'epg-reorder-1',
      action: 'submitEpg',
      params: {'url': epgUrl},
    );
    expect(submit2['ok'], isTrue, reason: '$submit2');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    await tester.tap(_confirmButton);
    await _pumpUntil(
      tester,
      () =>
          host.service!.operationReceipt('epg-reorder-1')?.result ==
          TvAssistResult.applied,
    );
    final afterReorder = app.lives;
    final targetB = afterReorder.firstWhere((l) => l.url == liveB.url);
    final targetA = afterReorder.firstWhere((l) => l.url == liveA.url);
    expect(targetB.epg, epgUrl);
    expect(targetA.epg, isEmpty);

    // 3) 重复批准/重复编号只写一次：再次 approve 返回 null，重复提交拿到同一回执。
    final secondApprove = await tester.runAsync(
      () => host.service!.approveOperation('epg-reorder-1'),
    );
    expect(secondApprove, isNull);
    final dup = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'epg-reorder-1',
      action: 'submitEpg',
      params: {'url': epgUrl},
    );
    expect(dup['result'], TvAssistResult.applied, reason: '$dup');
    expect(app.lives.firstWhere((l) => l.url == liveB.url).epg, epgUrl);
    await shutdown(tester, app);
  });

  testWidgets('播放推送回执区分已接收/已起播/失败；异步发出不报起播成功，重复编号只执行一次', (tester) async {
    final app = await _buildApp();
    app.isPlayingSomething = true;
    final host = TvAssistSessionHost.instance;
    host.debugPushStartWait = const Duration(milliseconds: 180);
    var openCount = 0;
    var failOpen = false;
    Completer<void>? holdOpen;
    host.debugPlaybackPushOpener = (context, push) async {
      openCount++;
      if (failOpen) throw StateError('模拟播放器打开失败');
      if (holdOpen != null) await holdOpen.future;
    };
    await startHost(tester, app);
    final port = host.service!.port;
    final token = await _pairPhone(tester, port);

    Future<void> submitPush(String requestId) async {
      final response = await _action(
        tester,
        port: port,
        token: token,
        requestId: requestId,
        action: 'pushPlayback',
        params: {
          'url': 'http://192.0.2.10:9/movie.mp4',
          'title': '手机影片',
          'positionMs': 0,
        },
      );
      expect(response['ok'], isTrue, reason: '$response');
      expect(response['result'], TvAssistResult.pending, reason: '$response');
    }

    Future<void> confirmPush() async {
      await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
      await tester.tap(_confirmButton);
      await _pumpUntil(tester, () => host.service!.pendingOperation == null);
    }

    // 1) 播放器暂未回报起播：回执只能是 accepted/opening，不能报 applied/started。
    await submitPush('push-open-1');
    await confirmPush();
    await _pumpUntil(
      tester,
      () => host.service!.operationReceipt('push-open-1') != null,
    );
    final opening = host.service!.operationReceipt('push-open-1')!;
    expect(opening.ok, isTrue);
    expect(opening.result, TvAssistResult.accepted);
    expect(opening.payload['pushStatus'], TvAssistPushStatus.opening);
    expect(opening.payload['started'], isFalse);
    expect(openCount, 1);

    // 2) 播放器真实起播回报到达 → 同一回执更新为 applied/started。
    final reported = TvAssistActionRouter.reportPushStarted();
    expect(reported, isTrue);
    await _pumpUntil(
      tester,
      () =>
          host.service!.operationReceipt('push-open-1')?.result ==
          TvAssistResult.applied,
    );
    final started = host.service!.operationReceipt('push-open-1')!;
    expect(started.ok, isTrue);
    expect(started.payload['pushStatus'], TvAssistPushStatus.started);
    expect(started.payload['started'], isTrue);

    // 3) 重复提交同一编号返回更新后的回执，不再次执行打开动作。
    final dup = await _action(
      tester,
      port: port,
      token: token,
      requestId: 'push-open-1',
      action: 'pushPlayback',
      params: {
        'url': 'http://192.0.2.10:9/movie.mp4',
        'title': '手机影片',
        'positionMs': 0,
      },
    );
    expect(dup['result'], TvAssistResult.applied, reason: '$dup');
    expect(openCount, 1);

    // 4) 播放器打开抛错 → 回执 rejected/failed，不报起播成功。
    failOpen = true;
    await submitPush('push-fail-open');
    await confirmPush();
    await _pumpUntil(
      tester,
      () => host.service!.operationReceipt('push-fail-open') != null,
    );
    final failedOpen = host.service!.operationReceipt('push-fail-open')!;
    expect(failedOpen.ok, isFalse);
    expect(failedOpen.result, TvAssistResult.rejected);
    expect(failedOpen.payload['pushStatus'], TvAssistPushStatus.failed);
    expect(failedOpen.payload['failureCode'], 'openFailed');
    expect(openCount, 2);

    // 5) 打开后播放器回报失败 → 回执 rejected/failed（保留脱敏失败码）。
    failOpen = false;
    holdOpen = Completer<void>();
    await submitPush('push-fail-report');
    await confirmPush();
    await _pumpUntil(
      tester,
      () => host.service!.operationReceipt('push-fail-report') != null,
    );
    final opening2 = host.service!.operationReceipt('push-fail-report')!;
    expect(opening2.result, TvAssistResult.accepted);
    expect(TvAssistActionRouter.reportPushFailed(code: 'playerFailed'), isTrue);
    await _pumpUntil(
      tester,
      () =>
          host.service!.operationReceipt('push-fail-report')?.result ==
          TvAssistResult.rejected,
    );
    final failedReport = host.service!.operationReceipt('push-fail-report')!;
    expect(failedReport.ok, isFalse);
    expect(failedReport.payload['pushStatus'], TvAssistPushStatus.failed);
    expect(failedReport.payload['failureCode'], 'playerFailed');
    holdOpen.complete();
    holdOpen = null;

    // 6) 取消确认不打断当前播放：只拒绝，不调用打开动作。
    final beforeCancel = openCount;
    await submitPush('push-cancel');
    await _pumpUntil(tester, () => _confirmButton.evaluate().isNotEmpty);
    await tester.tap(_cancelButton);
    await _pumpUntil(
      tester,
      () =>
          host.service!.operationReceipt('push-cancel')?.result ==
          TvAssistResult.rejected,
    );
    expect(openCount, beforeCancel);
    expect(app.isPlayingSomething, isTrue);
    await shutdown(tester, app);
  });
}
