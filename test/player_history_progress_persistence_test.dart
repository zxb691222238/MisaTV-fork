import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_file_kv.dart';
import 'package:kniephos/services/viewer/legacy_sync_guard.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:kniephos/services/viewer/progress_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _siteA = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _siteB = SourceBean(key: 'siteB', name: '乙源', type: 1, api: '');

const _detailX = VodDetail(
  id: 'X',
  name: '合成剧X',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'https://raw.invalid/X1')],
  },
);

const _detailZ = VodDetail(
  id: 'Z',
  name: '合成剧Z',
  year: '2025',
  type: '电视剧',
  sourceKey: 'siteB',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '正片', url: 'https://raw.invalid/Z1')],
  },
);

Future<AppState> _makeApp({ViewerDurableKv? kv, bool secondary = false}) async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(),
    PySpiderService(),
    JarSpiderService(http: http),
  );
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final runtime = await ViewerMemberRuntime.bootstrap(
    store,
    kv: kv,
    secondaryWindow: secondary,
  );
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  app.history = store.loadHistory()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  app.historyTombstones = store.loadHistoryTombstones();
  return app;
}

Map<String, dynamic> _historyJson(
  String key,
  String name,
  int updatedAt,
  int positionMs, {
  String? url,
}) => {
  'key': key,
  'name': name,
  'updatedAt': updatedAt,
  'positionMs': positionMs,
  'durationMs': 900000,
  'url': ?url,
};

const _target = MediaTarget(
  source: SourceRef(
    profileId: ConfigProfileId('p1'),
    siteKey: 'siteA',
    vodId: 'X',
    sourceType: SourceType.cms,
  ),
  episode: EpisodeIdentity.regular(season: null, episode: 1),
);

class _FailKeyKv implements ViewerDurableKv {
  _FailKeyKv(this.inner, {this.failKey});
  final ViewerDurableKv inner;
  final String? failKey;

  @override
  String? read(String key) => inner.read(key);

  @override
  Future<bool> write(String key, String value) async {
    if (key == failKey) return false;
    return inner.write(key, value);
  }

  @override
  Future<bool> delete(String key) => inner.delete(key);

  @override
  List<String> keys() => inner.keys();

  @override
  Future<void> reload() => inner.reload();
}

class _HookKv implements ViewerDurableKv {
  _HookKv(this.inner);
  final ViewerDurableKv inner;
  Future<void> Function(String key, String value)? onWrite;

  @override
  String? read(String key) => inner.read(key);

  @override
  Future<bool> write(String key, String value) async {
    final hook = onWrite;
    if (hook != null) await hook(key, value);
    return inner.write(key, value);
  }

  @override
  Future<bool> delete(String key) => inner.delete(key);

  @override
  List<String> keys() => inner.keys();

