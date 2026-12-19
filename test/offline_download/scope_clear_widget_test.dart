import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:kniephos/ui/pages/video_downloads_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _settleRealIo(
  WidgetTester tester, {
  bool Function()? until,
  int maxCycles = 60,
}) async {
  for (var i = 0; i < maxCycles; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (until != null && until()) break;
  }
  await tester.pumpAndSettle();
}

VideoDownloadRecord _rec({
  required String id,
  required String title,
  required String member,
  required String filePath,
  required String dir,
  required List<int> bytes,
  bool retained = false,
  VideoDownloadStatus status = VideoDownloadStatus.completed,
  DownloadVerification verification = DownloadVerification.verified,
  DownloadFailureCode failureCode = DownloadFailureCode.none,
  String error = '',
  DownloadOwnership ownership = DownloadOwnership.member,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
}) => VideoDownloadRecord(
  id: id,
  title: title,
  url: 'https://a.example.com/$id.mp4',
  sourceUrl: 'https://a.example.com/$id.mp4',
  status: status,
  verification: verification,
  contentSha256: verification == DownloadVerification.verified
      ? sha256Hex(bytes)
      : '',
  verifiedBytes: verification == DownloadVerification.verified
      ? bytes.length
      : 0,
  resourceKind: kind,
  memberId: member,
  ownership: ownership,
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: 'sourceA|vod1',
  episodeToken: 'S-E17',
  versionId: 'v1',
  retained: retained,
  failureCode: failureCode,
  error: error,
  filePath: filePath,
  directory: dir,
  receivedBytes: bytes.length,
  totalBytes: bytes.length,
  persistSource: false,
  createdAt: 10,
  updatedAt: 10,
);

class _PageFx {
  _PageFx({
    required this.root,
    required this.downloads,
    required this.store,
    required this.manager,
    required this.cache,
    required this.files,
    required this.state,
  });

  final Directory root;
  final Directory downloads;
  final LocalStore store;
  final VideoDownloadManager manager;
  final StreamDiskCache cache;
  final Map<String, File> files;
  final _PageState state;

  Future<void> dispose() async {
    manager.dispose();
    await LocalRelay.instance.stop();
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }
}

class _PageState {
  String current = 'jia';
  bool allow = true;
  final Set<String> inUse = <String>{};
}

