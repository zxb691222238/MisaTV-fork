import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'services_test_support.dart';

void main() {
  late Uint8List red;
  late Uint8List green;
  late Uint8List blue;

  setUpAll(() async {
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
      red = await solidPng(32, 24, kRed);
      green = await solidPng(32, 24, kGreen);
      blue = await solidPng(32, 24, kBlue);
    });
  });

  TimelineChapterImage chapter(
    int startSeconds,
    int endSeconds,
    Uint8List bytes,
  ) {
    return TimelineChapterImage(
      start: Duration(seconds: startSeconds),
      end: Duration(seconds: endSeconds),
      bytes: bytes,
    );
  }

  test('filters invalid entries and numbers identities after filtering', () {
    final loader = createChapterLoader(<TimelineChapterImage>[
      chapter(10, 10, red), // empty range
      chapter(20, 15, red), // reversed
      chapter(-5, 5, red), // negative start
      chapter(0, 10, Uint8List(0)), // empty bytes
      chapter(30, 40, green), // filtered index 0
      chapter(50, 60, blue), // filtered index 1
    ]);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 35)), [
      'chapter:0:30000000-40000000',
    ]);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 55)), [
      'chapter:1:50000000-60000000',
    ]);
    // Invalid entries never produce candidates.
    expect(loader.tileIdentitiesFor(const Duration(seconds: 5)), isEmpty);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 25)), isEmpty);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 20)), isEmpty);
  });

  test('same-range duplicates keep the first bytes', () async {
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
      final loader = createChapterLoader(<TimelineChapterImage>[
        chapter(0, 10, red),
        chapter(0, 10, green), // duplicate range: ignored
        chapter(0, 10, blue), // duplicate range: ignored
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: 5)), [
        'chapter:0:0-10000000',
      ]);
      final result = await loader.loadIdentified(
        const Duration(seconds: 5),
        TimelineCancelToken(),
      );
      expect(result, isNotNull);
      expect(result!.identity, 'chapter:0:0-10000000');
      final decoded = await decodePng(result.bytes);
      expect(decoded.pixel(4, 4), (255, 0, 0, 255));
    });
  });

  test('half-open intervals: start included, end excluded', () {
    final loader = createChapterLoader(<TimelineChapterImage>[
      chapter(10, 20, red),
      chapter(20, 30, green),
    ]);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 10)).length, 1);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 20)), [
      'chapter:1:20000000-30000000',
    ]);
    expect(loader.tileIdentitiesFor(const Duration(milliseconds: 19999)), [
      'chapter:0:10000000-20000000',
    ]);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 30)), isEmpty);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 9)), isEmpty);
  });

  test('overlapping ranges yield all candidates in input order', () async {
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
      final loader = createChapterLoader(<TimelineChapterImage>[
        chapter(0, 100, red),
        chapter(10, 20, green),
        chapter(10, 30, blue),
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: 15)), [
        'chapter:0:0-100000000',
        'chapter:1:10000000-20000000',
        'chapter:2:10000000-30000000',
      ]);
      final result = await loader.loadIdentified(
        const Duration(seconds: 15),
        TimelineCancelToken(),
      );
      // First valid match wins.
      expect(result!.identity, 'chapter:0:0-100000000');
      final decoded = await decodePng(result.bytes);
      expect(decoded.pixel(2, 2), (255, 0, 0, 255));
    });
  });

  test(
    'miss returns null and empty candidates without substitute image',
    () async {
      final loader = createChapterLoader(<TimelineChapterImage>[
        chapter(10, 20, red),
      ]);
      final token = TimelineCancelToken();
      expect(loader.tileIdentitiesFor(const Duration(seconds: 5)), isEmpty);
      expect(
        await loader.loadIdentified(const Duration(seconds: 5), token),
        isNull,
      );
      expect(await loader.call(const Duration(seconds: 25), token), isNull);
      final empty = createChapterLoader(const <TimelineChapterImage>[]);
      expect(empty.tileIdentitiesFor(Duration.zero), isEmpty);
      expect(await empty.loadIdentified(Duration.zero, token), isNull);
    },
  );

  test(
    'full cover is scaled down proportionally to fit maxWidth/maxHeight',
    () async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        final loader = createChapterLoader(
          <TimelineChapterImage>[chapter(0, 10, green)],
          maxWidth: 16,
          maxHeight: 16,
        );
        final result = await loader.loadIdentified(
          const Duration(seconds: 1),
          TimelineCancelToken(),
        );
        final decoded = await decodePng(result!.bytes);
        // 32x24 scaled by 16/32 = 0.5 -> 16x12.
        expect((decoded.width, decoded.height), (16, 12));
        expect(decoded.pixel(8, 6), (0, 255, 0, 255));
      });
    },
  );

  test('bad image bytes return null rather than throwing', () async {
    final loader = createChapterLoader(<TimelineChapterImage>[
      TimelineChapterImage(
        start: Duration.zero,
        end: const Duration(seconds: 10),
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
      ),
    ]);
    expect(loader.tileIdentitiesFor(const Duration(seconds: 1)), [
      'chapter:0:0-10000000',
    ]);
    expect(
      await loader.loadIdentified(
        const Duration(seconds: 1),
        TimelineCancelToken(),
      ),
      isNull,
    );
  });

  test('cancelled token and invalid output limits return null', () async {
    final loader = createChapterLoader(<TimelineChapterImage>[
      chapter(0, 10, red),
    ]);
    final cancelled = TimelineCancelToken()..cancel();
    expect(
      await loader.loadIdentified(const Duration(seconds: 1), cancelled),
      isNull,
    );
    final tooBig = createChapterLoader(<TimelineChapterImage>[
      chapter(0, 10, red),
    ], maxWidth: 641);
    expect(
      await tooBig.loadIdentified(
        const Duration(seconds: 1),
        TimelineCancelToken(),
      ),
      isNull,
    );
  });

  test('candidates never throw for extreme targets', () {
    final loader = createChapterLoader(<TimelineChapterImage>[
      chapter(0, 10, red),
    ]);
    expect(
      loader.tileIdentitiesFor(
        const Duration(microseconds: -9223372036854775807),
      ),
      isEmpty,
    );
    expect(loader.tileIdentitiesFor(const Duration(days: 10000)), isEmpty);
  });
}
