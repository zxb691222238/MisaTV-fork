// 05C 媒体库：根目录身份、离线/撤权/部分失败/取消、移动确认、旧索引迁移与真实 801 扫描。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/media/local_media_scan_source_io.dart';
import 'package:kniephos/services/media/media_library_index.dart';

class _MemorySource implements MediaScanSource {
  _MemorySource({
    required this.rootKey,
    this.rootLabel = '根A',
    this.rootPath = '/library-a',
    List<MediaFileCandidate>? files,
    this.probeState = MediaRootState.scanned,
    this.partialAfter = -1,
  }) : files = files ?? const [];

  @override
  final String rootKey;
  @override
  final String rootLabel;
  @override
  final String rootPath;
  final List<MediaFileCandidate> files;
  final MediaRootState probeState;
  final int partialAfter;

  @override
  Future<MediaRootProbe> probe() async => MediaRootProbe(probeState, '测试状态');

  @override
  Stream<MediaFileCandidate> list() async* {
    for (var i = 0; i < files.length; i++) {
      yield files[i];
      if (partialAfter >= 0 && i >= partialAfter) {
        throw const MediaScanSourceException(
          MediaRootState.partialFailure,
          '子目录无权限',
        );
      }
    }
  }
}

MediaFileCandidate _candidate(
  String relative, {
  String rootKey = 'root-a',
  String? name,
  int size = 1000,
  int modifiedMs = 100,
  String nfoTitle = '',
  int nfoYear = 0,
  int nfoSeason = 0,
  int nfoEpisode = 0,
  String posterPath = '',
  String subtitlePath = '',
  String nfoPath = '',
}) => MediaFileCandidate(
  rootKey: rootKey,
  relativePath: relative,
  name: name ?? relative.split('/').last,
  size: size,
  modifiedMs: modifiedMs,
  nfoTitle: nfoTitle,
  nfoYear: nfoYear,
  nfoSeason: nfoSeason,
  nfoEpisode: nfoEpisode,
  posterPath: posterPath,
  subtitlePath: subtitlePath,
  nfoPath: nfoPath,
);

