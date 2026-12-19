// MISA-06-02 A2：直播、EPG、字幕与播放推送都先在本机预览确认；
// 拒绝不覆盖旧配置；字幕只进入接收时确认的当前视频/剧集；儿童档案不能绕过。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/playback/tv_assist_action_router.dart';
import 'package:kniephos/services/tv_assist_host/tv_assist_session_host.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/tv_assist_page.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

class _MediaTarget implements TvAssistMediaTarget {
  String contextId = 'ctx-1';
  bool canAccept = true;
  final List<({String name, String content})> applied =
      <({String name, String content})>[];

  @override
  String get assistMediaContextId => contextId;

  @override
  String get assistMediaLabel => '测试剧 · 第 1 集';

  @override
  bool get assistCanAcceptSubtitle => canAccept;

  @override
  Future<TvAssistActionOutcome> assistApplySubtitle({
    required String name,
    required String content,
  }) async {
    applied.add((name: name, content: content));
    return TvAssistActionOutcome.done(message: '已在当前视频显示字幕：$name');
  }
}

Future<AppState> _startHost(WidgetTester tester, {required int port}) async {
  final app = await buildTestApp();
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
  // token 只用于动作，返回后由调用方用 requestId 区分。
  _tokens[port] = token;
  return app;
}

final Map<int, String> _tokens = <int, String>{};