Future<_PageFx> _buildPageFx({bool withRepair = false}) async {
  SharedPreferences.setMockInitialValues({});
  final root = await Directory.systemTemp.createTemp('misa_page_scope_');
  final downloads = Directory(p.join(root.path, 'downloads'));
  await downloads.create(recursive: true);
  await LocalRelay.instance.stop();
  await LocalRelay.instance.start(
    fileRoot: root.path,
    driveTokens: () => {},
    rules: () => [],
    purifyEnabled: () => false,
    cacheDir: () => root.path,
    cacheEnabled: () => false,
  );
  final state = _PageState();
  final files = <String, File>{};
  Future<List<int>> write(String id, String name, int seed) async {
    final data = List<int>.generate(100 + seed, (i) => (i + seed) % 251);
    final file = File(p.join(downloads.path, name));
    await file.writeAsBytes(data);
    files[id] = file;
    return data;
  }

  final normalBytes = await write('jia-normal', 'jia_normal.mp4', 1);
  final retainedBytes = await write('jia-retained', 'jia_retained.mp4', 2);
  final playingBytes = await write('jia-playing', 'jia_playing.mp4', 3);
  final yiBytes = await write('yi-done', 'yi_done.mp4', 4);
  final legacyBytes = await write('legacy', 'legacy.mp4', 5);
  final badBytes = await write('jia-bad', 'jia_bad.mp4', 6);
  await File(p.join(downloads.path, 'orphan.mp4'))
      .writeAsBytes(List<int>.filled(40, 7));
  state.inUse.add(files['jia-playing']!.path);

  final records = <VideoDownloadRecord>[
    _rec(
      id: 'jia-normal',
      title: '甲-普通',
      member: 'jia',
      filePath: files['jia-normal']!.path,
      dir: downloads.path,
      bytes: normalBytes,
    ),
    _rec(
      id: 'jia-retained',
      title: '甲-保留',
      member: 'jia',
      filePath: files['jia-retained']!.path,
      dir: downloads.path,
      bytes: retainedBytes,
      retained: true,
    ),
    _rec(
      id: 'jia-playing',
      title: '甲-在播',
      member: 'jia',
      filePath: files['jia-playing']!.path,
      dir: downloads.path,
      bytes: playingBytes,
    ),
    _rec(
      id: 'yi-done',
      title: '乙-已完成',
      member: 'yi',
      filePath: files['yi-done']!.path,
      dir: downloads.path,
      bytes: yiBytes,
    ),
    _rec(
      id: 'legacy',
      title: '旧任务 未归属',
      member: '',
      filePath: files['legacy']!.path,
      dir: downloads.path,
      bytes: legacyBytes,
      status: VideoDownloadStatus.paused,
      verification: DownloadVerification.unverified,
      ownership: DownloadOwnership.legacyUnowned,
      kind: DownloadResourceKind.legacyUnknown,
    ),
  ];
  if (withRepair) {
    records.add(
      _rec(
        id: 'jia-bad',
        title: '甲-损坏',
        member: 'jia',
        filePath: files['jia-bad']!.path,
        dir: downloads.path,
        bytes: badBytes,
        verification: DownloadVerification.failed,
        failureCode: DownloadFailureCode.verificationFailed,
        error: '文件内容与校验摘要不一致（可能被替换或篡改），请修复或重新下载',
      ),
    );
  }
  final store = await LocalStore.create();
  await store.saveVideoDownloadRecords(records);
  final manager = VideoDownloadManager(
    store,
    currentMemberIdProvider: () => state.current,
    allowsDownloadOperationProvider: (_) => state.allow,
    inUsePathsProvider: () => Set<String>.from(state.inUse),
    managedRootsProvider: () => [downloads.path],
    settingsStore: DownloadSettingsStore(),
  )..loadIfNeeded();
  final cache = StreamDiskCache(
    dir: root.path,
    enabled: () => true,
    limitMb: () => 1024,
  );
  return _PageFx(
    root: root,
    downloads: downloads,
    store: store,
    manager: manager,
    cache: cache,
    files: files,
    state: state,
  );
}