void main() {
  test('真实目录 801 个文件：首批、增量复用、单文件变化与可达性', () async {
    final dir = await Directory.systemTemp.createTemp('misatv-801-');
    try {
      for (var i = 0; i < 801; i++) {
        await File('${dir.path}/作品$i.2020.1080p.mkv').writeAsString('');
      }
      final source = LocalDirectoryScanSource(dir.path);
      final firstBatchTimes = <int>[];
      var firstBatchCount = 0;
      final watch = Stopwatch()..start();
      final report = await const LocalMediaIndexer().scan(
        libraryId: 'lib1',
        sources: [source],
        batchSize: 60,
        onFirstBatch: (entries) {
          firstBatchTimes.add(watch.elapsedMilliseconds);
          firstBatchCount = entries.length;
        },
      );
      watch.stop();
      expect(report.discovered, 801);
      expect(report.parsed, 801);
      expect(report.reused, 0);
      expect(report.complete, isTrue);
      expect(report.firstBatchCount, greaterThan(0));
      expect(firstBatchCount, greaterThan(0));
      expect(firstBatchTimes, isNotEmpty);
      expect(report.index.entries, hasLength(801));
      expect(report.rootResults.single.state, MediaRootState.scanned);
      expect(File(report.index.entries.first.path).existsSync(), isTrue);
      expect(report.elapsedMs, greaterThanOrEqualTo(0));

      final again = await const LocalMediaIndexer().scan(
        libraryId: 'lib1',
        sources: [LocalDirectoryScanSource(dir.path)],
        previous: report.index,
      );
      expect(again.reused, 801);
      expect(again.parsed, 0);
      expect(again.removed, 0);

      await File('${dir.path}/作品0.2020.1080p.mkv').writeAsString('changed');
      final changed = await const LocalMediaIndexer().scan(
        libraryId: 'lib1',
        sources: [LocalDirectoryScanSource(dir.path)],
        previous: again.index,
      );
      expect(changed.discovered, 801);
      expect(changed.reused, 800);
      expect(changed.parsed, 1);
      expect(changed.removed, 0);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('两个根同相对路径：资源/版本分开，纠错不串根', () async {
    final a = _MemorySource(
      rootKey: 'root-a',
      rootPath: '/library-a',
      files: [
        _candidate(
          '剧集/Show.S01E01.mp4',
          rootKey: 'root-a',
          size: 1000,
          modifiedMs: 100,
          posterPath: '/library-a/poster.jpg',
          subtitlePath: '/library-a/Show.S01E01.srt',
        ),
      ],
    );
    final b = _MemorySource(
      rootKey: 'root-b',
      rootLabel: '根B',
      rootPath: '/library-b',
      files: [
        _candidate(
          '剧集/Show.S01E01.mp4',
          rootKey: 'root-b',
          size: 1000,
          modifiedMs: 100,
          posterPath: '/library-b/poster.jpg',
          subtitlePath: '/library-b/Show.S01E01.ass',
        ),
      ],
    );
    final report = await const LocalMediaIndexer().scan(
      libraryId: 'lib1',
      sources: [a, b],
    );
    expect(report.index.entries, hasLength(2));
    final entryA = report.index.entries.firstWhere(
      (entry) => entry.rootKey == 'root-a',
    );
    final entryB = report.index.entries.firstWhere(
      (entry) => entry.rootKey == 'root-b',
    );
    expect(entryA.resourceRef, isNot(entryB.resourceRef));
    expect(entryA.versionId, isNot(entryB.versionId));
    expect(entryA.workId, entryB.workId);
    expect(entryA.episodeToken, 'S01E01');
    expect(entryB.episodeToken, 'S01E01');
    expect(entryA.size, entryB.size);
    expect(entryA.modifiedMs, entryB.modifiedMs);
    expect(entryA.posterPath, '/library-a/poster.jpg');
    expect(entryB.posterPath, '/library-b/poster.jpg');
    expect(entryA.subtitlePath, endsWith('.srt'));
    expect(entryB.subtitlePath, endsWith('.ass'));

    final split = await const LocalMediaIndexer().scan(
      libraryId: 'lib1',
      sources: [a, b],
      previous: report.index,
      corrections: [
        MediaCorrection.splitVersion(
          resourceRef: entryA.resourceRef,
          workId: '',
          title: '根A专属',
          year: 0,
          season: 1,
          episode: 1,
        ),
      ],
    );
    final correctedA = split.index.entries.firstWhere(
      (entry) => entry.rootKey == 'root-a',
    );
    final untouchedB = split.index.entries.firstWhere(
      (entry) => entry.rootKey == 'root-b',
    );
    expect(correctedA.title, '根A专属');
    expect(untouchedB.title, 'Show');
    expect(untouchedB.resourceRef, entryB.resourceRef);
  });

  test('目录离线/权限撤销保留上一索引，空目录完整扫描才删除', () async {
    final original = _MemorySource(
      rootKey: 'root-a',
      files: [for (var i = 0; i < 10; i++) _candidate('作品$i.2020.mkv')],
    );
    const indexer = LocalMediaIndexer();
    final first = await indexer.scan(libraryId: 'lib1', sources: [original]);

    final offline = await indexer.scan(
      libraryId: 'lib1',
      sources: [
        _MemorySource(
          rootKey: 'root-a',
          probeState: MediaRootState.unreachable,
        ),
      ],
      previous: first.index,
    );
    expect(offline.index.entries, hasLength(10));
    expect(offline.removed, 0);
    expect(offline.complete, isFalse);
    expect(offline.rootResults.single.state, MediaRootState.unreachable);
    expect(offline.unavailableRoots, hasLength(1));

    final revoked = await indexer.scan(
      libraryId: 'lib1',
      sources: [
        _MemorySource(
          rootKey: 'root-a',
          probeState: MediaRootState.permissionRevoked,
        ),
      ],
      previous: first.index,
    );
    expect(revoked.index.entries, hasLength(10));
    expect(revoked.rootResults.single.state, MediaRootState.permissionRevoked);

    final empty = await indexer.scan(
      libraryId: 'lib1',
      sources: [_MemorySource(rootKey: 'root-a')],
      previous: first.index,
    );
    expect(empty.index.entries, isEmpty);
    expect(empty.removed, 10);
    expect(empty.complete, isTrue);
    expect(empty.rootResults.single.state, MediaRootState.empty);
  });

  test('部分失败保留缺失条目，只补充新发现', () async {
    final first = await const LocalMediaIndexer().scan(
      libraryId: 'lib1',
      sources: [
        _MemorySource(
          rootKey: 'root-a',
          files: [for (var i = 0; i < 10; i++) _candidate('作品$i.2020.mkv')],
        ),
      ],
    );
    final partial = await const LocalMediaIndexer().scan(
      libraryId: 'lib1',
      sources: [
        _MemorySource(
          rootKey: 'root-a',
          files: [_candidate('新片.2022.mkv', size: 9)],
          partialAfter: 0,
        ),
      ],
      previous: first.index,
    );
    expect(partial.rootResults.single.state, MediaRootState.partialFailure);
    expect(partial.removed, 0);
    expect(partial.index.entries, hasLength(11));
    expect(
      partial.index.entries.any((entry) => entry.fileKey.contains('新片')),
      isTrue,
    );
  });

  test('取消后不提交首批预览，索引与删除计数都不变', () async {
    final source = _MemorySource(
      rootKey: 'root-a',
      files: [for (var i = 0; i < 10; i++) _candidate('作品$i.2020.mkv')],
    );
    const indexer = LocalMediaIndexer();
    final first = await indexer.scan(libraryId: 'lib1', sources: [source]);
    var checks = 0;
    final canceled = await indexer.scan(
      libraryId: 'lib1',
      sources: [source],
      previous: first.index,
      isCanceled: () => ++checks > 3,
      onFirstBatch: (_) {},
    );
    expect(canceled.canceled, isTrue);
    expect(canceled.complete, isFalse);
    expect(canceled.removed, 0);
    expect(canceled.index.entries, hasLength(10));
    expect(
      canceled.index.entries.map((entry) => entry.resourceRef).toSet(),
      first.index.entries.map((entry) => entry.resourceRef).toSet(),
    );
  });

  test('大小与修改时间只作移动候选：确认后才迁移身份，重启仍保留', () async {
    final before = _MemorySource(
      rootKey: 'root-a',
      files: [_candidate('Dune.2021.1080p.mkv', size: 1000, modifiedMs: 100)],
    );
    const indexer = LocalMediaIndexer();
    final first = await indexer.scan(libraryId: 'lib1', sources: [before]);
    final oldEntry = first.index.entries.single;

    final after = _MemorySource(
      rootKey: 'root-a',
      files: [
        _candidate('新目录/Dune.2021.导演剪辑.1080p.mkv', size: 1000, modifiedMs: 100),
      ],
    );
    final moved = await indexer.scan(
      libraryId: 'lib1',
      sources: [after],
      previous: first.index,
    );
    expect(moved.removed, 1);
    expect(moved.moveCandidates, hasLength(1));
    final candidate = moved.moveCandidates.single;
    final newEntry = moved.index.entries.firstWhere(
      (entry) => entry.fileKey == candidate.newFileKey,
    );
    expect(newEntry.versionId, isNot(oldEntry.versionId));
    expect(newEntry.resourceRef, isNot(oldEntry.resourceRef));

    final confirmed = await indexer.scan(
      libraryId: 'lib1',
      sources: [after],
      previous: moved.index,
      corrections: [
        MediaCorrection.confirmMove(
          resourceRef: newEntry.resourceRef,
          sourceResourceRef: oldEntry.resourceRef,
        ),
      ],
    );
    final adopted = confirmed.index.entries.firstWhere(
      (entry) => entry.resourceRef == newEntry.resourceRef,
    );
    expect(adopted.versionId, oldEntry.versionId);
    expect(adopted.workId, oldEntry.workId);
    expect(adopted.versionLabel, oldEntry.versionLabel);

    // 持久化后重启：纠错与身份都保留。
    final restored = LocalMediaIndex.tryFromJson(
      jsonDecode(jsonEncode(confirmed.index.toJson())),
    );
    expect(restored, isNotNull);
    final restart = await indexer.scan(
      libraryId: 'lib1',
      sources: [after],
      previous: restored,
    );
    final afterRestart = restart.index.entries.firstWhere(
      (entry) => entry.resourceRef == newEntry.resourceRef,
    );
    expect(afterRestart.versionId, oldEntry.versionId);
    expect(afterRestart.workId, oldEntry.workId);
  });

  test('两旧一新与多候选：不自动分配，确认一个、忽略一个', () async {
    final before = _MemorySource(
      rootKey: 'root-a',
      files: [
        _candidate('甲.2020.1080p.mkv', size: 777, modifiedMs: 7),
        _candidate('乙.2020.1080p.mkv', size: 777, modifiedMs: 7),
      ],
    );
    const indexer = LocalMediaIndexer();
    final first = await indexer.scan(libraryId: 'lib1', sources: [before]);
    final after = _MemorySource(
      rootKey: 'root-a',
      files: [_candidate('合并后.2020.1080p.mkv', size: 777, modifiedMs: 7)],
    );
    final moved = await indexer.scan(
      libraryId: 'lib1',
      sources: [after],
      previous: first.index,
    );
    expect(moved.moveCandidates, hasLength(2));
    final target = moved.index.entries.single;
    expect(target.versionId, isNot(first.index.entries.first.versionId));

    final firstCandidate = moved.moveCandidates.first;
    final secondCandidate = moved.moveCandidates.last;
    final expectedOld = first.index.entries.firstWhere(
      (entry) => entry.resourceRef == firstCandidate.oldResourceRef,
    );
    final applied = applyCorrections(
      entries: moved.index.entries,
      corrections: [
        ...moved.index.corrections,
        MediaCorrection.confirmMove(
          resourceRef: target.resourceRef,
          sourceResourceRef: firstCandidate.oldResourceRef,
        ),
      ],
      libraryId: 'lib1',
      aliases: moved.index.aliases,
      retired: moved.index.retired,
      ignoredMoves: {secondCandidate.key},
    );
    expect(applied.entries.single.versionId, expectedOld.versionId);
    expect(applied.entries.single.workId, expectedOld.workId);
    final ignoredIndex = moved.index.copyWith(
      entries: applied.entries,
      corrections: [
        ...moved.index.corrections,
        MediaCorrection.confirmMove(
          resourceRef: target.resourceRef,
          sourceResourceRef: firstCandidate.oldResourceRef,
        ),
      ],
      retired: applied.retired,
      ignoredMoves: {secondCandidate.key},
    );
    final rescan = await indexer.scan(
      libraryId: 'lib1',
      sources: [after],
      previous: ignoredIndex,
    );
    expect(rescan.moveCandidates, isEmpty);
    expect(rescan.index.entries.single.resourceRef, target.resourceRef);
  });

  test('一个旧文件对应两个候选：保留候选等待选择', () async {
    final before = _MemorySource(
      rootKey: 'root-a',
      files: [_candidate('老片.2020.mkv', size: 555, modifiedMs: 5)],
    );
    const indexer = LocalMediaIndexer();
    final first = await indexer.scan(libraryId: 'lib1', sources: [before]);
    final after = _MemorySource(
      rootKey: 'root-a',
      files: [
        _candidate('副本A/老片.2020.mkv', size: 555, modifiedMs: 5),
        _candidate('副本B/老片.2020.mkv', size: 555, modifiedMs: 5),
      ],
    );
    final moved = await indexer.scan(
      libraryId: 'lib1',
      sources: [after],
      previous: first.index,
    );
    expect(moved.moveCandidates, hasLength(2));
    expect(moved.index.entries, hasLength(2));
    final identities = moved.index.entries.map((e) => e.versionId).toSet();
    expect(identities, hasLength(2));
    expect(identities.contains(first.index.entries.single.versionId), isFalse);
  });

  test('重命名、合并、拆分、取消关联精确作用并持久化', () async {
    final source = _MemorySource(
      rootKey: 'root-a',
      files: [
        _candidate('Dune.2021.1080p.mkv'),
        _candidate('Dune.2021.2160p.mkv'),
        _candidate('Other.2022.1080p.mkv'),
      ],
    );
    const indexer = LocalMediaIndexer();
    final base = await indexer.scan(libraryId: 'lib1', sources: [source]);
    final dune = base.index.entries.firstWhere(
      (entry) => entry.title == 'Dune' && entry.versionLabel == '1080p',
    );
    final other = base.index.entries.firstWhere(
      (entry) => entry.title == 'Other',
    );
    final renamed = await indexer.scan(
      libraryId: 'lib1',
      sources: [source],
      previous: base.index,
      corrections: [
        MediaCorrection.renameWork(
          workId: dune.workId,
          title: '沙丘',
          year: 2021,
        ),
        MediaCorrection.mergeWorks(
          workId: dune.workId,
          sourceWorkId: other.workId,
        ),
      ],
    );
    final merged = renamed.index.entries.where(
      (entry) => entry.workId == dune.workId,
    );
    expect(merged, hasLength(3));
    expect(merged.every((entry) => entry.title == '沙丘'), isTrue);
    expect(renamed.index.aliases[other.workId], dune.workId);
    expect(renamed.index.resolveWorkId(other.workId), dune.workId);

    final splitTarget = merged.firstWhere(
      (entry) => entry.versionLabel == '1080p',
    );
    final split = await indexer.scan(
      libraryId: 'lib1',
      sources: [source],
      previous: renamed.index,
      corrections: [
        MediaCorrection.splitVersion(
          resourceRef: splitTarget.resourceRef,
          workId: '',
          title: '沙丘导演剪辑版',
          year: 2021,
        ),
      ],
    );
    final splitEntry = split.index.entries.firstWhere(
      (entry) => entry.resourceRef == splitTarget.resourceRef,
    );
    expect(splitEntry.title, '沙丘导演剪辑版');
    expect(splitEntry.workId, isNot(dune.workId));

    final unlinkTarget = split.index.entries.firstWhere(
      (entry) => entry.workId == dune.workId,
    );
    final unlinked = await indexer.scan(
      libraryId: 'lib1',
      sources: [source],
      previous: split.index,
      corrections: [
        MediaCorrection.unlinkVersion(
          resourceRef: unlinkTarget.resourceRef,
          workId: unlinkTarget.workId,
        ),
      ],
    );
    final unlinkedEntry = unlinked.index.entries.firstWhere(
      (entry) => entry.resourceRef == unlinkTarget.resourceRef,
    );
    expect(unlinkedEntry.workId, startsWith('library:lib1:s:'));

    final restored = LocalMediaIndex.tryFromJson(
      jsonDecode(jsonEncode(unlinked.index.toJson())),
    );
    expect(restored, isNotNull);
    expect(restored!.corrections, hasLength(4));
    expect(restored.aliases[other.workId], dune.workId);
    final rescan = await indexer.scan(
      libraryId: 'lib1',
      sources: [source],
      previous: restored,
    );
    expect(
      rescan.index.entries.any(
        (entry) =>
            entry.resourceRef == splitTarget.resourceRef &&
            entry.title == '沙丘导演剪辑版',
      ),
      isTrue,
    );
    expect(
      rescan.index.entries.any(
        (entry) =>
            entry.resourceRef == unlinkTarget.resourceRef &&
            entry.workId.startsWith('library:lib1:s:'),
      ),
      isTrue,
    );
  });

  test('旧索引迁移可重复，纠错只对应唯一资源', () async {
    final relative = '剧集/Show.S01E01.mp4';
    final oldRef = buildResourceRef(relative);
    final map = <String, dynamic>{
      'schemaVersion': 1,
      'libraryId': 'lib1',
      'entries': [
        {
          'resourceRef': oldRef,
          'fileKey': relative,
          'rootKey': 'root-a',
          'path': '/a/$relative',
          'title': '剧集',
          'versionLabel': 'S01E01',
          'workId': 'library:lib1:w1',
          'versionId': 'v1',
          'season': 1,
          'episode': 1,
          'episodeToken': 'S01E01',
          'size': 10,
          'modifiedMs': 1,
        },
        {
          'resourceRef': buildResourceRef('电影/Dune.mkv'),
          'fileKey': '电影/Dune.mkv',
          'rootKey': 'root-b',
          'path': '/b/电影/Dune.mkv',
          'title': 'Dune',
          'versionLabel': '1080p',
          'workId': 'library:lib1:w2',
          'versionId': 'v2',
          'size': 20,
          'modifiedMs': 2,
        },
      ],
      'corrections': [
        {
          'kind': 'splitVersion',
          'resourceRef': oldRef,
          'title': 'A根专属',
          'year': 0,
          'season': 1,
          'episode': 1,
        },
      ],
      'aliases': <String, String>{},
      'updatedAtMs': 1,
    };
    final migrated = LocalMediaIndex.tryFromJson(map);
    expect(migrated, isNotNull);
    final entryA = migrated!.entries.firstWhere(
      (entry) => entry.rootKey == 'root-a',
    );
    expect(entryA.fileKey, 'root-a|$relative');
    expect(entryA.resourceRef, isNot(oldRef));
    expect(migrated.corrections.single.resourceRef, entryA.resourceRef);
    expect(migrated.migrationNotices.join(' '), contains('多个目录'));
    expect(migrated.roots, hasLength(2));

    final again = LocalMediaIndex.tryFromJson(
      jsonDecode(jsonEncode(migrated.toJson())),
    );
    expect(again, isNotNull);
    expect(
      again!.entries.firstWhere((entry) => entry.rootKey == 'root-a').fileKey,
      'root-a|$relative',
    );
    expect(again.corrections.single.resourceRef, entryA.resourceRef);

    // 两个根随后出现同名文件：迁移后的纠错只作用于 root-a。
    final report = await const LocalMediaIndexer().scan(
      libraryId: 'lib1',
      sources: [
        _MemorySource(
          rootKey: 'root-a',
          rootPath: '/a',
          files: [_candidate(relative, rootKey: 'root-a')],
        ),
        _MemorySource(
          rootKey: 'root-b',
          rootPath: '/b',
          files: [_candidate(relative, rootKey: 'root-b')],
        ),
      ],
      previous: again,
    );
    final scannedA = report.index.entries.firstWhere(
      (entry) => entry.rootKey == 'root-a',
    );
    final scannedB = report.index.entries.firstWhere(
      (entry) => entry.rootKey == 'root-b',
    );
    expect(scannedA.title, 'A根专属');
    expect(scannedB.title, 'Show');
  });

  test('真实 NFO/字幕/海报解析，损坏文件不阻塞扫描', () async {
    final dir = await Directory.systemTemp.createTemp('misatv-nfo-');
    try {
      await File('${dir.path}/Show.S01E01.mkv').writeAsString('video');
      await File('${dir.path}/Show.S01E01.nfo').writeAsString(
        '<movie><title>沙丘剧集</title><year>2021</year>'
        '<season>1</season><episode>2</episode></movie>',
      );
      await File('${dir.path}/Show.S01E01.srt').writeAsString('1');
      final poster = File('${dir.path}/poster.jpg')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final video = File('${dir.path}/Show.S01E01.mkv');
      final nfo = File('${dir.path}/Show.S01E01.nfo');
      final posterBefore = await poster.readAsBytes();
      final videoBefore = await video.readAsBytes();
      final nfoBefore = await nfo.readAsBytes();
      await File('${dir.path}/Broken.mkv').writeAsBytes(const []);
      final report = await const LocalMediaIndexer().scan(
        libraryId: 'lib1',
        sources: [LocalDirectoryScanSource(dir.path)],
      );
      expect(report.complete, isTrue);
      expect(report.index.entries, hasLength(2));
      final entry = report.index.entries.firstWhere(
        (item) => item.relativePath.endsWith('Show.S01E01.mkv'),
      );
      expect(entry.title, '沙丘剧集');
      expect(entry.titleFromNfo, isTrue);
      expect(entry.year, 2021);
      expect(entry.season, 1);
      expect(entry.episode, 2);
      expect(entry.episodeToken, 'S01E02');
      expect(entry.subtitlePath, endsWith('Show.S01E01.srt'));
      expect(entry.nfoPath, endsWith('Show.S01E01.nfo'));
      expect(entry.posterPath, endsWith('poster.jpg'));
      expect(await poster.readAsBytes(), posterBefore);
      expect(await video.readAsBytes(), videoBefore);
      expect(await nfo.readAsBytes(), nfoBefore);
      final broken = report.index.entries.firstWhere(
        (item) => item.relativePath.endsWith('Broken.mkv'),
      );
      expect(broken.size, 0);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('越界路径拒绝，稳定播放身份不含路径或标题', () async {
    final source = _MemorySource(
      rootKey: 'root-a',
      files: [
        _candidate('../evil.mkv'),
        _candidate('C:/Windows/evil.mkv'),
        _candidate('good.2020.1080p.mkv'),
      ],
    );
    final report = await const LocalMediaIndexer().scan(
      libraryId: 'lib1',
      sources: [source],
    );
    expect(report.index.entries, hasLength(1));
    expect(report.index.entries.single.fileKey, 'root-a|good.2020.1080p.mkv');

    final entry = report.index.entries.single.copyWith(
      path: 'C:/Users/me/Videos/good.2020.1080p.mkv',
    );
    final intent = buildMediaPlaybackIntent(
      entry: entry,
      libraryId: 'lib1',
      memberId: 'viewer-c',
      requestId: 'req-1',
      launchedAtMs: 1234,
      startPositionMs: 5000,
    );
    final json = intent.toJson();
    expect(json['workId'], startsWith('library:lib1:'));
    expect(json['versionId'], entry.versionId);
    expect(json['resourceRef'], entry.resourceRef);
    expect(json['scopeKind'], 'mediaLibrary');
    expect(json['resumeMode'], 'resume');
    expect(json['allowReport'], isFalse);
    expect(json.values.join(' '), isNot(contains('C:/')));
    expect(json.values.join(' '), isNot(contains('Videos')));
    expect(json.values.join(' '), isNot(contains('good.2020')));
  });
}
