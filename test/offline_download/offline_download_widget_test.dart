import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_identity.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:kniephos/ui/pages/video_downloads_page.dart';
import 'package:kniephos/ui/widgets/offline_download/offline_record_tile.dart';
import 'package:kniephos/ui/widgets/offline_download/prefetch_controls.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 页面刷新包含真实文件 IO；在测试的假异步环境中用多轮 runAsync + pump
/// 推进流事件，直到 [until] 满足或达到上限。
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

void main() {
  group('预取与清理策略控件', () {
    testWidgets('切换预取模式、仅 Wi-Fi、空间/流量上限与自动清理开关', (tester) async {
      var settings = const DownloadSettings();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: Column(
                  children: [
                    PrefetchControls(
                      settings: settings.prefetch,
                      onChanged: (next) => setState(
                        () => settings = settings.copyWith(prefetch: next),
                      ),
                    ),
                    DownloadPolicyControls(
                      settings: settings,
                      onChanged: (next) => setState(() => settings = next),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('关闭'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('prefetch-mode-next')));
      await tester.pump();
      expect(settings.prefetch.mode, PrefetchMode.next);

      await tester.tap(find.byKey(const ValueKey('prefetch-wifi-only')));
      await tester.pump();
      expect(settings.prefetch.wifiOnly, isFalse);

      final spaceSlider = tester.widget<Slider>(
        find.byKey(const ValueKey('prefetch-space-limit')),
      );
      spaceSlider.onChanged!(1024);
      await tester.pump();
      expect(settings.prefetch.spaceLimitMb, 1024);

      final trafficSlider = tester.widget<Slider>(
        find.byKey(const ValueKey('prefetch-traffic-limit')),
      );
      trafficSlider.onChanged!(320);
      await tester.pump();
      expect(settings.prefetch.trafficLimitMb, 320);

      await tester.tap(
        find.byKey(const ValueKey('download-auto-clean-watched')),
      );
      await tester.pump();
      expect(settings.autoCleanWatched, isTrue);

      final quotaSlider = tester.widget<Slider>(
        find.byKey(const ValueKey('download-cache-quota')),
      );
      quotaSlider.onChanged!(2048);
      await tester.pump();
      expect(settings.cacheQuotaMb, 2048);
    });
  });

  group('下载记录卡片', () {
    testWidgets('展示校验/资源类别/保留/失败说明与离线播放回调', (tester) async {
      final record = VideoDownloadRecord(
        id: 'r1',
        title: '第17集',
        url: '',
        sourceUrl: '',
        status: VideoDownloadStatus.completed,
        verification: DownloadVerification.verified,
        resourceKind: DownloadResourceKind.offlineCopy,
        retained: true,
        memberId: 'm1',
        ownership: DownloadOwnership.member,
        scopeKind: 'subscription',
        subscriptionId: 'sub1',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        versionId: 'v1',
        filePath: '/tmp/ep17.mp4',
        receivedBytes: 1024,
        totalBytes: 1024,
      );
      var played = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: OfflineRecordTile(
                record: record,
                onPlayOffline: () => played++,
              ),
            ),
          ),
        ),
      );
      expect(find.text('第17集'), findsOneWidget);
      expect(find.textContaining('S-E17'), findsOneWidget);
      expect(find.textContaining('已校验'), findsOneWidget);
      expect(find.textContaining('离线副本'), findsOneWidget);
      expect(find.text('保留'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('offline-play-r1')));
      await tester.pump();
      expect(played, 1);

      final failed = VideoDownloadRecord(
        id: 'r2',
        title: '失败集',
        url: 'https://a.example.com/x.mp4',
        sourceUrl: 'https://a.example.com/x.mp4',
        status: VideoDownloadStatus.failed,
        failureCode: DownloadFailureCode.needsLogin,
        error: '需要重新登录',
        memberId: 'm1',
        ownership: DownloadOwnership.member,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: OfflineRecordTile(record: failed)),
        ),
      );
      expect(find.textContaining('需要登录'), findsOneWidget);

      final legacy = VideoDownloadRecord(
        id: 'r3',
        title: '旧任务',
        url: 'https://a.example.com/old.mp4',
        sourceUrl: 'https://a.example.com/old.mp4',
        status: VideoDownloadStatus.paused,
        ownership: DownloadOwnership.legacyUnowned,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: OfflineRecordTile(record: legacy)),
        ),
      );
      expect(find.text('旧任务'), findsWidgets);
    });
  });

  group('下载管理页（注入 manager / 缓存 / 播放回调）', () {
    late Directory root;
    late Directory cacheDir;
    late LocalStore store;
    late VideoDownloadManager manager;
    late StreamDiskCache cache;
    late File offlineFile;
    late String offlineRecordId;
    late String legacyRecordId;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('misa_page_root_');
      cacheDir = await Directory.systemTemp.createTemp('misa_page_cache_');
      SharedPreferences.setMockInitialValues({});
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
      store = await LocalStore.create();
      final downloads = Directory(p.join(root.path, 'downloads'));
      await downloads.create(recursive: true);
      offlineFile = File(p.join(downloads.path, 'ep17.mp4'));
      final bytes = List<int>.generate(32, (i) => i + 1);
      await offlineFile.writeAsBytes(bytes);
      final record = VideoDownloadRecord(
        id: 'owned-17',
        title: '第17集 离线',
        url: '',
        sourceUrl: '',
        status: VideoDownloadStatus.completed,
        verification: DownloadVerification.verified,
        contentSha256: sha256Hex(bytes),
        verifiedBytes: bytes.length,
        resourceKind: DownloadResourceKind.offlineCopy,
        memberId: 'm1',
        ownership: DownloadOwnership.member,
        scopeKind: 'subscription',
        subscriptionId: 'sub1',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        versionId: 'v1',
        filePath: offlineFile.path,
        directory: downloads.path,
        receivedBytes: bytes.length,
        totalBytes: bytes.length,
        persistSource: false,
        createdAt: 10,
        updatedAt: 10,
      );
      offlineRecordId = record.id;
      final legacy = VideoDownloadRecord(
        id: 'legacy-1',
        title: '旧任务 未归属',
        url: 'https://a.example.com/old.mp4',
        sourceUrl: 'https://a.example.com/old.mp4',
        status: VideoDownloadStatus.paused,
        ownership: DownloadOwnership.legacyUnowned,
        createdAt: 5,
        updatedAt: 5,
      );
      legacyRecordId = legacy.id;
      await store.saveVideoDownloadRecords([record, legacy]);
      manager = VideoDownloadManager(store)..loadIfNeeded();
      cache = StreamDiskCache(
        dir: cacheDir.path,
        enabled: () => true,
        limitMb: () => 1024,
      );
    });

    tearDown(() async {
      manager.dispose();
      await LocalRelay.instance.stop();
      try {
        await root.delete(recursive: true);
      } catch (_) {}
      try {
        await cacheDir.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets('展示离线副本/旧任务/剩余空间/策略，儿童看不到未归属旧任务', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: VideoDownloadsPage(
            manager: manager,
            memberId: 'm1',
            isChild: false,
            freeSpaceProvider: (dir) async => 987654321,
            cache: cache,
            settingsStore: DownloadSettingsStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _settleRealIo(
        tester,
        until: () => find.textContaining('剩余 942 MB').evaluate().isNotEmpty,
      );
      expect(find.text('离线副本'), findsOneWidget);
      expect(find.text('第17集 离线'), findsOneWidget);
      expect(find.textContaining('S-E17'), findsOneWidget);
      expect(find.textContaining('已校验'), findsOneWidget);
      expect(find.text('未归属的旧任务'), findsOneWidget);
      expect(find.text('旧任务 未归属'), findsOneWidget);
      expect(find.textContaining('剩余 942 MB'), findsWidgets);
      expect(find.textContaining('预取关闭'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('download-policy-expansion')),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('缓存保留与连播预取策略'), findsOneWidget);
      expect(find.textContaining('预取：关闭'), findsOneWidget);

      // 儿童视图不展示未归属旧任务。
      await tester.pumpWidget(
        MaterialApp(
          home: VideoDownloadsPage(
            key: const ValueKey('page-child-view'),
            manager: manager,
            memberId: 'm1',
            isChild: true,
            freeSpaceProvider: (dir) async => 987654321,
            cache: cache,
            settingsStore: DownloadSettingsStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _settleRealIo(tester, maxCycles: 20);
      expect(find.text('第17集 离线'), findsOneWidget);
      expect(find.text('未归属的旧任务'), findsNothing);
      expect(find.text('旧任务 未归属'), findsNothing);
    });

    testWidgets('点离线播放传递稳定身份与受控资源引用；无入口时不回退公网', (tester) async {
      OfflinePlaybackRequest? captured;
      await tester.pumpWidget(
        MaterialApp(
          home: VideoDownloadsPage(
            manager: manager,
            memberId: 'm1',
            isChild: false,
            freeSpaceProvider: (dir) async => 1000000000,
            cache: cache,
            settingsStore: DownloadSettingsStore(),
            playbackOpener: (context, request) async {
              captured = request;
              return const OfflinePlaybackOpenResult(
                status: OfflinePlaybackStatus.opened,
                sessionId: 's1',
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _settleRealIo(tester, maxCycles: 15);
      await tester.tap(find.byKey(ValueKey('offline-play-$offlineRecordId')));
      await _settleRealIo(tester, until: () => captured != null);
      expect(captured, isNotNull);
      expect(captured!.memberId, 'm1');
      expect(captured!.scopeKind, 'subscription');
      expect(captured!.subscriptionId, 'sub1');
      expect(captured!.workId, 'sourceA|vod1');
      expect(captured!.episodeToken, 'S-E17');
      expect(captured!.versionId, 'v1');
      expect(captured!.resourceRef, offlineRecordId);
      expect(captured!.sourceKind, 'download');
      expect(captured!.allowRecord, isTrue);
      expect(captured!.allowReport, isTrue);
      expect(find.text('正在打开离线播放'), findsOneWidget);

      // 未接入播放入口时明确提示，不跳到公网地址。
      await tester.pumpWidget(
        MaterialApp(
          home: VideoDownloadsPage(
            manager: manager,
            memberId: 'm1',
            isChild: false,
            freeSpaceProvider: (dir) async => 1000000000,
            cache: cache,
            settingsStore: DownloadSettingsStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('offline-play-$offlineRecordId')));
      await tester.pumpAndSettle();
      expect(find.text('离线播放入口尚未接入，无法打开本地文件'), findsOneWidget);
    });

    testWidgets('旧任务可认领到当前成员；缓存条目可保留/转离线并登记记录', (tester) async {
      final key = StreamDiskCache.keyOf('https://a.example.com/complete.mp4');
      final bytes = List<int>.generate(48, (i) => (i * 3) % 251);
      await tester.runAsync(() async {
        final writer = await cache.open(
          key,
          contentType: 'video/mp4',
          length: bytes.length,
          persistable: true,
          wholeResource: true,
        );
        writer!.add(bytes);
        await writer.commit();
        expect(writer.committed, isTrue);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: VideoDownloadsPage(
            manager: manager,
            memberId: 'm1',
            isChild: false,
            freeSpaceProvider: (dir) async => 1000000000,
            cache: cache,
            settingsStore: DownloadSettingsStore(),
            identityForEntry: (entry) => DownloadRequestIdentity(
              memberId: 'm1',
              scopeKind: 'subscription',
              subscriptionId: 'sub1',
              workId: 'sourceA|vod1',
              episodeToken: 'S-E17',
              versionId: 'v1',
              sourceKey: 'sourceA',
              vodId: 'vod1',
              provider: 'test',
            ),
            titleForEntry: (entry) => '缓存-第17集',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _settleRealIo(
        tester,
        until: () =>
            find.byKey(ValueKey('cache-convert-$key')).evaluate().isNotEmpty,
      );
      if (find.byKey(ValueKey('cache-convert-$key')).evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          find.byKey(ValueKey('cache-convert-$key')),
          240,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await tester.ensureVisible(find.byKey(ValueKey('cache-convert-$key')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('cache-entry-$key')), findsOneWidget);
      expect(find.byKey(ValueKey('cache-convert-$key')), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('cache-convert-$key')));
      await _settleRealIo(
        tester,
        until: () => manager.records.any(
          (r) =>
              r.resourceKind == DownloadResourceKind.offlineCopy &&
              r.title.startsWith('缓存-'),
        ),
      );
      final converted = manager.records.where(
        (r) =>
            r.resourceKind == DownloadResourceKind.offlineCopy &&
            r.title.startsWith('缓存-'),
      );
      expect(converted, hasLength(1));
      final record = converted.single;
      expect(record.status, VideoDownloadStatus.completed);
      expect(record.verification, DownloadVerification.verified);
      expect(record.contentSha256, sha256Hex(bytes));
      final onDisk = await tester.runAsync(
        () => File(record.filePath).readAsBytes(),
      );
      expect(onDisk, bytes);
      expect(cache.isRetained(key), isTrue);

      // 认领旧任务。
      if (find
          .byKey(ValueKey('offline-menu-$legacyRecordId'))
          .evaluate()
          .isEmpty) {
        await tester.scrollUntilVisible(
          find.byKey(ValueKey('offline-menu-$legacyRecordId')),
          -240,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await tester.ensureVisible(
        find.byKey(ValueKey('offline-menu-$legacyRecordId')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('offline-menu-$legacyRecordId')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('认领到当前成员'));
      await _settleRealIo(
        tester,
        until: () =>
            manager.byId(legacyRecordId)?.ownership == DownloadOwnership.member,
      );
      final claimed = manager.byId(legacyRecordId)!;
      expect(claimed.ownership, DownloadOwnership.member);
      expect(claimed.memberId, 'm1');
    });
  });
}