Future<void> _pumpPage(
  WidgetTester tester,
  _PageFx fx, {
  String memberId = 'jia',
  bool isChild = false,
  Key? pageKey,
  bool Function()? until,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: VideoDownloadsPage(
        key: pageKey,
        manager: fx.manager,
        memberId: memberId,
        isChild: isChild,
        freeSpaceProvider: (dir) async => 987654321,
        cache: fx.cache,
        settingsStore: DownloadSettingsStore(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _settleRealIo(
    tester,
    until:
        until ??
        () => find
            .byKey(const ValueKey('downloads-bulk-menu'))
            .evaluate()
            .isNotEmpty,
    maxCycles: 60,
  );
}

Future<void> _openBulkDeleteDialog(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('downloads-bulk-menu')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('downloads-bulk-delete')));
  await _settleRealIo(
    tester,
    until: () => find.byType(AlertDialog).evaluate().isNotEmpty,
  );
}

void main() {
  testWidgets('批量删除确认框显示数量/范围/预计字节/跳过原因；取消不删，确认仅删本档案可删副本', (tester) async {
    final fx = (await tester.runAsync(_buildPageFx))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    await _pumpPage(tester, fx);
    expect(find.text('甲-普通'), findsOneWidget);
    // 其他档案的标题不在当前页面显示。
    expect(find.text('乙-已完成'), findsNothing);

    await _openBulkDeleteDialog(tester);
    expect(find.text('删除本档案可清理副本'), findsOneWidget);
    expect(find.textContaining('范围：本档案全部下载（仅当前档案）'), findsOneWidget);
    expect(find.textContaining('可清理副本：1 个，预计释放'), findsOneWidget);
    expect(find.textContaining('包含：甲-普通'), findsOneWidget);
    expect(find.textContaining('将跳过：'), findsOneWidget);
    expect(find.textContaining('保留项 1 个'), findsOneWidget);
    expect(find.textContaining('正在播放/占用 1 个'), findsOneWidget);
    expect(find.textContaining('其他档案 1 个'), findsOneWidget);
    expect(find.textContaining('未归属旧任务 1 个'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(fx.files['jia-normal']!.existsSync(), isTrue);
    expect(fx.manager.byId('jia-normal'), isNotNull);

    await _openBulkDeleteDialog(tester);
    await tester.tap(find.byKey(const ValueKey('scope-clear-confirm')));
    await _settleRealIo(
      tester,
      until: () => fx.manager.byId('jia-normal') == null,
    );
    expect(fx.files['jia-normal']!.existsSync(), isFalse);
    expect(fx.manager.byId('jia-normal'), isNull);
    expect(fx.files['jia-retained']!.existsSync(), isTrue);
    expect(fx.files['jia-playing']!.existsSync(), isTrue);
    expect(fx.files['yi-done']!.existsSync(), isTrue);
    expect(fx.files['legacy']!.existsSync(), isTrue);
    expect(fx.manager.byId('jia-retained')?.retained, isTrue);
    expect(fx.manager.byId('yi-done'), isNotNull);
    expect(find.textContaining('已删除 1 个本档案副本'), findsWidgets);
  });

  testWidgets('确认框打开后切档：执行被拒绝且不删文件', (tester) async {
    final fx = (await tester.runAsync(_buildPageFx))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    await _pumpPage(tester, fx);
    await _openBulkDeleteDialog(tester);
    expect(find.text('删除本档案可清理副本'), findsOneWidget);
    fx.state.current = 'yi';
    await tester.tap(find.byKey(const ValueKey('scope-clear-confirm')));
    await _settleRealIo(tester, maxCycles: 15);
    expect(fx.files['jia-normal']!.existsSync(), isTrue);
    expect(fx.manager.byId('jia-normal'), isNotNull);
    expect(find.textContaining('确认期间档案已切换，已拒绝本次清理请求'), findsWidgets);
  });

  testWidgets('儿童不展示未登记文件与旧任务；损坏副本显示修复入口并可触发修复', (tester) async {
    final fx = (await tester.runAsync(() => _buildPageFx(withRepair: true)))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    await _pumpPage(tester, fx, memberId: 'jia', isChild: true);
    expect(find.text('下载目录中的其他文件'), findsNothing);
    expect(find.text('未归属的旧任务'), findsNothing);
    expect(
      find.byKey(const ValueKey('offline-repair-jia-bad')),
      findsOneWidget,
    );

    // 触发修复：先清除损坏副本并重置记录，再按来源刷新重新下载（这里来源失败）。
    fx.manager.sourceRefresh = (request) async =>
        const OfflineSourceRefreshResult(
          url: '',
          failureCode: 'sourceUnavailable',
          message: '来源暂不可用',
        );
    await tester.tap(find.byKey(const ValueKey('offline-repair-jia-bad')));
    await _settleRealIo(
      tester,
      until: () =>
          fx.manager.byId('jia-bad')?.failureCode ==
          DownloadFailureCode.sourceUnavailable,
    );
    expect(find.textContaining('已清除损坏副本，正在重新下载'), findsWidgets);
    final repaired = fx.manager.byId('jia-bad')!;
    expect(repaired.failureCode, DownloadFailureCode.sourceUnavailable);
    expect(fx.files['jia-bad']!.existsSync(), isFalse);

    // 成人视图能看到未登记文件分区与旧任务。
    await _pumpPage(
      tester,
      fx,
      memberId: 'jia',
      isChild: false,
      pageKey: const ValueKey('adult-page'),
    );
    await _settleRealIo(tester, maxCycles: 25);
    await tester.scrollUntilVisible(
      find.text('下载目录中的其他文件'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('下载目录中的其他文件'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('未归属的旧任务'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('未归属的旧任务'), findsOneWidget);
  });
}
