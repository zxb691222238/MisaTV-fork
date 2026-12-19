// MISA-06-02 A · J1/J2/J3 真实服务 + 窄屏浏览器联调夹具（Windows 本机）。
//
// 这个测试进程就是“电视”：启动真实 TvAssistService（B 的实现）与真实 AppState，
// 提供手机页资产、导入预览、直播/EPG 预览、字幕与播放动作；本机确认框由测试
// 轮询发现后模拟遥控器按下（记录弹出过的对话框）。外部 Python 用 Edge CDP
// 以 390×844 窄屏驱动手机页，并通过 /ctl/* 查询电视状态。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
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

class _HarnessTarget implements TvAssistActionTarget {
  final List<String> actions = <String>[];

  @override
  bool canHandle(TvAssistAction action) => true;

  @override
  Future<TvAssistActionOutcome> handle(TvAssistActionCommand command) async {
    actions.add(command.action.wire);
    return TvAssistActionOutcome.done(message: '已执行 ${command.action.wire}');
  }
}

class _HarnessMedia implements TvAssistMediaTarget {
  final List<String> applied = <String>[];
  String contextId = 'harness-media-1';
  bool canAccept = true;

  @override
  String get assistMediaContextId => contextId;

  @override
  String get assistMediaLabel => '联调测试剧 · 第 1 集';

  @override
  bool get assistCanAcceptSubtitle => canAccept;

  @override
  Future<TvAssistActionOutcome> assistApplySubtitle({
    required String name,
    required String content,
  }) async {
    applied.add(name);
    return TvAssistActionOutcome.done(message: '字幕已应用：$name');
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
  return app;
}

Future<void> _pump(WidgetTester tester, {int ms = 80}) async {
  await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await tester.pump(Duration(milliseconds: ms));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // ignore: invalid_use_of_visible_for_testing_member
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('真实服务 + 窄屏浏览器：J1/J2/J3 连续会话', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);
    TvAssistActionRouter.clearForTest();
    // 订阅导入落盘会读应用支持目录；flutter_tester 没有 path_provider 插件。
    final supportDir = Directory.systemTemp.createTempSync('misa0602-harness-');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => supportDir.path);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
      try {
        supportDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final target = _HarnessTarget();
    final media = _HarnessMedia();
    TvAssistActionRouter.register(target);
    TvAssistActionRouter.registerMedia(media);

    final app = await _app();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          theme: ThemeData.dark(useMaterial3: true),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );

    // 局域网地址：B 的服务端校验拒绝回环，手机与电视机必须走局域网地址。
    final lan = (await tester.runAsync(() async {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      for (final entry in interfaces) {
        for (final address in entry.addresses) {
          if (!address.isLoopback) return address.address;
        }
      }
      return '127.0.0.1';
    }))!;

