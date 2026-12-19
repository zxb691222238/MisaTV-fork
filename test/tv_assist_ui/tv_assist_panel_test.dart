// 06C 电视配对面板：阶段、焦点、允许/拒绝、结束与窄/宽屏布局。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/ui/tv_assist/tv_assist_panel.dart';
import 'package:material_ui/material_ui.dart';

TvAssistSessionState _state(
  TvAssistPhase phase, {
  int remainingMs = 92000,
  int expiresAtMs = 0,
  String message = '',
}) => TvAssistSessionState(
  phase: phase,
  sessionId: 'sess-1',
  memberId: 'viewer-default',
  tvName: '客厅电视',
  phoneLabel: '手机浏览器',
  shortCode: '482913',
  pairingUrl: 'http://192.168.1.20:19880/assist/',
  remainingMs: remainingMs,
  expiresAtMs: expiresAtMs,
  canControl: phase == TvAssistPhase.connected,
  awaitingConfirm: phase == TvAssistPhase.waitingConfirm,
  message: message,
);

const _pairing = TvAssistPairingInfo(
  sessionId: 'sess-1',
  secret: 'secret-only-for-qr',
  pairingUrl: 'http://192.168.1.20:19880/assist/',
  shortCode: '482913',
  expiresAtMs: 1766100120000,
  tvName: '客厅电视',
);

const _request = TvAssistPairRequest(
  requestId: 'req-1',
  sessionId: 'sess-1',
  phoneLabel: '手机浏览器',
  addressHint: '192.168.1.*',
  requestedAtMs: 1766100000000,
);

