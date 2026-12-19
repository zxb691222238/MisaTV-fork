// MISA-06-02 A1：持久宿主必须在页面退出、搜索跳转后保持同一会话，
// 重新进入不重复监听；配对未完成则立即停止；切档/退出释放会话与端口。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/playback/tv_assist_action_router.dart';
import 'package:kniephos/services/tv_assist_host/tv_assist_session_host.dart';
import 'package:kniephos/ui/immersive/tv_assist_page.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

class _Target implements TvAssistActionTarget {
  final List<TvAssistAction> received = <TvAssistAction>[];

  @override
  bool canHandle(TvAssistAction action) => true;

  @override
  Future<TvAssistActionOutcome> handle(TvAssistActionCommand command) async {
    received.add(command.action);
    return TvAssistActionOutcome.done(message: '已执行');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TvAssistSessionHost.instance.debugResetForTest();
    TvAssistActionRouter.clearForTest();
    TvAssistLocalConfirmGuard.resetForTest();
  });
  tearDown(() async {
    await TvAssistSessionHost.instance.debugResetForTest();
    TvAssistActionRouter.clearForTest();
  });

  testWidgets('离开面板、搜索后仍是同一会话；重新进入复用同一监听', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final target = _Target();
    TvAssistActionRouter.register(target);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);

    final port = await freeLoopbackPort(tester);
    final app = await buildTestApp();
    final host = TvAssistSessionHost.instance;
    await tester.pumpWidget(hostApp(app, port: port));
    await pumpUntil(
      tester,
      () => find.byType(TvAssistHostPage).evaluate().isNotEmpty,
    );
    await pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-short-code')).evaluate().isNotEmpty,
    );
    final code = readShortCode(tester);
    final token = await pairPhone(tester, port: port, shortCode: code);
    final service = host.service!;
    final firstPort = service.port;
    expect(host.isConnected, isTrue);

    // 用户从设置返回：面板被弹出，但已确认的连接必须保留。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(host.panelOpen, isFalse);
    expect(host.isConnected, isTrue);
    expect(service.running, isTrue);

    // 同一令牌继续暂停：动作仍进入当前播放器目标。
    final pause = await assistAction(
      tester,
      port: firstPort,
      token: token,
      requestId: 'act-pause-1',
      action: 'pause',
    );
    expect(pause['ok'], isTrue);
    expect(target.received, [TvAssistAction.pause]);

    // 搜索后布局会退到搜索页；会话不得因为离开配对页而中断。
    final search = await assistAction(
      tester,
      port: firstPort,
      token: token,
      requestId: 'act-search-1',
      action: 'search',
      params: const {'query': '测试片名'},
    );
    expect(search['ok'], isTrue);
    expect(app.pendingSearchSeq, 1);
    expect(host.isConnected, isTrue);
    target.received.add(TvAssistAction.search);

    // 重新进入面板：复用同一服务与端口，不产生第二个监听。
    await tester.pumpWidget(hostApp(app, port: firstPort));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-end')).evaluate().isNotEmpty,
    );
    expect(identical(host.service, service), isTrue);
    expect(service.port, firstPort);
    expect(host.isConnected, isTrue);

    // 电视本机一键结束；面板退出后释放监听。
    await tester.tap(find.byKey(const Key('tv-assist-end')));
    await pumpUntil(tester, () => host.state.phase == TvAssistPhase.ended);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.running, isFalse);
    final stale = await runHttp(
      tester,
      () =>
          postJson(
            firstPort,
            '/assist/action',
            {
              'protocolVersion': '2',
              'requestId': 'act-stale-1',
              'sessionId': '',
              'action': 'pause',
              'params': <String, dynamic>{},
              'clientTimeMs': 0,
            },
            headers: {'x-misa-session': token},
          ).catchError((Object error) {
            return <String, dynamic>{'ok': false, 'reason': 'networkClosed'};
          }),
    );
    expect(stale['ok'], isFalse);
  });

  testWidgets('配对未完成时退出面板立即停止，旧申请不再可用', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final app = await buildTestApp();
    final host = TvAssistSessionHost.instance;
    await tester.pumpWidget(hostApp(app, port: port));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-short-code')).evaluate().isNotEmpty,
    );
    final code = readShortCode(tester);
    final apply = await runHttp(
      tester,
      () => postJson(port, '/assist/apply', {
        'protocolVersion': '2',
        'requestId': 'pending-1',
        'shortCode': code,
        'phoneLabel': '旧手机',
      }),
    );
    expect(apply['ok'], isTrue);
    expect(host.state.phase, TvAssistPhase.waitingConfirm);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
    expect(host.service!.running, isFalse);
    expect(host.state.phase, isNot(TvAssistPhase.connected));
  });

  testWidgets('启动未完成就退出也会停止监听', (tester) async {
    final port = await freeLoopbackPort(tester);
    final app = await buildTestApp();
    final host = TvAssistSessionHost.instance;
    await tester.pumpWidget(hostApp(app, port: port));
    // 页面一挂载就开始异步启动；立刻退出，启动完成后必须自行回收。
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpUntil(tester, () => !host.isStarting);
    expect(host.service?.running ?? false, isFalse);
  });

  testWidgets('切换档案立即结束连接，旧令牌失效', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final app = await buildTestApp();
    final host = TvAssistSessionHost.instance;
    await tester.pumpWidget(hostApp(app, port: port));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-short-code')).evaluate().isNotEmpty,
    );
    final token = await pairPhone(
      tester,
      port: port,
      shortCode: readShortCode(tester),
    );
    expect(host.isConnected, isTrue);
    await app.createViewerMember(
      id: 'kid-1',
      displayName: '儿童',
      kind: ViewerKind.child,
    );
    await app.switchViewerMember(const ViewerId('kid-1'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(host.isConnected, isFalse);
    final stale = await assistAction(
      tester,
      port: port,
      token: token,
      requestId: 'act-after-switch',
      action: 'pause',
    );
    expect(stale['ok'], isFalse);
  });
}