Future<void> _submit(
  WidgetTester tester, {
  required int port,
  required String requestId,
  required String action,
  Map<String, dynamic> params = const {},
}) async {
  final token = _tokens[port]!;
  final response = await assistAction(
    tester,
    port: port,
    token: token,
    requestId: requestId,
    action: action,
    params: params,
  );
  expect(response['ok'], isTrue, reason: '$response');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TvAssistSessionHost.instance.debugResetForTest();
    TvAssistActionRouter.clearForTest();
    TvAssistLocalConfirmGuard.resetForTest();
    _tokens.clear();
  });
  tearDown(() async {
    await TvAssistSessionHost.instance.debugResetForTest();
    TvAssistActionRouter.clearForTest();
  });

  testWidgets('直播源先预览：拒绝不改配置，确认后才新增', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final lan = await lanIPv4(tester);
    final live = await serveText(tester, '''
#EXTM3U
#EXTINF:-1 tvg-name="频道A" group-title="默认",频道A
http://192.0.2.10:9/live-a.m3u8
#EXTINF:-1 tvg-name="频道B" group-title="默认",频道B
http://192.0.2.10:9/live-b.m3u8
''');
    addTearDown(() => live.close(force: true));
    final app = await _startHost(tester, port: port);
    expect(app.localLives, isEmpty);

    final url = 'http://$lan:${live.port}/live.m3u';
    await _submit(
      tester,
      port: port,
      requestId: 'live-reject-1',
      action: 'submitLive',
      params: {'url': url, 'name': '手机直播'},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.byKey(const Key('tv-assist-local-cancel')));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('tv-assist-local-confirm')).evaluate().isEmpty,
    );
    expect(TvAssistSessionHost.instance.isConnected, isTrue);
    expect(app.localLives, isEmpty);

    await _submit(
      tester,
      port: port,
      requestId: 'live-confirm-1',
      action: 'submitLive',
      params: {'url': url, 'name': '手机直播'},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.byKey(const Key('tv-assist-local-confirm')));
    await pumpUntil(tester, () => app.localLives.isNotEmpty);
    expect(app.localLives.single.name, '手机直播');
    expect(app.activeLiveKey, '手机直播|$url');
    await shutdownHost(tester, app: app);
  });

  testWidgets('EPG 预览与替换；取消保留原节目单', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final lan = await lanIPv4(tester);
    final epg = await serveText(tester, '''
<?xml version="1.0" encoding="UTF-8"?>
<tv>
  <channel id="c1"><display-name>频道A</display-name></channel>
  <programme start="20261219120000 +0800" stop="20261219130000 +0800" channel="c1">
    <title>节目一</title>
  </programme>
</tv>
''');
    addTearDown(() => epg.close(force: true));
    final app = await buildTestApp();
    await app.upsertLocalLive(
      const LiveBean(
        name: '本地直播',
        api: '',
        type: '0',
        url: 'http://192.0.2.10:9/live.m3u',
        epg: 'http://192.0.2.10:9/old.xml',
      ),
      activate: true,
    );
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
    _tokens[port] = token;

    final url = 'http://$lan:${epg.port}/epg.xml';
    await _submit(
      tester,
      port: port,
      requestId: 'epg-reject-1',
      action: 'submitEpg',
      params: {'url': url},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.byKey(const Key('tv-assist-local-cancel')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(app.activeLive!.epg, 'http://192.0.2.10:9/old.xml');

    await _submit(
      tester,
      port: port,
      requestId: 'epg-confirm-1',
      action: 'submitEpg',
      params: {'url': url},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.byKey(const Key('tv-assist-local-confirm')));
    await pumpUntil(tester, () => app.activeLive!.epg == url);
    await shutdownHost(tester, app: app);
  });

  testWidgets('字幕只应用到接收时的当前视频；拒绝与切集都不写入', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final target = _MediaTarget();
    TvAssistActionRouter.registerMedia(target);
    await _startHost(tester, port: port);

    const srt = '1\n00:00:01,000 --> 00:00:02,000\n你好\n';
    await _submit(
      tester,
      port: port,
      requestId: 'sub-reject-1',
      action: 'submitSubtitle',
      params: {'name': 'a.srt', 'content': srt},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.byKey(const Key('tv-assist-local-cancel')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(target.applied, isEmpty);

    await _submit(
      tester,
      port: port,
      requestId: 'sub-confirm-1',
      action: 'submitSubtitle',
      params: {'name': 'a.srt', 'content': srt},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.byKey(const Key('tv-assist-local-confirm')));
    await pumpUntil(tester, () => target.applied.isNotEmpty);
    expect(target.applied.single.name, 'a.srt');
    expect(target.applied.single.content, contains('你好'));

    await _submit(
      tester,
      port: port,
      requestId: 'sub-switch-1',
      action: 'submitSubtitle',
      params: {'name': 'b.srt', 'content': srt},
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    target.contextId = 'ctx-2';
    await tester.tap(find.byKey(const Key('tv-assist-local-confirm')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(target.applied.length, 1);
    await shutdownHost(tester);
  });

  testWidgets('播放推送必须本机确认；取消不打断当前播放', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final app = await buildTestApp();
    app.isPlayingSomething = true;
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
    _tokens[port] = token;
    await _submit(
      tester,
      port: port,
      requestId: 'push-1',
      action: 'pushPlayback',
      params: {
        'url': 'http://192.0.2.10:9/movie.mp4',
        'title': '手机影片',
        'positionMs': 0,
      },
    );
    await pumpUntil(
      tester,
      () => find
          .byKey(const Key('tv-assist-local-confirm'))
          .evaluate()
          .isNotEmpty,
    );
    expect(find.textContaining('中断'), findsOneWidget);
    await tester.tap(find.byKey(const Key('tv-assist-local-cancel')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TvAssistHostPage), findsOneWidget);
    await shutdownHost(tester);
  });

  testWidgets('儿童档案不能通过手机搜索、改配置或推送任意地址', (tester) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final port = await freeLoopbackPort(tester);
    final app = await buildTestApp();
    await app.createViewerMember(
      id: 'kid-1',
      displayName: '儿童',
      kind: ViewerKind.child,
      allowSearch: false,
    );
    await app.switchViewerMember(const ViewerId('kid-1'));
    final target = _MediaTarget();
    TvAssistActionRouter.registerMedia(target);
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

    for (final entry in <(String, String, Map<String, dynamic>)>[
      ('kid-search', 'search', const {'query': '动画'}),
      (
        'kid-live',
        'submitLive',
        const {'url': 'http://192.0.2.10:9/live.m3u', 'name': '儿童直播'},
      ),
      (
        'kid-push',
        'pushPlayback',
        const {'url': 'http://192.0.2.10:9/a.mp4', 'title': '任意地址'},
      ),
    ]) {
      final response = await assistAction(
        tester,
        port: port,
        token: token,
        requestId: entry.$1,
        action: entry.$2,
        params: entry.$3,
      );
      expect(response['ok'], isFalse, reason: '$response');
      expect(response['reason'], 'unauthorized');
    }
    expect(find.byKey(const Key('tv-assist-local-confirm')), findsNothing);
    await shutdownHost(tester);
  });
}