    // 夹具服务器：订阅 JSON、直播清单、EPG、假视频。
    final fixture = (await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      server.listen((request) async {
        request.response.persistentConnection = false;
        final path = request.uri.path;
        try {
          if (path == '/sub.json') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'sites': [
                  {
                    'key': 'demo',
                    'name': '演示源',
                    'type': 1,
                    'api': 'http://$lan:${server.port}/cms',
                  },
                ],
                'lives': [
                  {
                    'name': '演示直播',
                    'type': 0,
                    'url': 'http://$lan:${server.port}/live.m3u',
                  },
                ],
              }),
            );
          } else if (path == '/live.m3u') {
            request.response.headers.contentType = ContentType(
              'text',
              'plain',
              charset: 'utf-8',
            );
            request.response.write(
              '#EXTM3U\n'
              '#EXTINF:-1 tvg-name="频道A" group-title="默认",频道A\n'
              'http://$lan:${server.port}/a.m3u8\n',
            );
          } else if (path == '/epg.xml') {
            request.response.headers.contentType = ContentType(
              'text',
              'xml',
              charset: 'utf-8',
            );
            request.response.write(
              '<?xml version="1.0" encoding="UTF-8"?><tv>'
              '<channel id="c1"><display-name>频道A</display-name></channel>'
              '<programme start="20261219120000 +0800" '
              'stop="20261219130000 +0800" channel="c1">'
              '<title>节目一</title></programme></tv>',
            );
          } else if (path == '/video.mp4') {
            request.response.headers.contentType = ContentType('video', 'mp4');
            request.response.add([0, 1, 2, 3]);
          } else {
            request.response.statusCode = 404;
          }
          await request.response.close();
        } catch (_) {
          // 手机页/直播探测提前断开时写响应会抛错，夹具忽略即可。
        }
      });
      return server;
    }))!;
    addTearDown(() => fixture.close(force: true));

    final host = TvAssistSessionHost.instance;
    await tester.runAsync(
      () => host.openPanel(app, bindAddress: InternetAddress.anyIPv4, port: 0),
    );
    await _pump(tester, ms: 120);
    final service = host.service!;
    final assistPort = service.port;
    final pairingUrl = service.pairingUrl;

    final dialogs = <String>[];
    final verifySeen = <String>[];
    final receipts = <String>[];
    var rejectNextDialog = false;
    var autoApprovePairing = true;
    var finish = false;
    String finishNote = '';
    var lastOpId = '';

    // 控制口：只绑定回环，供 Python 驱动读取电视状态与结束。
    final control = (await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final res = request.response;
        res.headers.contentType = ContentType.json;
        void write(Object value) => res.write(jsonEncode(value));
        switch (request.uri.path) {
          case '/ctl/state':
            write({
              'phase': host.state.phase.wire,
              'connected': host.isConnected,
              'verifyCode': host.verifyCode,
              'shortCode': host.pairing?.shortCode ?? '',
              'pairingUrl': host.qrEntryUrl,
              'search': app.pendingSearchKeyword ?? '',
              'sites': app.config?.sites.length ?? 0,
              'lives': app.localLives.length,
              'activeLiveEpg': app.activeLive?.epg ?? '',
              'actions': target.actions,
              'dialogs': dialogs,
              'verifySeen': verifySeen,
              'receipts': receipts,
              'subtitleApplied': media.applied,
              'pendingOperation': service.pendingOperation?.toTvJson(),
            });
          case '/ctl/rejectNext':
            rejectNextDialog = true;
            write({'ok': true});
          case '/ctl/refresh':
            await host.refreshPairing();
            write({'ok': true, 'shortCode': service.pairing?.shortCode ?? ''});
          case '/ctl/pausePairing':
            autoApprovePairing = false;
            write({'ok': true});
          case '/ctl/resumePairing':
            autoApprovePairing = true;
            write({'ok': true});
          case '/ctl/rejectPairing':
            final pending = host.pending;
            if (pending.isNotEmpty) {
              await host.reject(pending.first.requestId);
            }
            write({'ok': true});
          case '/ctl/end':
            await host.endSession();
            write({'ok': true});
          case '/ctl/finish':
            finishNote = request.uri.queryParameters['note'] ?? '';
            finish = true;
            write({'ok': true});
          default:
            res.statusCode = 404;
            write({'error': 'not found'});
        }
        await res.close();
      });
      return server;
    }))!;
    addTearDown(() => control.close(force: true));

    final output =
        Platform.environment['MISA_HARNESS_OUTPUT'] ??
        'build/misa-harness/browser';
    final readyFile = File('$output/harness-ready.json');
    await tester.runAsync(() async {
      await readyFile.parent.create(recursive: true);
      await readyFile.writeAsString(
        jsonEncode({
          'controlPort': control.port,
          'assistPort': assistPort,
          'pairingUrl': pairingUrl,
          'qrEntryUrl': service.qrEntryUrl,
          'lan': lan,
          'fixturePort': fixture.port,
          'startedAt': DateTime.now().toIso8601String(),
        }),
      );
    });

    // 电视轮询：模拟遥控器按下（配对允许、本机确认）。
    final deadline = DateTime.now().add(const Duration(minutes: 4));
    while (!finish && DateTime.now().isBefore(deadline)) {
      await _pump(tester);
      final pending = host.pending;
      if (autoApprovePairing &&
          pending.isNotEmpty &&
          host.state.phase == TvAssistPhase.waitingConfirm) {
        verifySeen.add(host.verifyCode);
        await tester.runAsync(() => host.approve(pending.first.requestId));
        await _pump(tester);
        continue;
      }
      final confirm = find.byKey(const Key('tv-assist-local-confirm'));
      if (confirm.evaluate().isNotEmpty) {
        final texts = tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data ?? '')
            .where((text) => text.isNotEmpty)
            .toList();
        dialogs.add(texts.take(6).join(' | '));
        // 本机确认框可能在同一帧内被另一个预览替换：点前重新取一次目标。
        if (rejectNextDialog) {
          rejectNextDialog = false;
          final cancel = find.byKey(const Key('tv-assist-local-cancel'));
          if (cancel.evaluate().isNotEmpty) await tester.tap(cancel);
        } else {
          final target = find.byKey(const Key('tv-assist-local-confirm'));
          if (target.evaluate().isNotEmpty) await tester.tap(target);
        }
        await _pump(tester, ms: 220);
        continue;
      }
      // 待确认操作的最终回执。
      final op = service.pendingOperation;
      if (op == null && host.isConnected && lastOpId.isNotEmpty) {
        final receipt = service.operationReceipt(lastOpId);
        if (receipt != null && !receipts.contains(receipt.result)) {
          receipts.add(receipt.result);
        }
      }
      lastOpId = op?.requestId ?? lastOpId;
    }
    final summary = {
      'finished': finish,
      'note': finishNote,
      'dialogs': dialogs,
      'verifySeen': verifySeen,
      'receipts': receipts,
      'actions': target.actions,
      'search': app.pendingSearchKeyword ?? '',
      'sites': app.config?.sites.length ?? 0,
      'lives': app.localLives.length,
      'subtitleApplied': media.applied,
      'pairingSeen': verifySeen.isNotEmpty,
      'ended': !host.isConnected,
    };
    await tester.runAsync(
      () => File('$output/harness-summary.json')
          .writeAsString(const JsonEncoder.withIndent('  ').convert(summary)),
    );
    expect(finish, isTrue, reason: '浏览器夹具未在时限内调用 /ctl/finish');
    expect(dialogs, isNotEmpty, reason: '电视本机确认框没有出现');
    // 手机页可能仍占用长轮询连接：收尾限时，避免测试挂住。
    await tester.runAsync(
      () => host.shutdown().timeout(
        const Duration(seconds: 10),
        onTimeout: () {},
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
