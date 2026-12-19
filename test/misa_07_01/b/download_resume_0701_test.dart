// MISA-07-01 B2 定向测试：下载列表按成员/作品/集数/版本找回续播位置。
//
// 验证页面传给播放入口的请求带回收到的保存位置，身份不完整/跨成员/跨版本
// 不会借用其他进度；不跑全量回归。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/playback/playback_progress.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:kniephos/ui/pages/video_downloads_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _settle(
  WidgetTester tester, {
  bool Function()? until,
  int cycles = 50,
}) async {
  for (var i = 0; i < cycles; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (until != null && until()) break;
  }
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('按成员/作品/集数/版本精确找回；不完整身份从头，不借用别集进度', () async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final store = await LocalStore.create();
    final manager = VideoDownloadManager(store);
    addTearDown(manager.dispose);
    final key = playbackProgressKey(
      query: const PlaybackProgressQuery(
        memberId: 'm1',
        scopeKind: 'subscription',
        subscriptionId: 'sub1',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        versionId: 'v1',
      ),
    ).key;
    final saved = await EpisodeWatchStateStore(
      store,
      viewerId: const ViewerId('m1'),
    ).recordProgress(key: key, positionMs: 120000, durationMs: 2400000);
    expect(saved, isTrue);

    VideoDownloadRecord record({
      String memberId = 'm1',
      DownloadOwnership ownership = DownloadOwnership.member,
      String scopeKind = 'subscription',
      String subscriptionId = 'sub1',
      String workId = 'sourceA|vod1',
      String episodeToken = 'S-E17',
      String? versionId = 'v1',
      String mediaScopeId = '',
    }) => VideoDownloadRecord(
      id: 'r1',
      title: '第17集',
      url: '',
      sourceUrl: '',
      status: VideoDownloadStatus.completed,
      verification: DownloadVerification.verified,
      resourceKind: DownloadResourceKind.offlineCopy,
      memberId: memberId,
      ownership: ownership,
      scopeKind: scopeKind,
      subscriptionId: subscriptionId,
      mediaScopeId: mediaScopeId,
      workId: workId,
      episodeToken: episodeToken,
      versionId: versionId,
    );

    // 同成员、同作品、同集、同版本：取回保存位置。
    final hit = manager.resolveOfflinePlaybackStart(record(), memberId: 'm1');
    expect(hit.startPositionMs, 120000);
    expect(hit.resumeMode, 'resume');

    // 另一成员：不借用。
    final otherMember = manager.resolveOfflinePlaybackStart(
      record(),
      memberId: 'm2',
    );
    expect(otherMember.startPositionMs, 0);
    expect(otherMember.resumeMode, 'fromStart');
    final mismatchedOwner = manager.resolveOfflinePlaybackStart(
      record(memberId: 'm2'),
      memberId: 'm1',
    );
    expect(mismatchedOwner.resumeMode, 'fromStart');

    // 另一版本 / 另一集 / 另一作品：不借用。
    expect(
      manager
          .resolveOfflinePlaybackStart(record(versionId: 'v2'), memberId: 'm1')
          .startPositionMs,
      0,
    );
    expect(
      manager
          .resolveOfflinePlaybackStart(
            record(episodeToken: 'S-E16'),
            memberId: 'm1',
          )
          .startPositionMs,
      0,
    );
    expect(
      manager
          .resolveOfflinePlaybackStart(
            record(workId: 'sourceA|vod2'),
            memberId: 'm1',
          )
          .startPositionMs,
      0,
    );
    // 另一订阅档案：不借用。
    expect(
      manager
          .resolveOfflinePlaybackStart(
            record(subscriptionId: 'sub2'),
            memberId: 'm1',
          )
          .startPositionMs,
      0,
    );

    // 身份不完整/旧任务：fromStart，不从别的作品/集借用。
    final legacy = manager.resolveOfflinePlaybackStart(
      record(workId: '', episodeToken: ''),
      memberId: 'm1',
    );
    expect(legacy.startPositionMs, 0);
    expect(legacy.resumeMode, 'fromStart');
    final unowned = manager.resolveOfflinePlaybackStart(
      record(ownership: DownloadOwnership.legacyUnowned),
      memberId: 'm1',
    );
    expect(unowned.resumeMode, 'fromStart');

    // 媒体库范围按 library:<id>:<stable> 作品键同样生效。
    final libraryKey = playbackProgressKey(
      query: const PlaybackProgressQuery(
        memberId: 'm1',
        scopeKind: 'mediaLibrary',
        mediaScopeId: 'lib1',
        workId: 'library:lib1:item-9',
        episodeToken: 'S-E1',
      ),
    ).key;
    await EpisodeWatchStateStore(
      store,
      viewerId: const ViewerId('m1'),
    ).recordProgress(key: libraryKey, positionMs: 45000, durationMs: 600000);
    final library = manager.resolveOfflinePlaybackStart(
      record(
        scopeKind: 'mediaLibrary',
        subscriptionId: '',
        mediaScopeId: 'lib1',
        workId: 'library:lib1:item-9',
        episodeToken: 'S-E1',
        versionId: null,
      ),
      memberId: 'm1',
    );
    expect(library.startPositionMs, 45000);
    expect(library.resumeMode, 'resume');
  });

  testWidgets('下载页点离线播放把找回的续播位置交给播放入口', (tester) async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final root = Directory.systemTemp.createTempSync('misa0701-resume-');
    final cacheDir = Directory.systemTemp.createTempSync('misa0701-cache-');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
      try {
        cacheDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.runAsync(() async {
      await LocalRelay.instance.stop();
      await LocalRelay.instance.start(
        fileRoot: root.path,
        driveTokens: () => {},
        rules: () => [],
        purifyEnabled: () => false,
        cacheDir: () => root.path,
        cacheEnabled: () => false,
      );
    });
    addTearDown(() async {
      await LocalRelay.instance.stop();
    });
    final store = await tester.runAsync(() => LocalStore.create());
    final downloads = Directory(p.join(root.path, 'downloads'));
    await tester.runAsync(() => downloads.create(recursive: true));
    final bytes = List<int>.generate(32, (i) => i + 1);
    final file17 = File(p.join(downloads.path, 'ep17.mp4'));
    await tester.runAsync(() => file17.writeAsBytes(bytes));
    final file16 = File(p.join(downloads.path, 'ep16.mp4'));
    await tester.runAsync(() => file16.writeAsBytes(bytes));

    VideoDownloadRecord rec({
      required String id,
      required String token,
      String versionId = 'v1',
    }) => VideoDownloadRecord(
      id: id,
      title: '第${token == 'S-E16' ? 16 : 17}集 离线',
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
      episodeToken: token,
      versionId: versionId,
      filePath: token == 'S-E16' ? file16.path : file17.path,
      directory: downloads.path,
      receivedBytes: bytes.length,
      totalBytes: bytes.length,
      persistSource: false,
      createdAt: 10,
      updatedAt: 10,
    );

    final r17 = rec(id: 'owned-17', token: 'S-E17');
    final r16 = rec(id: 'owned-16', token: 'S-E16');
    final r17v2 = rec(id: 'owned-17-v2', token: 'S-E17', versionId: 'v2');
    await tester.runAsync(
      () => store!.saveVideoDownloadRecords([r17, r16, r17v2]),
    );
    // 只给第 17 集 v1 保存 120 秒进度；第 16 集与 v2 无进度。
    final key17 = playbackProgressKey(
      query: const PlaybackProgressQuery(
        memberId: 'm1',
        scopeKind: 'subscription',
        subscriptionId: 'sub1',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        versionId: 'v1',
      ),
    ).key;
    await tester.runAsync(
      () => EpisodeWatchStateStore(
        store!,
        viewerId: const ViewerId('m1'),
      ).recordProgress(key: key17, positionMs: 120000, durationMs: 2400000),
    );
    final manager = VideoDownloadManager(store!)..loadIfNeeded();
    addTearDown(manager.dispose);
    final cache = StreamDiskCache(
      dir: cacheDir.path,
      enabled: () => true,
      limitMb: () => 1024,
    );

    final captured = <OfflinePlaybackRequest>[];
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
            captured.add(request);
            return const OfflinePlaybackOpenResult(
              status: OfflinePlaybackStatus.opened,
              sessionId: 's1',
            );
          },
        ),
      ),
    );
    await _settle(tester);

    // 第 17 集：请求带 120000ms 续播位置与精确身份。
    await tester.tap(find.byKey(const ValueKey('offline-play-owned-17')));
    await _settle(tester, until: () => captured.isNotEmpty);
    expect(captured, hasLength(1));
    expect(captured.single.memberId, 'm1');
    expect(captured.single.workId, 'sourceA|vod1');
    expect(captured.single.episodeToken, 'S-E17');
    expect(captured.single.versionId, 'v1');
    expect(captured.single.startPositionMs, 120000);
    expect(captured.single.resumeMode, 'resume');

    // 第 16 集：同作品不同集，不能借用第 17 集进度。
    await tester.tap(find.byKey(const ValueKey('offline-play-owned-16')));
    await _settle(tester, until: () => captured.length == 2);
    expect(captured[1].episodeToken, 'S-E16');
    expect(captured[1].startPositionMs, 0);
    expect(captured[1].resumeMode, 'resume');

    // 第 17 集另一版本：不能借用 v1 进度。
    await tester.tap(find.byKey(const ValueKey('offline-play-owned-17-v2')));
    await _settle(tester, until: () => captured.length == 3);
    expect(captured[2].versionId, 'v2');
    expect(captured[2].startPositionMs, 0);
    expect(captured[2].resumeMode, 'resume');
  });
}