  @override
  Future<void> reload() => inner.reload();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R2 真实存储入口与主子窗口数据保护', () {
    test('R2a 子窗旧快照只更新 X：主删 Y 加 Z 后重载 X 新进度、Y 不复活、Z 保留；队列不含地址请求头', () async {
      SharedPreferences.setMockInitialValues({
        LocalStore.kHistory: jsonEncode([
          _historyJson(
            'siteA|X',
            '合成剧X',
            100,
            1000,
            url: 'https://existing.invalid/X.mp4',
          ),
          _historyJson('siteB|Y', '合成剧Y', 90, 2000),
        ]),
      });
      final main = await _makeApp();
      final child = await _makeApp(secondary: true);
      final binding = await main.prepareStandalonePlaybackBinding(
        detail: _detailX,
        site: _siteA,
        flag: 'A',
        episodeIndex: 0,
        episodeName: '第1集',
        totalEpisodes: 1,
      );
      expect(binding, isNotNull);

      // 子窗打开（读到旧历史 X/Y），只记录 X 的进度事件。
      await child.recordHistory(
        detail: _detailX,
        site: _siteA,
        flag: 'A',
        episodeName: '第1集',
        episodeIndex: 0,
        url: 'https://media.invalid/secret.mp4?token=abc',
        rawUrl: 'https://raw.invalid/secret-play',
        headers: const {
          'Referer': 'https://ref.invalid/secret',
          'Cookie': 'sid=secret-cookie',
        },
        positionMs: 120000,
        durationMs: 900000,
        totalEpisodes: 1,
        viewerId: ViewerId(binding!.viewerId),
        viewerSessionId: binding.sessionId,
      );
      await child.updateHistoryProgress('siteA|X', 150000, 900000);

      // 待处理记录：独立队列条目不含整份历史、媒体地址、请求头或 Cookie。
      final queueKeys = main.viewerRuntime!.kv
          .keys()
          .where((k) => k.startsWith(kViewerQueuePrefix))
          .toList();
      expect(queueKeys, hasLength(2));
      for (final key in queueKeys) {
        final raw = main.viewerRuntime!.kv.read(key)!;
        expect(raw.contains('secret'), isFalse);
        expect(raw.contains('media.invalid'), isFalse);
        expect(raw.contains('raw.invalid'), isFalse);
        expect(raw.contains('Cookie'), isFalse);
        expect(raw.contains('headers'), isFalse);
        expect(raw.contains('"url"'), isFalse);
        expect(raw.length, lessThan(1500));
      }
      // 子窗队列写盘不触碰共享历史。
      final prefsBefore = await SharedPreferences.getInstance();
      expect(prefsBefore.getString(LocalStore.kHistory), contains('合成剧Y'));

      // 主窗：删除 Y、新增 Z。
      await main.removeHistory('siteB|Y');
      await main.recordHistory(
        detail: _detailZ,
        site: _siteB,
        flag: 'A',
        episodeName: '正片',
        episodeIndex: 0,
        url: 'https://media.invalid/Z.mp4',
        positionMs: 5000,
        durationMs: 600000,
        totalEpisodes: 1,
      );

      final out = await main.viewerRuntime!.processPending();
      expect(out.ran, isTrue);
      expect(out.persisted, isTrue);

      // 模拟重新加载（新进程/新 LocalStore 从持久化读）。
      final reloaded = await LocalStore.create();
      final items = reloaded.loadHistory();
      final byKey = {for (final h in items) h.key: h};
      expect(byKey.containsKey('siteB|Y'), isFalse, reason: 'Y 已删除不得复活');
      expect(
        reloaded.loadHistoryTombstones().deletedVersions.keys,
        contains('siteB|Y'),
      );
      expect(byKey['siteB|Z']?.positionMs, 5000, reason: 'Z 保留');
      expect(byKey['siteA|X']?.positionMs, 150000, reason: 'X 为新进度');
      expect(
        byKey['siteA|X']?.url,
        contains('existing.invalid/X.mp4'),
        reason: '增量进度不得用队列数据改写原历史地址',
      );
      expect(byKey['siteA|X']?.url, isNot(contains('secret.mp4')));
      expect(main.viewerRuntime!.storage.pendingQueue, isEmpty);
      expect(
        await child.viewerRuntime!.isEventAcked('c-${binding.sessionId}-1'),
        isTrue,
      );
      expect(
        await child.viewerRuntime!.isEventAcked('c-${binding.sessionId}-2'),
        isTrue,
      );
    });

