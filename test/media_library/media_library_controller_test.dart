// 05C 媒体库控制器：切档清空、扫描中途切换、离线/撤权、移动确认与成员门禁。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/media/media_library_index.dart';
import 'package:kniephos/services/media/media_library_platform_io.dart';
import 'package:kniephos/services/media/media_library_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingRepository extends MediaLibraryRepository {
  _RecordingRepository(super.store);

  int saves = 0;

  @override
  Future<void> saveIndex(LocalMediaIndex index) {
    saves++;
    return super.saveIndex(index);
  }
}

class _MemorySource implements MediaScanSource {
  _MemorySource({
    required this.rootKey,
    required this.rootPath,
    List<MediaFileCandidate>? files,
    this.probeState = MediaRootState.scanned,
  }) : files = files ?? const [];

  @override
  final String rootKey;
  @override
  String get rootLabel => '测试目录';
  @override
  final String rootPath;
  final List<MediaFileCandidate> files;
  final MediaRootState probeState;

  @override
  Future<MediaRootProbe> probe() async => MediaRootProbe(probeState, '测试');

  @override
  Stream<MediaFileCandidate> list() async* {
    for (final file in files) {
      yield file;
    }
  }
}

class _ControlledSource implements MediaScanSource {
  _ControlledSource({required this.rootKey, required this.rootPath});

  final StreamController<MediaFileCandidate> controller =
      StreamController<MediaFileCandidate>();

  @override
  final String rootKey;
  @override
  final String rootPath;

  @override
  String get rootLabel => '受控目录';

  @override
  Future<MediaRootProbe> probe() async => const MediaRootProbe.ok();

  @override
  Stream<MediaFileCandidate> list() => controller.stream;
}

class _MemberHolder {
  _MemberHolder(this.member);

  ViewerMemberRecord member;

  ViewerMemberRecord? read() => member;
}

MediaFileCandidate _candidate({
  required String rootKey,
  required String relative,
  int size = 1000,
  int modifiedMs = 100,
}) => MediaFileCandidate(
  rootKey: rootKey,
  relativePath: relative,
  name: relative.split('/').last,
  size: size,
  modifiedMs: modifiedMs,
);

