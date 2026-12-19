// 05C 媒体库面板：进度、同名多版本、播放入口与手动纠错回调。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/media/media_library_index.dart';
import 'package:kniephos/ui/widgets/media_library/media_library_panel.dart';

LocalMediaEntry _entry({
  required String fileKey,
  required String workId,
  String title = 'Dune',
  int year = 2021,
  String versionLabel = '1080p',
  String episodeToken = '',
}) => LocalMediaEntry(
  resourceRef: buildResourceRef(fileKey),
  fileKey: fileKey,
  rootKey: 'root-a',
  path: '/library/$fileKey',
  title: title,
  versionLabel: versionLabel,
  workId: workId,
  versionId: buildVersionId(fileKey),
  year: year,
  episodeToken: episodeToken,
  size: 1000,
  modifiedMs: 100,
);

void main() {
  final workId = buildMediaWorkId(libraryId: 'lib1', title: 'Dune', year: 2021);

  testWidgets('显示同片多版本并回调播放与纠错', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final entries = [
      _entry(fileKey: 'Dune.2021.1080p.mkv', workId: workId),
      _entry(
        fileKey: 'Dune.2021.2160p.mkv',
        workId: workId,
        versionLabel: '2160p',
      ),
    ];
    final index = LocalMediaIndex(
      libraryId: 'lib1',
      entries: entries,
      corrections: const [],
      aliases: const {},
      updatedAtMs: 1,
    );
    LocalMediaEntry? played;
    String? renamed;
    LocalMediaEntry? split;
    LocalMediaEntry? unlinked;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaLibraryPanel(
              libraryName: '我的媒体库',
              index: index,
              scanning: false,
              report: null,
              serverStatus: 'Jellyfin · 同步关闭',
              onScan: () {},
              onCancel: () {},
              onPlayEntry: (entry) => played = entry,
              onRenameWork: (id) => renamed = id,
              onSplitVersion: (entry) => split = entry,
              onUnlinkVersion: (entry) => unlinked = entry,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的媒体库'), findsOneWidget);
    expect(find.text('Dune'), findsOneWidget);
    expect(find.textContaining('1080p'), findsOneWidget);
    expect(find.textContaining('2160p'), findsOneWidget);
    expect(find.text('Jellyfin · 同步关闭'), findsOneWidget);

    await tester.tap(
      find.byKey(Key('media-play-${entries.first.resourceRef}')),
    );
    await tester.pumpAndSettle();
    expect(played?.resourceRef, entries.first.resourceRef);

    await tester.tap(find.byKey(Key('media-work-rename-$workId')));
    await tester.pumpAndSettle();
    expect(renamed, workId);

    await tester.tap(
      find.byKey(Key('media-correct-${entries.last.resourceRef}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('拆分到独立作品'));
    await tester.pumpAndSettle();
    expect(split?.resourceRef, entries.last.resourceRef);

    await tester.tap(
      find.byKey(Key('media-correct-${entries.first.resourceRef}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消关联'));
    await tester.pumpAndSettle();
    expect(unlinked?.resourceRef, entries.first.resourceRef);
  });

  testWidgets('空库与扫描进度可辨', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final empty = LocalMediaIndex(
      libraryId: 'lib1',
      entries: const [],
      corrections: const [],
      aliases: const {},
      updatedAtMs: 1,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaLibraryPanel(
              libraryName: '媒体库',
              index: empty,
              scanning: true,
              report: null,
              onScan: () {},
              onCancel: () {},
              onPlayEntry: (_) {},
              onRenameWork: (_) {},
              onSplitVersion: (_) {},
              onUnlinkVersion: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media-library-empty')), findsOneWidget);
    expect(find.byKey(const Key('media-library-cancel')), findsOneWidget);
    expect(find.textContaining('扫描中：已发现 0'), findsOneWidget);
  });

  testWidgets('目录离线可见、条目仍展示，疑似移动可确认或忽略', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final entry = _entry(fileKey: 'root-a|Dune.2021.1080p.mkv', workId: workId);
    final index = LocalMediaIndex(
      libraryId: 'lib1',
      entries: [entry],
      corrections: const [],
      aliases: const {},
      updatedAtMs: 1,
      roots: const [
        MediaRootStatus(
          rootKey: 'root-a',
          label: '移动硬盘',
          state: MediaRootState.unreachable,
          message: '目录不存在或硬盘已离线',
        ),
      ],
    );
    const candidate = MediaMoveCandidate(
      oldResourceRef: 'r-old',
      oldFileKey: 'root-a|Dune.2021.1080p.mkv',
      oldTitle: 'Dune',
      oldEpisodeToken: '',
      oldVersionLabel: '1080p',
      newResourceRef: 'r-new',
      newFileKey: 'root-a|归档/Dune.2021.1080p.mkv',
      newRootKey: 'root-a',
      fingerprint: '1000|100',
    );
    MediaMoveCandidate? confirmed;
    MediaMoveCandidate? ignored;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaLibraryPanel(
              libraryName: '媒体库',
              index: index,
              scanning: false,
              roots: index.roots,
              moveCandidates: const [candidate],
              migrationNotices: const ['旧索引已升级'],
              onScan: () {},
              onCancel: () {},
              onPlayEntry: (_) {},
              onRenameWork: (_) {},
              onSplitVersion: (_) {},
              onUnlinkVersion: (_) {},
              onConfirmMove: (value) => confirmed = value,
              onIgnoreMove: (value) => ignored = value,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('目录不可达'), findsOneWidget);
    expect(find.textContaining('移动硬盘'), findsOneWidget);
    expect(find.text('Dune'), findsOneWidget);
    expect(find.text('旧索引已升级'), findsOneWidget);

    await tester.tap(find.byKey(const Key('media-move-confirm-r-old|r-new')));
    await tester.pumpAndSettle();
    expect(confirmed?.newResourceRef, 'r-new');
    await tester.tap(find.byKey(const Key('media-move-ignore-r-old|r-new')));
    await tester.pumpAndSettle();
    expect(ignored?.oldResourceRef, 'r-old');
  });

  testWidgets('受阻时隐藏条目与扫描入口', (tester) async {
    final entry = _entry(fileKey: 'root-a|Dune.2021.1080p.mkv', workId: workId);
    final index = LocalMediaIndex(
      libraryId: 'lib1',
      entries: [entry],
      corrections: const [],
      aliases: const {},
      updatedAtMs: 1,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaLibraryPanel(
              libraryName: '媒体库',
              index: index,
              scanning: false,
              blockedReason: '当前为儿童档案，私人媒体库默认隐藏。',
              onScan: () {},
              onCancel: () {},
              onPlayEntry: (_) {},
              onRenameWork: (_) {},
              onSplitVersion: (_) {},
              onUnlinkVersion: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media-library-blocked')), findsOneWidget);
    expect(find.text('Dune'), findsNothing);
    final scan = tester.widget<FilledButton>(
      find.byKey(const Key('media-library-scan')),
    );
    expect(scan.onPressed, isNull);
  });
}
