import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/timeline_preview/local_vtt_index.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'services_test_support.dart';

String _vtt(List<String> lines) => 'WEBVTT\n\n${lines.join('\n')}\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebVTT payload parsing', () {
    test('accepts sibling image names with image extensions only', () {
      expect(sanitizeVttImagePath('frame1.jpg'), 'frame1.jpg');
      expect(sanitizeVttImagePath('sheet.PNG'), 'sheet.PNG');
      expect(sanitizeVttImagePath('a.jpeg'), 'a.jpeg');
      expect(sanitizeVttImagePath('b.WebP'), 'b.WebP');
      expect(sanitizeVttImagePath('  padded.png  '), 'padded.png');
      expect(sanitizeVttImagePath('./frame.jpg'), 'frame.jpg');
    });

    test('rejects non-image payloads so ordinary subtitles are ignored', () {
      for (final String text in <String>[
        'Hello world',
        'subtitle.srt',
        'movie.vtt',
        'movie.mp4',
        'image.gif',
        'noextension',
        '.png',
        '',
      ]) {
        expect(sanitizeVttImagePath(text), isNull, reason: text);
      }
    });

    test('rejects URLs, absolute paths, drive letters and traversal', () {
      for (final String text in <String>[
        'http://example.com/a.png',
        'https://example.com/a.png',
        'data:image/png;base64,AAAA',
        'file:///C:/a.png',
        'ftp://example.com/a.png',
        '/etc/passwd.png',
        'C:\\images\\a.png',
        'C:/images/a.png',
        '\\\\server\\share\\a.png',
        '../a.png',
        'sub/../../a.png',
        'sub/a.png',
        '..\\a.png',
        '../secret.png',
        'ok/../a.png',
        'a.png\u0000.txt',
      ]) {
        expect(sanitizeVttImagePath(text), isNull, reason: text);
      }
    });
  });

  group('WebVTT timestamps and timing lines', () {
    test('parses strict HH:MM:SS.mmm and MM:SS.mmm', () {
      expect(parseVttTimestamp('00:00:00.000'), Duration.zero);
      expect(
        parseVttTimestamp('00:01:02.345'),
        const Duration(seconds: 62, milliseconds: 345),
      );
      expect(
        parseVttTimestamp('01:02:03.004'),
        const Duration(hours: 1, minutes: 2, seconds: 3, milliseconds: 4),
      );
      expect(parseVttTimestamp('10:00:00.000'), const Duration(hours: 10));
      expect(
        parseVttTimestamp('00:01.500'),
        const Duration(seconds: 1, milliseconds: 500),
      );
      expect(
        parseVttTimestamp('59:59.999'),
        const Duration(minutes: 59, seconds: 59, milliseconds: 999),
      );
    });

    test('rejects malformed timestamps', () {
      for (final String text in <String>[
        '00:60.000',
        '00:00:60.000',
        '0:00.000',
        '00:0.000',
        '00:00.00',
        '00:00.0000',
        '00:00.000 ',
        '1:2:3.000',
        '01:00',
        'abc',
        '00:00:00',
        '-00:00:01.000',
        '00:00:01,000',
        '00:00:01.00a',
        '000:000.000',
        '00:00:00.000.000',
      ]) {
        expect(parseVttTimestamp(text), isNull, reason: text);
      }
    });

    test('timing line requires one arrow and end > start', () {
      final ok = parseVttTimingLine('00:01.000 --> 00:05.500');
      expect(ok, isNotNull);
      expect(ok!.$1, const Duration(seconds: 1));
      expect(ok.$2, const Duration(milliseconds: 5500));
      expect(
        parseVttTimingLine('00:01.000 --> 00:02.000 align:start position:10%'),
        isNotNull,
      );
      expect(parseVttTimingLine('00:05.000 --> 00:05.000'), isNull);
      expect(parseVttTimingLine('00:06.000 --> 00:05.000'), isNull);
      expect(parseVttTimingLine('00:01.000 -> 00:02.000'), isNull);
      expect(
        parseVttTimingLine('00:01.000 --> 00:02.000 --> 00:03.000'),
        isNull,
      );
      expect(parseVttTimingLine('00:01.000 --> garbage'), isNull);
      expect(parseVttTimingLine('--> 00:02.000'), isNull);
    });
  });

  group('parseVttIndex', () {
    test('requires a WEBVTT header', () {
      expect(parseVttIndex(''), isNull);
      expect(
        parseVttIndex('not a vtt\n\n00:01.000 --> 00:02.000\na.png'),
        isNull,
      );
      expect(
        parseVttIndex('WEBVTTX\n\n00:01.000 --> 00:02.000\na.png'),
        isNull,
      );
      expect(
        parseVttIndex(' WEBVTT\n\n00:01.000 --> 00:02.000\na.png'),
        isNull,
      );
      expect(
        parseVttIndex('WEBVTT - title\n\n00:01.000 --> 00:02.000\na.png'),
        isNotNull,
      );
      expect(
        parseVttIndex('WEBVTT\n\n00:01.000 --> 00:02.000\na.png'),
        isNotNull,
      );
    });

    test('returns null for an index without accepted image cues', () {
      expect(parseVttIndex('WEBVTT\n'), isNull);
      expect(
        parseVttIndex(
          _vtt(<String>['00:00:01.000 --> 00:00:02.000', 'Just a subtitle']),
        ),
        isNull,
      );
      expect(
        parseVttIndex(_vtt(<String>['00:00:01.000 --> 00:00:01.000', 'a.png'])),
        isNull,
      );
      expect(parseVttIndex(_vtt(<String>['bad --> time', 'a.png'])), isNull);
      expect(
        parseVttIndex(
          _vtt(<String>['00:00:01.000 --> 00:00:02.000', '../escape.png']),
        ),
        isNull,
      );
    });

    test('parses frames and #xywh sheets, ignores ordinary cues in order', () {
      final index = parseVttIndex(
        _vtt(<String>[
          '00:00:00.000 --> 00:00:05.000',
          'frame1.png',
          '',
          'subtitle cue',
          '00:01.000 --> 00:02.000',
          'Hello viewers',
          '',
          '00:00:05.000 --> 00:00:10.000',
          'sheet.JPG#xywh=16,0,16,16',
          '',
          'NOTE comment block',
          '00:00:00.000 --> 00:00:09.000',
          'ignored.png',
          '',
          '00:00:10.000 --> 00:00:15.000',
          'frame2.webp#xywh=0,0,32,18',
        ]),
      );
      expect(index, isNotNull);
      expect(index!.cues.length, 3);
      expect(index.cues[0].identity, 'vtt:0:0-5000000');
      expect(index.cues[0].imagePath, 'frame1.png');
      expect(index.cues[0].hasCrop, isFalse);
      expect(index.cues[1].identity, 'vtt:1:5000000-10000000');
      expect(index.cues[1].imagePath, 'sheet.JPG');
      expect(
        (
          index.cues[1].x,
          index.cues[1].y,
          index.cues[1].width,
          index.cues[1].height,
        ),
        (16, 0, 16, 16),
      );
      expect(index.cues[2].identity, 'vtt:2:10000000-15000000');
      expect(
        (
          index.cues[2].x,
          index.cues[2].y,
          index.cues[2].width,
          index.cues[2].height,
        ),
        (0, 0, 32, 18),
      );
      expect(index.cues[0].covers(Duration.zero), isTrue);
      expect(index.cues[0].covers(const Duration(seconds: 5)), isFalse);
    });

    test('rejects malformed #xywh crops', () {
      for (final String payload in <String>[
        'sheet.png#xywh=0,0,0,16',
        'sheet.png#xywh=0,0,16,0',
        'sheet.png#xywh=0,0,16',
        'sheet.png#xywh=a,b,c,d',
        'sheet.png#xywh=0,0,16,16,1',
        'sheet.png#other=1,2,3,4',
        'sheet.png#',
      ]) {
        final parsed = parseVttIndex(
          _vtt(<String>['00:00.000 --> 00:01.000', payload]),
        );
        expect(parsed, isNull, reason: payload);
      }
    });

    test('supports optional cue identifiers, CRLF, BOM and settings', () {
      const source =
          '\uFEFFWEBVTT\r\n\r\nframe-id-1\r\n00:01.000 --> 00:02.000 align:center\r\nframe.png\r\n';
      final index = parseVttIndex(source);
      expect(index, isNotNull);
      expect(index!.cues.single.imagePath, 'frame.png');
      expect(index.cues.single.start, const Duration(seconds: 1));
    });

    test('caps accepted cues at maxCues', () {
      final lines = <String>[];
      for (int i = 0; i < 5; i++) {
        lines.add('00:00:0$i.000 --> 00:00:0$i.500');
        lines.add('f$i.png');
        if (i < 4) lines.add('');
      }
      final index = parseVttIndex(_vtt(lines), maxCues: 3);
      expect(index!.cues.length, 3);
      expect(index.cues.map((c) => c.identity).toList(), [
        'vtt:0:0-500000',
        'vtt:1:1000000-1500000',
        'vtt:2:2000000-2500000',
      ]);
      expect(parseVttIndex(_vtt(lines), maxCues: 0), isNull);
    });
  });

  group('containment rule (injected filesystem)', () {
    const dir = '/video/dir';
    String join(String d, String c) => '$d/$c';
    String parent(String p) => p.substring(0, p.lastIndexOf('/'));
    bool same(String a, String b) => a.toLowerCase() == b.toLowerCase();

    test('accepts a real sibling file', () {
      final real = <String, String>{'/video/dir/a.png': '/video/dir/a.png'};
      expect(
        resolveContainedVttImage(
          directoryRealPath: dir,
          relativePath: 'a.png',
          resolveRealPath: (p) => real[p],
          parentRealPath: parent,
          samePath: same,
          joinPath: join,
        ),
        '/video/dir/a.png',
      );
    });

    test(
      'rejects symlink escape whose real parent differs from the directory',
      () {
        // Lexical child /video/dir/link.png resolves (via symlink) to
        // /secret/loot.png whose real parent is /secret.
        final real = <String, String>{
          '/video/dir/link.png': '/secret/loot.png',
        };
        expect(
          resolveContainedVttImage(
            directoryRealPath: dir,
            relativePath: 'link.png',
            resolveRealPath: (p) => real[p],
            parentRealPath: parent,
            samePath: same,
            joinPath: join,
          ),
          isNull,
        );
      },
    );

    test(
      'rejects missing files, non-direct-child names and relative input',
      () {
        String? none(String p) => null;
        expect(
          resolveContainedVttImage(
            directoryRealPath: dir,
            relativePath: 'missing.png',
            resolveRealPath: none,
            parentRealPath: parent,
            samePath: same,
            joinPath: join,
          ),
          isNull,
        );
        final nested = <String, String>{
          '/video/dir/sub/a.png': '/video/dir/sub/a.png',
        };
        expect(
          resolveContainedVttImage(
            directoryRealPath: dir,
            relativePath: 'sub/a.png',
            resolveRealPath: (p) => nested[p],
            parentRealPath: parent,
            samePath: same,
            joinPath: join,
          ),
          isNull,
        );
        expect(
          resolveContainedVttImage(
            directoryRealPath: dir,
            relativePath: '..',
            resolveRealPath: (p) => '/video/a.png',
            parentRealPath: parent,
            samePath: same,
            joinPath: join,
          ),
          isNull,
        );
        // Case-insensitive Windows-style directory comparison still accepts.
        final win = <String, String>{'C:/Videos/a.png': 'C:\\Videos\\a.png'};
        expect(
          resolveContainedVttImage(
            directoryRealPath: 'c:/videos',
            relativePath: 'a.png',
            resolveRealPath: (p) => win['C:/Videos/a.png'],
            parentRealPath: (p) => 'C:\\Videos',
            samePath: (a, b) =>
                a.replaceAll('\\', '/').toLowerCase() ==
                b.replaceAll('\\', '/').toLowerCase(),
            joinPath: (d, c) =>
                '${d.toUpperCase().replaceFirst('C:', 'C:')}/$c',
          ),
          isNotNull,
        );
      },
    );
  });

  group('local movie.vtt against real temporary files', () {
    late Directory temp;
    late String videoPath;
    late String vttPath;
    late Uint8List sheet;
    late Uint8List frameA;
    late Uint8List frameB;

    setUpAll(() async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        sheet = await encodeTestPng(32, 32, (ui.Canvas canvas) {
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 0, 16, 16),
            ui.Paint()..color = kRed,
          );
          canvas.drawRect(
            const ui.Rect.fromLTWH(16, 0, 16, 16),
            ui.Paint()..color = kGreen,
          );
          canvas.drawRect(
            const ui.Rect.fromLTWH(0, 16, 16, 16),
            ui.Paint()..color = kBlue,
          );
          canvas.drawRect(
            const ui.Rect.fromLTWH(16, 16, 16, 16),
            ui.Paint()..color = kYellow,
          );
        });
        frameA = await solidPng(32, 24, kMagenta);
        frameB = await solidPng(32, 24, kCyan);
      });
      temp = Directory.systemTemp.createTempSync('misa_03cb_vtt_');
      videoPath = '${temp.path}${Platform.pathSeparator}movie.mp4';
      vttPath = '${temp.path}${Platform.pathSeparator}movie.vtt';
      File(videoPath).writeAsBytesSync(<int>[0, 1, 2, 3]);
      File('${temp.path}${Platform.pathSeparator}sheet.png')
          .writeAsBytesSync(sheet);
      File('${temp.path}${Platform.pathSeparator}frame_a.png')
          .writeAsBytesSync(frameA);
      File('${temp.path}${Platform.pathSeparator}frame_b.png')
          .writeAsBytesSync(frameB);
    });

    tearDownAll(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    Future<void> writeVtt(String content) =>
        File(vttPath).writeAsString(content, flush: true);

    test('finds movie.vtt lazily and serves two different targets with different colours', () async {
      await writeVtt(
        _vtt(<String>[
          '00:00.000 --> 00:00:10.000',
          'frame_a.png',
          '',
          '00:00:10.000 --> 00:00:20.000',
          'sheet.png#xywh=16,16,16,16',
          '',
          '00:00:20.000 --> 00:00:30.000',
          'frame_b.png',
        ]),
      );
      final source = createTimelineSource(localVideoPath: videoPath);
      expect(source, isA<TimelineIdentifiedSource>());
      final identified = source as TimelineIdentifiedSource;
      expect(identified.tileIdentitiesFor(const Duration(seconds: 2)), [
        'vtt:0:0-10000000',
      ]);
      expect(identified.tileIdentitiesFor(const Duration(seconds: 12)), [
        'vtt:1:10000000-20000000',
      ]);
      expect(identified.tileIdentitiesFor(const Duration(seconds: 25)), [
        'vtt:2:20000000-30000000',
      ]);

      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        final first = await source.load(
          const Duration(seconds: 2),
          TimelineCancelToken(),
        );
        final second = await source.load(
          const Duration(seconds: 15),
          TimelineCancelToken(),
        );
        expect(first, isNotNull);
        expect(second, isNotNull);
        final d1 = await decodePng(first!);
        final d2 = await decodePng(second!);
        // frame_a.png is magenta; sheet quadrant (16,16) is yellow.
        expect(d1.pixel(8, 6), (255, 0, 255, 255));
        expect(d2.pixel(8, 6), (255, 255, 0, 255));
        expect(d1.pixel(8, 6) == d2.pixel(8, 6), isFalse);
        final viaIdentified = await identified.loadIdentified(
          const Duration(seconds: 25),
          TimelineCancelToken(),
        );
        expect(viaIdentified!.identity, 'vtt:2:20000000-30000000');
        final d3 = await decodePng(viaIdentified.bytes);
        expect(d3.pixel(8, 6), (0, 255, 255, 255)); // frame_b cyan
      });
      source.dispose();
      source.dispose();
    });

    test('large output is scaled to the requested maximum', () async {
      await writeVtt(
        _vtt(<String>[
          '00:00.000 --> 00:00:05.000',
          'sheet.png#xywh=0,0,32,32',
        ]),
      );
      final source = createTimelineSource(localVideoPath: videoPath);
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        final bytes = await source.load(
          const Duration(seconds: 1),
          TimelineCancelToken(),
        );
        expect(bytes, isNotNull);
        final decoded = await decodePng(bytes!);
        expect(decoded.width, lessThanOrEqualTo(TimelineBudget.maxDecodeWidth));
        expect(
          decoded.height,
          lessThanOrEqualTo(TimelineBudget.maxDecodeHeight),
        );
        expect((decoded.width, decoded.height), (32, 32));
        expect(decoded.pixel(2, 2), (255, 0, 0, 255));
        expect(decoded.pixel(28, 2), (0, 255, 0, 255));
      });
      source.dispose();
    });

    test('ordinary subtitles only yield no candidates and null', () async {
      await writeVtt(
        _vtt(<String>[
          '00:00.000 --> 00:00:05.000',
          'This is just dialogue.',
          '',
          '00:00:05.000 --> 00:00:10.000',
          'More dialogue: yes.',
        ]),
      );
      final source = createTimelineSource(localVideoPath: videoPath);
      expect(
        (source as TimelineIdentifiedSource).tileIdentitiesFor(
          const Duration(seconds: 2),
        ),
        isEmpty,
      );
      expect(
        await source.load(const Duration(seconds: 2), TimelineCancelToken()),
        isNull,
      );
      source.dispose();
    });

    test('missing VTT, empty VTT and missing header yield no image', () async {
      // No vtt file yet (moved into a fresh temp dir).
      final other = Directory.systemTemp.createTempSync('misa_03cb_novtt_');
      try {
        final otherVideo = '${other.path}${Platform.pathSeparator}movie.mp4';
        File(otherVideo).writeAsBytesSync(<int>[0]);
        final none = createTimelineSource(localVideoPath: otherVideo);
        expect(
          (none as TimelineIdentifiedSource).tileIdentitiesFor(
            const Duration(seconds: 1),
          ),
          isEmpty,
        );
        expect(
          await none.load(const Duration(seconds: 1), TimelineCancelToken()),
          isNull,
        );
        none.dispose();

        await File('${other.path}${Platform.pathSeparator}movie.vtt')
            .writeAsString('WEBVTT\n\n');
        final empty = createTimelineSource(localVideoPath: otherVideo);
        expect(
          (empty as TimelineIdentifiedSource).tileIdentitiesFor(
            const Duration(seconds: 1),
          ),
          isEmpty,
        );
        expect(
          await empty.load(const Duration(seconds: 1), TimelineCancelToken()),
          isNull,
        );
        empty.dispose();

        await File('${other.path}${Platform.pathSeparator}movie.vtt')
            .writeAsString('00:01.000 --> 00:02.000\nframe_a.png\n');
        final noHeader = createTimelineSource(localVideoPath: otherVideo);
        expect(
          (noHeader as TimelineIdentifiedSource).tileIdentitiesFor(
            const Duration(seconds: 1),
          ),
          isEmpty,
        );
        expect(
          await noHeader.load(
            const Duration(seconds: 1),
            TimelineCancelToken(),
          ),
          isNull,
        );
        noHeader.dispose();
      } finally {
        other.deleteSync(recursive: true);
      }
    });

    test('bad timestamps and zero-length cues are ignored', () async {
      await writeVtt(
        _vtt(<String>[
          '00:00:99.000 --> 00:00:100.000',
          'frame_a.png',
          '',
          '00:05.000 --> 00:05.000',
          'frame_a.png',
          '',
          '00:09.000 --> 00:08.000',
          'frame_a.png',
        ]),
      );
      final source = createTimelineSource(localVideoPath: videoPath);
      expect(
        (source as TimelineIdentifiedSource).tileIdentitiesFor(
          const Duration(seconds: 1),
        ),
        isEmpty,
      );
      expect(
        await source.load(const Duration(seconds: 1), TimelineCancelToken()),
        isNull,
      );
      source.dispose();
    });

    test('unsafe payloads are rejected and never read outside the directory', () async {
      final outside = File(
        '${temp.parent.path}${Platform.pathSeparator}misa_03cb_outside_${temp.uri.pathSegments.last}sheet.png',
      );
      // Use a dedicated sibling path outside the video directory instead of
      // writing into the shared parent where possible.
      final sibling = Directory.systemTemp.createTempSync('misa_03cb_outer_');
      try {
        final secret = File(
          '${sibling.path}${Platform.pathSeparator}secret.png',
        );
        secret.writeAsBytesSync(sheet);
        final rel = '${sibling.uri.pathSegments.last}/secret.png';
        for (final String payload in <String>[
          '../${sibling.uri.pathSegments.last}/secret.png',
          '..\\${sibling.uri.pathSegments.last}\\secret.png',
          secret.path,
          secret.path.replaceAll('\\', '/'),
          'file:///${secret.path}',
          'https://example.com/sheet.png',
          'http://example.com/sheet.png',
          'data:image/png;base64,AAAA',
          rel,
        ]) {
          await writeVtt(_vtt(<String>['00:00.000 --> 00:00:10.000', payload]));
          final source = createTimelineSource(localVideoPath: videoPath);
          expect(
            (source as TimelineIdentifiedSource).tileIdentitiesFor(
              const Duration(seconds: 1),
            ),
            isEmpty,
            reason: payload,
          );
          expect(
            await source.load(
              const Duration(seconds: 1),
              TimelineCancelToken(),
            ),
            isNull,
            reason: payload,
          );
          source.dispose();
        }
        expect(outside.existsSync(), isFalse);
      } finally {
        sibling.deleteSync(recursive: true);
      }
    });

    test('missing image, corrupt image and out-of-bounds crop return null for existing cue', () async {
      await writeVtt(
        _vtt(<String>[
          '00:00.000 --> 00:00:05.000',
          'missing.png',
          '',
          '00:00:05.000 --> 00:00:10.000',
          'corrupt.png',
          '',
          '00:00:10.000 --> 00:00:15.000',
          'sheet.png#xywh=20,20,16,16',
          '',
          '00:00:15.000 --> 00:00:20.000',
          'sheet.png#xywh=0,0,16,16',
        ]),
      );
      File('${temp.path}${Platform.pathSeparator}corrupt.png')
          .writeAsBytesSync(<int>[1, 2, 3, 4, 5, 6, 7, 8]);
      final source = createTimelineSource(localVideoPath: videoPath);
      final identified = source as TimelineIdentifiedSource;
      // Cue identities still exist; bad payloads fail at load time.
      expect(
        identified.tileIdentitiesFor(const Duration(seconds: 1)).length,
        1,
      );
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        expect(
          await source.load(const Duration(seconds: 1), TimelineCancelToken()),
          isNull,
        );
        expect(
          await source.load(const Duration(seconds: 6), TimelineCancelToken()),
          isNull,
        );
        expect(
          await source.load(const Duration(seconds: 11), TimelineCancelToken()),
          isNull,
        );
        final good = await source.load(
          const Duration(seconds: 16),
          TimelineCancelToken(),
        );
        expect(good, isNotNull);
        final decoded = await decodePng(good!);
        expect(decoded.pixel(4, 4), (255, 0, 0, 255)); // top-left red quadrant
      });
      source.dispose();
    });

    test(
      'oversized index (>512KiB) yields no candidates and reads nothing',
      () async {
        final big = StringBuffer(
          'WEBVTT\n\n00:00.000 --> 00:01.000\nframe_a.png\n',
        );
        while (big.length <= TimelineBudget.maxIndexBytes) {
          big.write('\n'); // pad with blank lines inside the file limit
        }
        await writeVtt(big.toString());
        expect(
          File(vttPath).lengthSync(),
          greaterThan(TimelineBudget.maxIndexBytes),
        );
        final source = createTimelineSource(localVideoPath: videoPath);
        expect(
          (source as TimelineIdentifiedSource).tileIdentitiesFor(
            const Duration(milliseconds: 500),
          ),
          isEmpty,
        );
        expect(
          await source.load(
            const Duration(milliseconds: 500),
            TimelineCancelToken(),
          ),
          isNull,
        );
        source.dispose();
      },
    );

    test('oversized image (>4MiB) is rejected before decoding', () async {
      await writeVtt(_vtt(<String>['00:00.000 --> 00:00:05.000', 'big.png']));
      // Do not allocate 4MiB in memory when it is quick to write bytes.
      final bigFile = File('${temp.path}${Platform.pathSeparator}big.png');
      bigFile.writeAsBytesSync(
        Uint8List(TimelineBudget.maxImageBytes + 1),
        flush: true,
      );
      addTearDown(() {
        if (bigFile.existsSync()) bigFile.deleteSync();
      });
      final source = createTimelineSource(localVideoPath: videoPath);
      expect(
        (source as TimelineIdentifiedSource).tileIdentitiesFor(
          const Duration(seconds: 1),
        ),
        ['vtt:0:0-5000000'],
      );
      expect(
        await source.load(const Duration(seconds: 1), TimelineCancelToken()),
        isNull,
      );
      source.dispose();
    });

    test('symlink escape is rejected, or skipped with an explicit reason when links are unavailable', () async {
      final sibling = Directory.systemTemp.createTempSync('misa_03cb_link_');
      try {
        final secret = File(
          '${sibling.path}${Platform.pathSeparator}secret.png',
        );
        secret.writeAsBytesSync(sheet);
        final linkPath = '${temp.path}${Platform.pathSeparator}link.png';
        final link = Link(linkPath);
        if (link.existsSync()) link.deleteSync();
        try {
          link.createSync(secret.path);
        } on FileSystemException catch (e) {
          // Permission to create symlinks is not available; the containment
          // rule itself is covered by the injected-filesystem unit test above.
          markTestSkipped('Windows symlink creation unavailable: ${e.message}');
          return;
        }
        try {
          await writeVtt(
            _vtt(<String>['00:00.000 --> 00:00:10.000', 'link.png']),
          );
          final source = createTimelineSource(localVideoPath: videoPath);
          expect(
            (source as TimelineIdentifiedSource).tileIdentitiesFor(
              const Duration(seconds: 1),
            ),
            ['vtt:0:0-10000000'],
          );
          expect(
            await source.load(
              const Duration(seconds: 1),
              TimelineCancelToken(),
            ),
            isNull,
          );
          source.dispose();
        } finally {
          if (link.existsSync()) link.deleteSync();
        }
      } finally {
        sibling.deleteSync(recursive: true);
      }
    });

    test(
      'dispose releases the index and post-dispose loads return null',
      () async {
        await writeVtt(
          _vtt(<String>['00:00.000 --> 00:00:05.000', 'frame_a.png']),
        );
        final source = createTimelineSource(
          localVideoPath: videoPath,
        ) as TimelineIdentifiedSource;
        expect(source.tileIdentitiesFor(const Duration(seconds: 1)).length, 1);
        source.dispose();
        expect(source.tileIdentitiesFor(const Duration(seconds: 1)), isEmpty);
        expect(
          await source.load(const Duration(seconds: 1), TimelineCancelToken()),
          isNull,
        );
        expect(
          await source.loadIdentified(
            const Duration(seconds: 1),
            TimelineCancelToken(),
          ),
          isNull,
        );
      },
    );
  });

  test('vttFileNameForVideo replaces only the extension', () {
    expect(vttFileNameForVideo('movie.mp4'), 'movie.vtt');
    expect(vttFileNameForVideo('C:/videos/movie.mp4'), 'movie.vtt');
    expect(vttFileNameForVideo('C:\\videos\\my.movie.mkv'), 'my.movie.vtt');
    expect(vttFileNameForVideo('noext'), 'noext.vtt');
    expect(vttFileNameForVideo(''), '');
    expect(vttFileNameForVideo('C:/videos/'), '');
    expect(vttFileNameForVideo('.mp4'), '.mp4.vtt');
  });
}