Widget _host(Widget child, {Size size = const Size(1280, 720)}) => MaterialApp(
  theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
  home: MediaQuery(
    data: MediaQueryData(size: size),
    child: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  testWidgets('等待扫码：注入二维码、短码与倒计时，刷新和取消可触发', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? payload;
    var refreshed = 0;
    var canceled = 0;
    await tester.pumpWidget(
      _host(
        TvAssistPanel(
          state: _state(TvAssistPhase.waitingScan),
          pairing: _pairing,
          qrPayload: 'http://192.168.1.20:19880/assist/#session=sess-1&secret=secret-only-for-qr',
          qrBuilder: (value) {
            payload = value;
            return const SizedBox(
              key: Key('injected-qr'),
              width: 200,
              height: 200,
            );
          },
          onRefresh: () async => refreshed++,
          onCancel: () async => canceled++,
          onApprove: (_) async {},
          onReject: (_) async {},
          onEnd: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(payload, contains('http://192.168.1.20:19880/assist/'));
    expect(payload, contains('secret=secret-only-for-qr'));
    expect(find.byKey(const Key('injected-qr')), findsOneWidget);
    expect(find.text('482913'), findsOneWidget);
    expect(find.textContaining('剩余 01:32'), findsOneWidget);
    expect(find.textContaining('secret-only-for-qr'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-assist-refresh');

    await tester.tap(find.byKey(const Key('tv-assist-refresh')));
    await tester.pumpAndSettle();
    expect(refreshed, 1);
    await tester.tap(find.byKey(const Key('tv-assist-cancel')));
    await tester.pumpAndSettle();
    expect(canceled, 1);
  });

  testWidgets('等待电视确认：默认焦点在拒绝，允许/拒绝/返回各自触发', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? approved;
    String? rejected;
    var backed = 0;
    await tester.pumpWidget(
      _host(
        TvAssistPanel(
          state: _state(TvAssistPhase.waitingConfirm),
          pending: const [_request],
          verifyCode: '123456',
          onRefresh: () async {},
          onCancel: () async {},
          onApprove: (id) async => approved = id,
          onReject: (id) async => rejected = id,
          onEnd: () async {},
          onBack: () async => backed++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('手机浏览器'), findsOneWidget);
    expect(find.textContaining('192.168.1.*'), findsOneWidget);
    expect(find.textContaining('123456'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-assist-reject');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-assist-allow');
    await tester.tap(find.byKey(const Key('tv-assist-allow')));
    await tester.pumpAndSettle();
    expect(approved, 'req-1');
    await tester.tap(find.byKey(const Key('tv-assist-reject')));
    await tester.pumpAndSettle();
    expect(rejected, 'req-1');

    FocusManager.instance.primaryFocus?.requestFocus();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(backed, 1);
  });

  testWidgets('已连接：常驻结束入口，返回与结束可区分', (tester) async {
    var ended = 0;
    var backed = 0;
    await tester.pumpWidget(
      _host(
        TvAssistPanel(
          state: _state(TvAssistPhase.connected),
          onRefresh: () async {},
          onCancel: () async {},
          onApprove: (_) async {},
          onReject: (_) async {},
          onEnd: () async => ended++,
          onBack: () async => backed++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tv-assist-end')), findsOneWidget);
    expect(find.textContaining('已连接'), findsWidgets);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-assist-end');
    expect(find.byKey(const Key('tv-assist-qr')), findsNothing);
    await tester.tap(find.byKey(const Key('tv-assist-end')));
    await tester.pumpAndSettle();
    expect(ended, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(backed, 1);
  });

  testWidgets('结束与过期不可继续操作，可重新开启', (tester) async {
    var refreshed = 0;
    await tester.pumpWidget(
      _host(
        TvAssistPanel(
          state: _state(TvAssistPhase.expired, message: '本次配对已过期，旧二维码不能继续使用。'),
          onRefresh: () async => refreshed++,
          onCancel: () async {},
          onApprove: (_) async {},
          onReject: (_) async {},
          onEnd: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已过期'), findsOneWidget);
    final message = tester.widget<Text>(
      find.byKey(const Key('tv-assist-closed-message')),
    );
    expect(message.data, contains('旧二维码不能继续使用'));
    expect(find.byKey(const Key('tv-assist-end')), findsNothing);
    await tester.tap(find.byKey(const Key('tv-assist-refresh')));
    await tester.pumpAndSettle();
    expect(refreshed, 1);
  });

  testWidgets('已连接待确认操作：显示来源/影响、默认拒绝并脱敏', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? approved;
    String? rejected;
    String? canceled;
    await tester.pumpWidget(
      _host(
        TvAssistPanel(
          state: _state(TvAssistPhase.connected),
          pendingOperations: const [
            TvAssistPendingOperation(
              requestId: 'req-live-1',
              action: 'submitLive',
              source: 'https://user:pass@example.invalid/live/list.m3u?token=secret-value',
              impact: '预览新增直播源；拒绝保留旧配置。',
              detail: '示例直播源',
            ),
          ],
          onRefresh: () async {},
          onCancel: () async {},
          onApprove: (id) async => approved = id,
          onReject: (id) async => rejected = id,
          onCancelPending: (id) async => canceled = id,
          onEnd: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('手机申请：直播源'), findsOneWidget);
    expect(find.textContaining('预览新增直播源'), findsOneWidget);
    expect(find.textContaining('example.invalid'), findsOneWidget);
    expect(find.textContaining('secret-value'), findsNothing);
    expect(find.textContaining('user:pass'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-assist-reject');
    await tester.tap(find.byKey(const Key('tv-assist-op-allow-req-live-1')));
    await tester.pumpAndSettle();
    expect(approved, 'req-live-1');
    await tester.tap(find.byKey(const Key('tv-assist-op-reject-req-live-1')));
    await tester.pumpAndSettle();
    expect(rejected, 'req-live-1');
    await tester.tap(find.byKey(const Key('tv-assist-op-cancel-req-live-1')));
    await tester.pumpAndSettle();
    expect(canceled, 'req-live-1');
  });

  testWidgets('大字与窄横屏下待确认操作不溢出', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(800, 360),
            textScaler: TextScaler.linear(1.5),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: TvAssistPanel(
                state: _state(TvAssistPhase.connected),
                pendingOperations: const [
                  TvAssistPendingOperation(
                    requestId: 'req-sub-1',
                    action: 'submitSubtitle',
                    source: '当前播放：第 2 集',
                    detail: 'example.srt · 中文',
                  ),
                ],
                onRefresh: () async {},
                onCancel: () async {},
                onApprove: (_) async {},
                onReject: (_) async {},
                onEnd: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final panel = tester.getSize(find.byKey(const Key('tv-assist-panel')));
    expect(panel.width, lessThanOrEqualTo(800));
  });

  testWidgets('配对申请自带的 v2 核对码优先显示', (tester) async {
    await tester.pumpWidget(
      _host(
        TvAssistPanel(
          state: _state(TvAssistPhase.waitingConfirm),
          pending: const [
            TvAssistPairRequest(
              requestId: 'req-2',
              sessionId: 'sess-1',
              phoneLabel: '手机浏览器',
              verifyCode: '654321',
              requestedAtMs: 1,
            ),
          ],
          onRefresh: () async {},
          onCancel: () async {},
          onApprove: (_) async {},
          onReject: (_) async {},
          onEnd: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('654321'), findsOneWidget);
  });

  testWidgets('窄屏竖屏、横屏和 16:9 TV 均不溢出且热区足够', (tester) async {
    for (final size in const [
      Size(360, 800),
      Size(800, 360),
      Size(1280, 720),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        _host(
          TvAssistPanel(
            state: _state(
              size.width < 800
                  ? TvAssistPhase.waitingConfirm
                  : TvAssistPhase.connected,
            ),
            pairing: _pairing,
            pending: size.width < 800 ? const [_request] : const [],
            qrBuilder: (value) => const SizedBox(
              key: Key('injected-qr'),
              width: 180,
              height: 180,
            ),
            onRefresh: () async {},
            onCancel: () async {},
            onApprove: (_) async {},
            onReject: (_) async {},
            onEnd: () async {},
          ),
          size: size,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final panel = tester.getSize(find.byKey(const Key('tv-assist-panel')));
      expect(panel.width, lessThanOrEqualTo(size.width));
      final reject = find.byKey(const Key('tv-assist-reject'));
      if (reject.evaluate().isNotEmpty) {
        expect(tester.getSize(reject).height, greaterThanOrEqualTo(48));
      }
    }
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  });
}