void main() {
  late SharedPreferences prefs;
  late LocalStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    store = LocalStore(prefs);
  });

  ViewerMemberRecord adult() =>
      const ViewerMemberRecord(id: ViewerId('viewer-adult'), displayName: '成人');

  ViewerMemberRecord child() => const ViewerMemberRecord(
    id: ViewerId('viewer-child'),
    displayName: '儿童',
    kind: ViewerKind.child,
  );

  MediaLibraryController build({
    required _MemberHolder holder,
    required List<String> Function() dirs,
    required MediaScanSource Function(String directory) factory,
    MediaLibraryRepository? repository,
  }) => MediaLibraryController(
    repository: repository ?? MediaLibraryRepository(store),
    libraryId: 'local',
    memberProvider: holder.read,
    directoriesProvider: dirs,
    sourceFactory: (directory, {authorized}) => factory(directory),
    nowMs: () => 1000,
  );

  test('儿童档案默认隐藏，允许后可见；关闭后立即清空', () async {
    final rootPath = 'C:/videos';
    final rootKey = localMediaRootKey(rootPath);
    final repo = MediaLibraryRepository(store);
    await repo.saveIndex(
      LocalMediaIndex(
        libraryId: 'local',
        entries: [
          LocalMediaEntry(
            resourceRef: buildResourceRef('$rootKey|Dune.mkv'),
            fileKey: '$rootKey|Dune.mkv',
            rootKey: rootKey,
            relativePath: 'Dune.mkv',
            path: '$rootPath/Dune.mkv',
            title: 'Dune',
            versionLabel: '1080p',
            workId: buildMediaWorkId(
              libraryId: 'local',
              title: 'Dune',
              year: 2021,
            ),
            versionId: buildVersionId('$rootKey|Dune.mkv'),
            year: 2021,
          ),
        ],
        corrections: const [],
        aliases: const {},
        updatedAtMs: 1,
        roots: [
          MediaRootStatus(
            rootKey: rootKey,
            label: 'videos',
            state: MediaRootState.scanned,
          ),
        ],
      ),
    );
    final holder = _MemberHolder(child());
    final controller = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (directory) =>
          _MemorySource(rootKey: rootKey, rootPath: rootPath),
    );
    await controller.load();
    expect(controller.allowed, isFalse);
    expect(controller.entries, isEmpty);
    expect(controller.blockedReason, contains('儿童'));

    await controller.setAllowChildMembers(true);
    expect(controller.allowed, isTrue);
    expect(controller.entries, hasLength(1));

    holder.member = child();
    await controller.setAllowChildMembers(false);
    expect(controller.allowed, isFalse);
    expect(controller.entries, isEmpty);
    controller.dispose();
  });

  test('扫描中途切档：旧预览清空、结果不提交、不写持久化', () async {
    final rootPath = 'C:/videos';
    final rootKey = localMediaRootKey(rootPath);
    final holder = _MemberHolder(adult());
    final repo = _RecordingRepository(store);
    final controlled = _ControlledSource(rootKey: rootKey, rootPath: rootPath);
    final controller = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (_) => controlled,
      repository: repo,
    );
    await controller.load();
    final future = controller.scan();
    for (var i = 0; i < 60; i++) {
      controlled.controller.add(
        _candidate(rootKey: rootKey, relative: '作品$i.mkv', modifiedMs: i),
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.previewEntries, isNotNull);

    // 切到儿童：旧预览与旧结果必须立即消失，扫描作废。
    holder.member = child();
    controller.refreshMember();
    expect(controller.previewEntries, isNull);
    expect(controller.allowed, isFalse);
    expect(controller.entries, isEmpty);

    controlled.controller.add(
      _candidate(rootKey: rootKey, relative: '迟到文件.mkv', modifiedMs: 99),
    );
    await controlled.controller.close();
    await future;
    expect(controller.report, isNull);
    expect(repo.saves, 0);
    expect(controller.index, isNull);
    controller.dispose();
  });

  test('离线保留条目但拒绝播放，撤权立即隐藏', () async {
    final rootPath = 'C:/videos';
    final rootKey = localMediaRootKey(rootPath);
    final fileKey = '$rootKey|Dune.mkv';
    final repo = MediaLibraryRepository(store);
    await repo.saveIndex(
      LocalMediaIndex(
        libraryId: 'local',
        entries: [
          LocalMediaEntry(
            resourceRef: buildResourceRef(fileKey),
            fileKey: fileKey,
            rootKey: rootKey,
            relativePath: 'Dune.mkv',
            path: '$rootPath/Dune.mkv',
            title: 'Dune',
            versionLabel: '1080p',
            workId: buildMediaWorkId(
              libraryId: 'local',
              title: 'Dune',
              year: 2021,
            ),
            versionId: buildVersionId(fileKey),
          ),
        ],
        corrections: const [],
        aliases: const {},
        updatedAtMs: 1,
        roots: [
          MediaRootStatus(
            rootKey: rootKey,
            label: 'videos',
            state: MediaRootState.scanned,
          ),
        ],
      ),
    );
    final holder = _MemberHolder(adult());
    var probeState = MediaRootState.unreachable;
    final controller = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (_) => _MemorySource(
        rootKey: rootKey,
        rootPath: rootPath,
        probeState: probeState,
      ),
    );
    await controller.load();
    await controller.scan();
    expect(controller.rootStates[rootKey], MediaRootState.unreachable);
    expect(controller.entries, hasLength(1));
    final entry = controller.entries.single;
    expect(controller.playBlockedReason(entry), contains('离线'));

    probeState = MediaRootState.permissionRevoked;
    await controller.scan();
    expect(controller.rootStates[rootKey], MediaRootState.permissionRevoked);
    expect(controller.entries, isEmpty);
    expect(controller.playBlockedReason(entry), contains('权限'));

    // 重启后仍按持久化的根状态隐藏，不会因重新加载而恢复可播。
    final restarted = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (_) => _MemorySource(
        rootKey: rootKey,
        rootPath: rootPath,
        probeState: probeState,
      ),
      repository: repo,
    );
    await restarted.load();
    expect(restarted.rootStates[rootKey], MediaRootState.permissionRevoked);
    expect(restarted.entries, isEmpty);
    restarted.dispose();

    // 目录从授权列表移除：立即可见性变化并拒绝播放。
    final removed = build(
      holder: holder,
      dirs: () => const [],
      factory: (_) => _MemorySource(rootKey: rootKey, rootPath: rootPath),
      repository: repo,
    );
    await removed.load();
    expect(removed.roots.single.state, MediaRootState.userRemoved);
    expect(removed.entries, isEmpty);
    expect(removed.playBlockedReason(entry), contains('移除'));
    controller.dispose();
    removed.dispose();
  });

  test('移动确认写入纠错与身份，重启与重扫都保留', () async {
    final rootPath = 'C:/videos';
    final rootKey = localMediaRootKey(rootPath);
    final holder = _MemberHolder(adult());
    var files = [
      _candidate(rootKey: rootKey, relative: 'Dune.2021.mkv', size: 321),
    ];
    final repo = MediaLibraryRepository(store);
    final controller = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (_) =>
          _MemorySource(rootKey: rootKey, rootPath: rootPath, files: files),
      repository: repo,
    );
    await controller.load();
    await controller.scan();
    final oldEntry = controller.index!.entries.single;

    files = [
      _candidate(rootKey: rootKey, relative: '归档/Dune.2021.mkv', size: 321),
    ];
    final moved = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (_) =>
          _MemorySource(rootKey: rootKey, rootPath: rootPath, files: files),
      repository: repo,
    );
    await moved.load();
    await moved.scan();
    expect(moved.moveCandidates, hasLength(1));
    final candidate = moved.moveCandidates.single;
    await moved.confirmMove(candidate);
    final adopted = moved.index!.entries.single;
    expect(adopted.versionId, oldEntry.versionId);
    expect(adopted.workId, oldEntry.workId);
    expect(moved.index!.corrections, hasLength(1));

    final restart = build(
      holder: holder,
      dirs: () => [rootPath],
      factory: (_) =>
          _MemorySource(rootKey: rootKey, rootPath: rootPath, files: files),
      repository: repo,
    );
    await restart.load();
    expect(restart.index!.entries.single.versionId, oldEntry.versionId);
    await restart.scan();
    expect(restart.index!.entries.single.versionId, oldEntry.versionId);
    expect(restart.moveCandidates, isEmpty);
    controller.dispose();
    moved.dispose();
    restart.dispose();
  });

  test('可播放条目在扫描成功后通过路径与存在性检查', () async {
    final dir = await Directory.systemTemp.createTemp('misatv-controller-');
    try {
      await File('${dir.path}/Good.2020.mkv').writeAsString('x');
      final rootKey = localMediaRootKey(dir.path);
      final holder = _MemberHolder(adult());
      final controller = build(
        holder: holder,
        dirs: () => [dir.path],
        factory: (_) => _MemorySource(
          rootKey: rootKey,
          rootPath: dir.path,
          files: [_candidate(rootKey: rootKey, relative: 'Good.2020.mkv')],
        ),
      );
      await controller.load();
      await controller.scan();
      expect(controller.entries, hasLength(1));
      expect(controller.playBlockedReason(controller.entries.single), isEmpty);
      controller.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('旧索引经仓库加载后写回 v2，重复加载不再迁移', () async {
    final rawV1 = jsonEncode({
      'schemaVersion': 1,
      'libraryId': 'local',
      'entries': [
        {
          'resourceRef': buildResourceRef('Dune.mkv'),
          'fileKey': 'Dune.mkv',
          'rootKey': 'root-a',
          'path': '/a/Dune.mkv',
          'title': 'Dune',
          'versionLabel': '1080p',
          'workId': 'library:local:w1',
          'versionId': 'v1',
        },
      ],
      'corrections': <Object>[],
      'aliases': <String, String>{},
      'updatedAtMs': 1,
    });
    await store.writeRawMeta(MediaLibraryRepository.indexKey, rawV1);
    final repo = MediaLibraryRepository(store);
    final first = await repo.loadIndex();
    expect(first, isNotNull);
    final written = store.readRawMeta(MediaLibraryRepository.indexKey) ?? '';
    expect((jsonDecode(written) as Map)['schemaVersion'], 2);
    expect(first!.entries.single.fileKey, 'root-a|Dune.mkv');
    final second = await repo.loadIndex();
    expect(second, isNotNull);
    expect(second!.entries.single.fileKey, 'root-a|Dune.mkv');
    expect(store.readRawMeta(MediaLibraryRepository.indexKey), written);
  });

  test('续播位置只按精确作品与集 token 返回', () {
    final history = [
      const HistoryItem(
        key: 'media|library:local:w1',
        name: '剧集',
        updatedAt: 1,
        episodeName: 'S01E01',
        positionMs: 60000,
        durationMs: 600000,
      ),
    ];
    final hit = resolveMediaLibraryResume(
      history,
      workId: 'library:local:w1',
      episodeToken: 'S01E01',
    );
    expect(hit?.positionMs, 60000);
    expect(
      resolveMediaLibraryResume(
        history,
        workId: 'library:local:w1',
        episodeToken: 'S01E02',
      ),
      isNull,
    );
    final watched = [
      const HistoryItem(
        key: 'media|library:local:w1',
        name: '剧集',
        updatedAt: 1,
        episodeName: 'S01E01',
        positionMs: 599000,
        durationMs: 600000,
      ),
    ];
    expect(
      resolveMediaLibraryResume(
        watched,
        workId: 'library:local:w1',
        episodeToken: 'S01E01',
      ),
      isNull,
    );
  });
}