    test('R2b 归属在打开时绑定：主切 B 后 A 晚回调只到 A；清空/撤权拒绝；重播恢复；B 不变', () async {
      SharedPreferences.setMockInitialValues({
        LocalStore.kHistory: jsonEncode([
          _historyJson('siteA|X', '合成剧X', 100, 1000),
        ]),
      });
      final main = await _makeApp();
      final runtime = main.viewerRuntime!;
      expect(
        await runtime.createMember(id: 'viewer-b', displayName: '成员 B'),
        isNotNull,
      );
      await runtime.authorizeMember(const ViewerId('viewer-b'));
      const b = ViewerId('viewer-b');
      // 主窗口 A 打开子窗（绑定 A 的会话）。
      final bindingA = await main.prepareStandalonePlaybackBinding(
        detail: _detailX,
        site: _siteA,
        flag: 'A',
        episodeIndex: 0,
        episodeName: '第1集',
        totalEpisodes: 1,
      );
      expect(bindingA, isNotNull);
      // 载荷生成与子窗初始化之间切到 B。
      expect(await main.switchViewerMember(b), isTrue);
      expect(main.activeViewerId, b);
      final child = await _makeApp(secondary: true);
      expect(child.viewerRuntime!.activeViewerId, b, reason: '子窗启动活动成员是 B');

      // B 自己的历史（同一条目）。
      await main.recordHistory(
        detail: _detailX,
        site: _siteA,
        flag: 'A',
        episodeName: '第1集',
        episodeIndex: 0,
        url: 'https://media.invalid/B.mp4',
        positionMs: 11111,
        durationMs: 900000,
        totalEpisodes: 1,
      );
      expect(
        (await LocalStore.create()).loadHistoryForViewer(b).single.positionMs,
        11111,
      );

      // A 的迟到回调（子窗此时活动成员显示为 B）。
      await child.recordHistory(
        detail: _detailX,
        site: _siteA,
        flag: 'A',
        episodeName: '第1集',
        episodeIndex: 0,
        url: 'https://media.invalid/A.mp4',
        positionMs: 200000,
        durationMs: 900000,
        totalEpisodes: 1,
        viewerId: ViewerId(bindingA!.viewerId),
        viewerSessionId: bindingA.sessionId,
      );
      await child.updateHistoryProgress('siteA|X', 220000, 900000);
      final out1 = await runtime.processPending();
      expect(out1.persisted, isTrue);
      expect(out1.accepted, 2);
      var store = await LocalStore.create();
      expect(
        store.loadHistoryForViewer(ViewerId.defaultMember).single.positionMs,
        220000,
      );
      expect(
        store.loadHistoryForViewer(b).single.positionMs,
        11111,
        reason: 'A 的迟到回调不得写到 B',
      );

      // 清空 A（主窗口切回 A 执行清空，再切到 B；旧会话晚到事件不写入）。
      expect(await main.switchViewerMember(ViewerId.defaultMember), isTrue);
      await main.clearHistory();
      await runtime.clearMainRecords(
        viewerId: ViewerId.defaultMember,
        actor: ViewerId.defaultMember,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      expect(await main.switchViewerMember(b), isTrue);
      await child.updateHistoryProgress('siteA|X', 230000, 900000);
      final outClear = await runtime.processPending();
      expect(outClear.accepted, 0);
      expect(outClear.ignored, greaterThanOrEqualTo(1));
      store = await LocalStore.create();
      expect(store.loadHistoryForViewer(ViewerId.defaultMember), isEmpty);
      expect(store.loadHistoryForViewer(b).single.positionMs, 11111);

      // 用户明确重播 A（仍在 A 的界面下打开）：清空后重新建立记录。
      expect(await main.switchViewerMember(ViewerId.defaultMember), isTrue);
      await main.recordHistory(
        detail: _detailX,
        site: _siteA,
        flag: 'A',
        episodeName: '第1集',
        episodeIndex: 0,
        url: 'https://media.invalid/A-replay.mp4',
        positionMs: 30000,
        durationMs: 900000,
        totalEpisodes: 1,
      );
      expect(await main.switchViewerMember(b), isTrue);
      store = await LocalStore.create();
      expect(
        store.loadHistoryForViewer(ViewerId.defaultMember).single.positionMs,
        30000,
      );
      expect(store.loadHistoryForViewer(b).single.positionMs, 11111);

      // 撤权 A：旧会话/迟到回调拒绝，A 保持重播值，B 不变。
      expect(await runtime.revokeMember(ViewerId.defaultMember), isTrue);
      await child.updateHistoryProgress('siteA|X', 240000, 900000);
      // 撤权后子窗口刷新共享状态时直接拒绝新入队（或主窗重放拒绝），
      // 两条路径都不得写入 A。
      expect(child.viewerRuntime!.storage.pendingQueue, isEmpty);
      final outRevoke = await runtime.processPending();
      expect(outRevoke.accepted, 0);
      store = await LocalStore.create();
      expect(
        store.loadHistoryForViewer(ViewerId.defaultMember).single.positionMs,
        30000,
      );
      expect(store.loadHistoryForViewer(b).single.positionMs, 11111);
    });

    test('R2c 并发提交/写失败/确认丢失/两端关闭只启主窗：持久化事件恰好生效一次且无通知可恢复', () async {
      // 1) 主窗确认第一条期间子窗提交第二条。
      {
        SharedPreferences.setMockInitialValues({});
        final dir = Directory.systemTemp.createTempSync('misa-r2c-a-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final mainKv = _HookKv(FileViewerKv(dir));
        final main = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: mainKv,
        );
        final session = await main.prepareMainSession(
          sessionId: 's-interleave',
          viewerId: ViewerId.defaultMember,
          target: _target,
          historyKey: 'siteA|X',
          meta: const {
            'name': '合成剧X',
            'episodeName': '第1集',
            'flag': 'A',
            'episodeIndex': '0',
          },
        );
        expect(session, isNotNull);
        final child = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
          secondaryWindow: true,
        );
        expect(
          (await child.enqueueChildProgress(
            session: session!,
            seq: 1,
            positionMs: 1000,
            durationMs: 900000,
            notify: false,
          )).accepted,
          isTrue,
        );
        var triggered = false;
        mainKv.onWrite = (key, value) async {
          if (key == kViewerStateKey && !triggered) {
            triggered = true;
            final late = await child.enqueueChildProgress(
              session: session,
              seq: 2,
              positionMs: 2000,
              durationMs: 900000,
              notify: false,
            );
            expect(late.accepted, isTrue);
          }
        };
        final out1 = await main.processPending();
        expect(triggered, isTrue);
        expect(out1.persisted, isTrue);
        expect(out1.accepted, 1);
        // 子窗第二条在确认第一条期间写入独立键，未被主窗确认删除覆盖。
        final fresh = FileViewerKv(dir);
        expect(
          fresh.keys().where((k) => k.startsWith(kViewerQueuePrefix)).length,
          1,
        );
        final out2 = await main.processPending();
        expect(out2.accepted, 1);
        expect(out2.ignored, 0, reason: '第二条恰好应用一次');
        final items = (await LocalStore.create()).loadHistoryForViewer(
          ViewerId.defaultMember,
        );
        expect(items.where((e) => e.key == 'siteA|X').length, 1);
        expect(items.single.positionMs, 2000);
        expect(main.storage.pendingQueue, isEmpty);
      }

      // 2) 状态写失败 / 确认丢失：未落盘不确认；重启主窗收敛且只生效一次。
      {
        SharedPreferences.setMockInitialValues({});
        final dir = Directory.systemTemp.createTempSync('misa-r2c-b-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final main = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        final session = await main.prepareMainSession(
          sessionId: 's-fail',
          viewerId: ViewerId.defaultMember,
          target: _target,
          historyKey: 'siteA|X',
          meta: const {'name': '合成剧X', 'episodeName': '第1集'},
        );
        final child = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
          secondaryWindow: true,
        );
        await child.enqueueChildProgress(
          session: session!,
          seq: 1,
          positionMs: 70000,
          durationMs: 900000,
          notify: false,
        );
        final failingAck = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: _FailKeyKv(FileViewerKv(dir), failKey: kViewerAckKey),
        );
        final lostAck = await failingAck.processPending();
        expect(lostAck.persisted, isFalse);
        expect(lostAck.reasons, contains('ackPersistFailed'));
        expect(await child.isEventAcked('c-s-fail-1'), isFalse);
        expect(
          FileViewerKv(dir)
              .keys()
              .where((k) => k.startsWith(kViewerQueuePrefix)),
          isNotEmpty,
        );
        // 只有主窗口重启（无子窗通知）：队列保留，重启后自动重放并确认。
        final restartedMain = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        final recovered = await restartedMain.processPending();
        expect(recovered.persisted, isTrue);
        expect(recovered.ignored, greaterThanOrEqualTo(1), reason: '重复重放幂等');
        expect(await child.isEventAcked('c-s-fail-1'), isTrue);
        final items = (await LocalStore.create()).loadHistoryForViewer(
          ViewerId.defaultMember,
        );
        expect(items.where((e) => e.key == 'siteA|X').length, 1);
        expect(items.single.positionMs, 70000);
        expect(restartedMain.storage.pendingQueue, isEmpty);
      }

