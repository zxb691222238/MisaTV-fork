// MISA-05-01 A4/C1：真实目录扫描源接 C 的增量索引。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/media/local_media_scan_source_io.dart';
import 'package:kniephos/services/media/media_library_index.dart';

void main() {
  test('真实目录：扫描、增量复用、删除后保留标题与稳定身份', () async {
    final dir = Directory.systemTemp.createTempSync('misa-media-scan-');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (var i = 1; i <= 3; i++) {
      File('${dir.path}/Show.S01E0$i.mp4')
          .writeAsBytesSync(List<int>.filled(16, i));
    }
    File('${dir.path}/Show.S01E01.srt')
        .writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
    final source = LocalDirectoryScanSource(dir.path);
    final first = await LocalMediaIndexer().scan(
      libraryId: 'test',
      sources: [source],
    );
    expect(first.index.entries.length, 3);
    expect(first.firstBatchCount, greaterThan(0));
    final workIds = first.index.entries.map((e) => e.workId).toSet();
    expect(workIds.length, 1, reason: '同剧三集应共享 workId');
    final tokens = first.index.entries.map((e) => e.episodeToken).toSet();
    expect(tokens, {'S01E01', 'S01E02', 'S01E03'});

    final second = await LocalMediaIndexer().scan(
      libraryId: 'test',
      sources: [source],
      previous: first.index,
    );
    expect(second.reused, 3);
    expect(second.parsed, 0);

    File('${dir.path}/Show.S01E02.mp4').deleteSync();
    final third = await LocalMediaIndexer().scan(
      libraryId: 'test',
      sources: [source],
      previous: second.index,
    );
    expect(third.index.entries.length, 2);
    expect(third.removed, 1);
    expect(third.index.entries.map((e) => e.episodeToken).toSet(), {
      'S01E01',
      'S01E03',
    });
  });
}