      // 3) 状态写失败不确认；仅主窗口重启后恢复。
      {
        SharedPreferences.setMockInitialValues({});
        final dir = Directory.systemTemp.createTempSync('misa-r2c-c-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final main = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        final session = await main.prepareMainSession(
          sessionId: 's-statefail',
          viewerId: ViewerId.defaultMember,
          target: _target,
          historyKey: 'siteA|X',
          meta: const {'name': '合成剧X', 'episodeName': '第1集'},
        );
        final child = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
          secondaryWindow: true,
        );
        await child.enqueueChildProgress(
          session: session!,
          seq: 1,
          positionMs: 80000,
          durationMs: 900000,
          notify: false,
        );
        final failingState = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: _FailKeyKv(FileViewerKv(dir), failKey: kViewerStateKey),
        );
        final failed = await failingState.processPending();
        expect(failed.persisted, isFalse);
        expect(failed.reasons, contains('statePersistFailed'));
        expect(await child.isEventAcked('c-s-statefail-1'), isFalse);
        final restartedMain = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        final recovered = await restartedMain.processPending();
        expect(recovered.persisted, isTrue);
        expect(await child.isEventAcked('c-s-statefail-1'), isTrue);
        final items = (await LocalStore.create()).loadHistoryForViewer(
          ViewerId.defaultMember,
        );
        expect(items.where((e) => e.key == 'siteA|X').length, 1);
        expect(items.single.positionMs, 80000);
      }

      // 4) 两端同时关闭后只启动主窗（无任何外来通知）也能重放。
      {
        SharedPreferences.setMockInitialValues({});
        final dir = Directory.systemTemp.createTempSync('misa-r2c-d-');
        addTearDown(() => dir.deleteSync(recursive: true));
        var main = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        final session = await main.prepareMainSession(
          sessionId: 's-close',
          viewerId: ViewerId.defaultMember,
          target: _target,
          historyKey: 'siteA|X',
          meta: const {'name': '合成剧X', 'episodeName': '第1集'},
        );
        final child = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
          secondaryWindow: true,
        );
        await child.enqueueChildProgress(
          session: session!,
          seq: 1,
          positionMs: 90000,
          durationMs: 900000,
          notify: false,
        );
        // 丢弃两端对象（模拟进程关闭），只创建主窗口运行时。
        main = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        final out = await main.processPending();
        expect(out.accepted, 1);
        expect(out.persisted, isTrue);
        final items = (await LocalStore.create()).loadHistoryForViewer(
          ViewerId.defaultMember,
        );
        expect(items.single.positionMs, 90000);
        expect(
          FileViewerKv(dir)
              .keys()
              .where((k) => k.startsWith(kViewerQueuePrefix)),
          isEmpty,
        );
        expect(await child.isEventAcked('c-s-close-1'), isTrue);
      }

      // 5) 恢复失败不静默当空数据覆盖：损坏状态拒绝应用/确认并保留原键。
      {
        SharedPreferences.setMockInitialValues({});
        final dir = Directory.systemTemp.createTempSync('misa-r2c-e-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final kv = FileViewerKv(dir);
        await kv.write(kViewerStateKey, '{broken-json');
        final broken = await ViewerMemberRuntime.bootstrap(
          await LocalStore.create(),
          kv: FileViewerKv(dir),
        );
        expect(broken.loadFailed, isTrue);
        expect(broken.loadFailureReason, 'stateCorrupt');
        final out = await broken.processPending();
        expect(out.ran, isFalse);
        expect(out.persisted, isFalse);
        expect(out.reasons, contains('stateLoadFailed'));
        expect(FileViewerKv(dir).read(kViewerStateKey), '{broken-json');
      }
    });

    test('R2d 同步导入适配：旧包/缺配对/仅删除/撤销配对与 R→L 伪装记录校验（AppState 入口）', () async {
      SharedPreferences.setMockInitialValues({});
      final app = await _makeApp();
      final runtime = app.viewerRuntime!;
      const b = ViewerId('viewer-l');
      expect(
        await app.createViewerMember(id: b.value, displayName: 'L'),
        isNotNull,
      );
      await runtime.authorizeMember(b);
      expect(await app.switchViewerMember(b), isTrue);

      const t1 = MediaTarget(
        source: SourceRef(
          profileId: ConfigProfileId('p1'),
          siteKey: 'siteA',
          vodId: '100',
          sourceType: SourceType.cms,
        ),
        episode: EpisodeIdentity.regular(season: 1, episode: 1),
      );
      const t2 = MediaTarget(
        source: SourceRef(
          profileId: ConfigProfileId('p1'),
          siteKey: 'siteA',
          vodId: '200',
          sourceType: SourceType.cms,
        ),
        episode: EpisodeIdentity.regular(season: 1, episode: 2),
      );
      ProgressRecord rec(ViewerId viewer, MediaTarget target, int pos) =>
          ProgressRecord(
            viewerId: viewer,
            target: target,
            positionMs: pos,
            durationMs: 900000,
            recordGeneration: 0,
            lastSeq: 1,
            writerSessionId: 'remote-writer-${target.key}',
            updatedAtMs: 100,
            clearEpoch: 0,
          );

      // 老包（无成员/默认成员）：即使当前活动成员是 B，也不能落入 B。
      final legacyBundle = ViewerSyncBundle(
        viewerId: ViewerId.defaultMember,
        clearEpoch: 0,
        exportedAtMs: 5,
        records: [rec(ViewerId.defaultMember, t1, 5000)],
      );
      final wrongTarget = await app.importViewerSyncBundle(
        bundle: legacyBundle,
        localViewerId: b,
        pairedExplicitly: true,
      );
      expect(wrongTarget!.applied, isFalse);
      expect(wrongTarget.reasons, contains(MergeReason.wrongViewer));
      expect(runtime.service.stateOf(b).records.containsKey(t1.key), isFalse);

      // 本地恢复默认成员：只写入默认成员，不污染 B。
      final localRestore = await app.importViewerSyncBundle(
        bundle: legacyBundle,
        localViewerId: ViewerId.defaultMember,
        pairedExplicitly: true,
      );
      expect(localRestore!.applied, isTrue);
      expect(localRestore.appliedRecords, 1);
      expect(
        runtime.service
            .stateOf(ViewerId.defaultMember)
            .records[t1.key]!
            .positionMs,
        5000,
      );
      expect(runtime.service.stateOf(b).records.containsKey(t1.key), isFalse);

      // 缺配对远端包：保留待处理，不合并进 B/默认成员。
      final remoteBundle = ViewerSyncBundle(
        viewerId: const ViewerId('viewer-r'),
        clearEpoch: 0,
        exportedAtMs: 8,
        records: [rec(const ViewerId('viewer-r'), t1, 6000)],
      );
      final missingPairing = await app.importViewerSyncBundle(
        bundle: remoteBundle,
        localViewerId: b,
        pairedExplicitly: true,
        channel: BundleImportChannel.remoteReceive,
      );
      expect(missingPairing!.applied, isFalse);
      expect(missingPairing.pendingUnknown, isTrue);
      expect(runtime.service.stateOf(b).records.containsKey(t1.key), isFalse);

      // 显式配对 R → L：伪装为本地 L 的记录必须拒绝；真正属于 R 的记录映射到 L。
      final pairings = ViewerPairingRegistry([
        const ViewerPairing(
          pairingId: 'pair-1',
          localDeviceId: 'dev-l',
          localViewerId: b,
          remoteDeviceId: 'dev-r',
          remoteViewerId: ViewerId('viewer-r'),
        ),
      ]);
      final mixedBundle = ViewerSyncBundle(
        viewerId: const ViewerId('viewer-r'),
        clearEpoch: 0,
        exportedAtMs: 9,
        records: [rec(const ViewerId('viewer-r'), t1, 7000), rec(b, t2, 9999)],
      );
      final paired = await app.importViewerSyncBundle(
        bundle: mixedBundle,
        localViewerId: b,
        pairedExplicitly: true,
        pairings: pairings,
        localDeviceId: 'dev-l',
        remoteDeviceId: 'dev-r',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(paired!.applied, isTrue);
      expect(paired.appliedRecords, 1);
      expect(paired.rejectedRecords, 1);
      expect(paired.reasons, contains(MergeReason.wrongViewer));
      expect(runtime.service.stateOf(b).records[t1.key]!.positionMs, 7000);
      expect(runtime.service.stateOf(b).records.containsKey(t2.key), isFalse);

      // 撤销配对（空配对表）：不再接收，已有 L 状态不变化。
      final revoked = await app.importViewerSyncBundle(
        bundle: remoteBundle,
        localViewerId: b,
        pairedExplicitly: true,
        pairings: ViewerPairingRegistry(),
        localDeviceId: 'dev-l',
        remoteDeviceId: 'dev-r',
        channel: BundleImportChannel.remoteReceive,
      );
      expect(revoked!.applied, isFalse);
      expect(revoked.pendingUnknown, isTrue);
      expect(runtime.service.stateOf(b).records[t1.key]!.positionMs, 7000);

      // 仅删除包：只删目标成员，另一成员同目标保留。
      final realDelete = ViewerSyncBundle(
        viewerId: b,
        clearEpoch: 0,
        exportedAtMs: 10,
        tombstones: [
          RecordTombstone(
            targetKey: t1.key,
            recordGeneration: 1,
            deletedAtMs: 200,
            deletedBySessionId: 'remote-del',
            clearEpoch: 0,
          ),
        ],
      );
      final deleted = await app.importViewerSyncBundle(
        bundle: realDelete,
        localViewerId: b,
        pairedExplicitly: true,
      );
      expect(deleted!.applied, isTrue);
      expect(runtime.service.stateOf(b).records.containsKey(t1.key), isFalse);
      expect(
        runtime.service
            .stateOf(ViewerId.defaultMember)
            .records[t1.key]!
            .positionMs,
        5000,
        reason: '删除包按成员隔离，不影响默认成员同目标',
      );

      // 重启后决定仍在：新运行时从共享存储读回成员状态。
      final restarted = await _makeApp();
      expect(
        restarted.viewerRuntime!.service
            .stateOf(ViewerId.defaultMember)
            .records[t1.key]!
            .positionMs,
        5000,
      );
      expect(
        restarted.viewerRuntime!.service.stateOf(b).records.containsKey(t1.key),
        isFalse,
      );
    });
  });
}
