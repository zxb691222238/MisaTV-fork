import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'services_test_support.dart';

TrickplayMetadata _meta({
  int tileWidth = 16,
  int tileHeight = 16,
  int columns = 2,
  int rows = 2,
  Duration interval = const Duration(seconds: 10),
  int tileCount = 4,
  int imageWidth = 32,
  int imageHeight = 32,
}) {
  return TrickplayMetadata(
    tileWidth: tileWidth,
    tileHeight: tileHeight,
    columns: columns,
    rows: rows,
    interval: interval,
    tileCount: tileCount,
    imageWidth: imageWidth,
    imageHeight: imageHeight,
  );
}

void main() {
  group('TrickplayMetadata validation', () {
    test('accepts a valid metadata and derives grid values', () {
      final m = _meta(tileCount: 7, columns: 3, rows: 2, imageWidth: 48);
      expect(m.tilesPerSheet, 6);
      expect(m.sheetCount, 2);
      expect(_meta(tileCount: 0).sheetCount, 0);
      expect(
        _meta(tileCount: 6, columns: 3, rows: 2, imageWidth: 48).sheetCount,
        1,
      );
    });

    test('accepts the boundary maximums', () {
      final m = _meta(
        tileWidth: 64,
        tileHeight: 64,
        columns: 64,
        rows: 48,
        tileCount: TimelineBudget.maxTileCount,
        imageWidth: 4096,
        imageHeight: 3072,
      );
      expect(m.tilesPerSheet, 3072);
      expect(m.sheetCount, 2);
    });

    test('rejects non-positive tile and grid dimensions', () {
      expect(() => _meta(tileWidth: 0), throwsArgumentError);
      expect(() => _meta(tileHeight: -1), throwsArgumentError);
      expect(() => _meta(columns: 0), throwsArgumentError);
      expect(() => _meta(rows: 0), throwsArgumentError);
      expect(() => _meta(interval: Duration.zero), throwsArgumentError);
      expect(
        () => _meta(interval: const Duration(microseconds: -1)),
        throwsArgumentError,
      );
      expect(() => _meta(tileCount: -1), throwsArgumentError);
      expect(() => _meta(imageWidth: 0, tileWidth: 0), throwsArgumentError);
    });

    test('rejects over-limit rows/columns and tile counts', () {
      expect(() => _meta(columns: 65, imageWidth: 4096), throwsArgumentError);
      expect(() => _meta(rows: 65, imageHeight: 4096), throwsArgumentError);
      expect(() => _meta(tileCount: 4097), throwsArgumentError);
    });

    test('rejects grid that does not fit the image', () {
      expect(
        () => _meta(tileWidth: 16, columns: 3, imageWidth: 32),
        throwsArgumentError,
      );
      expect(
        () => _meta(tileHeight: 16, rows: 3, imageHeight: 32),
        throwsArgumentError,
      );
    });

    test('rejects oversized sheets by dimension and pixel budget', () {
      expect(
        () => _meta(
          tileWidth: 64,
          tileHeight: 64,
          columns: 64,
          rows: 1,
          imageWidth: 4097,
          imageHeight: 64,
        ),
        throwsArgumentError,
      );
      expect(
        () => _meta(
          tileWidth: 64,
          tileHeight: 64,
          columns: 64,
          rows: 64,
          imageWidth: 4096,
          imageHeight: 4096,
        ),
        throwsArgumentError,
      );
    });
  });

  group('TrickplayTileMapper boundaries', () {
    final mapper = TrickplayTileMapper(_meta());
    const duration = Duration(seconds: 40);

    test('target 0 maps to tile 0', () {
      final tile = mapper.tileAt(Duration.zero, duration: duration)!;
      expect(tile.index, 0);
      expect(tile.start, Duration.zero);
      expect(tile.end, const Duration(seconds: 10));
      expect(tile.identity, 'trickplay:0');
      expect(tile.sheet, 0);
      expect(tile.column, 0);
      expect(tile.row, 0);
    });

    test('interval-1ms stays on tile 0', () {
      final tile = mapper.tileAt(
        const Duration(milliseconds: 9999),
        duration: duration,
      )!;
      expect(tile.index, 0);
    });

    test(
      'exact interval boundary moves to the next tile (microsecond math)',
      () {
        expect(
          mapper.tileAt(const Duration(seconds: 10), duration: duration)!.index,
          1,
        );
        expect(
          mapper
              .tileAt(const Duration(milliseconds: 10001), duration: duration)!
              .index,
          1,
        );
      },
    );

    test('uses microseconds, not milliseconds, for index', () {
      final tiny = TrickplayMetadata(
        tileWidth: 1,
        tileHeight: 1,
        columns: 1,
        rows: 1,
        interval: Duration(microseconds: 1500),
        tileCount: 100,
        imageWidth: 1,
        imageHeight: 1,
      );
      final m = TrickplayTileMapper(tiny);
      expect(
        m.tileAt(const Duration(microseconds: 1499), duration: duration)!.index,
        0,
      );
      expect(
        m.tileAt(const Duration(microseconds: 1500), duration: duration)!.index,
        1,
      );
      expect(
        m.tileAt(const Duration(microseconds: 1501), duration: duration)!.index,
        1,
      );
      expect(
        m.tileAt(const Duration(microseconds: 2999), duration: duration)!.index,
        1,
      );
      expect(
        m.tileAt(const Duration(microseconds: 3000), duration: duration)!.index,
        2,
      );
    });

    test('last full tile is reachable inside its half-open span', () {
      final tile = mapper.tileAt(
        const Duration(milliseconds: 39999),
        duration: duration,
      )!;
      expect(tile.index, 3);
      expect(tile.start, const Duration(seconds: 30));
      expect(tile.end, const Duration(seconds: 40));
    });

    test('excessive duration does not invent tiles beyond tileCount', () {
      expect(
        mapper.tileAt(
          const Duration(seconds: 45),
          duration: const Duration(seconds: 100),
        ),
        isNull,
      );
      expect(
        mapper.tilesCovering(
          const Duration(seconds: 45),
          duration: const Duration(seconds: 100),
        ),
        isEmpty,
      );
    });

    test('target at duration with exact interval multiple maps to last tile (index-1)', () {
      final tile = mapper.tileAt(
        const Duration(seconds: 40),
        duration: duration,
      )!;
      expect(tile.index, 3);
      expect(tile.identity, 'trickplay:3');
    });

    test('target beyond duration clamps to duration', () {
      final atDuration = mapper.tileAt(
        const Duration(seconds: 40),
        duration: duration,
      )!;
      final beyond = mapper.tileAt(
        const Duration(minutes: 30),
        duration: duration,
      )!;
      expect(beyond.index, atDuration.index);
      expect(beyond.sheet, atDuration.sheet);
    });

    test('target at non-multiple duration clamps to the containing tile', () {
      final ten = TrickplayTileMapper(_meta(tileCount: 10));
      final tile = ten.tileAt(
        const Duration(seconds: 200),
        duration: const Duration(seconds: 95),
      )!;
      expect(tile.index, 9);
      expect(
        ten
            .tileAt(
              const Duration(seconds: 95),
              duration: const Duration(seconds: 95),
            )!
            .index,
        9,
      );
    });

    test(
      'target beyond duration with non-multiple clamps to the last available',
      () {
        // duration 45s is not a multiple of 10s: clamp uses 45s -> index 4.
        final limited = TrickplayTileMapper(_meta(tileCount: 5));
        expect(
          limited
              .tileAt(
                const Duration(seconds: 45),
                duration: const Duration(seconds: 45),
              )!
              .index,
          4,
        );
        expect(
          limited
              .tileAt(
                const Duration(seconds: 200),
                duration: const Duration(seconds: 45),
              )!
              .index,
          4,
        );
        // duration 40s is an exact multiple: clamp uses 39.999999s -> index 3.
        expect(
          limited
              .tileAt(
                const Duration(seconds: 200),
                duration: const Duration(seconds: 40),
              )!
              .index,
          3,
        );
        // Metadata with fewer tiles never invents an out-of-range tile.
        final three = TrickplayTileMapper(_meta(tileCount: 3));
        expect(
          three.tileAt(
            const Duration(seconds: 45),
            duration: const Duration(seconds: 100),
          ),
          isNull,
        );
        // 25s is inside tile 2, which does exist.
        expect(
          three
              .tileAt(
                const Duration(seconds: 25),
                duration: const Duration(seconds: 100),
              )!
              .index,
          2,
        );
        // 35s would be tile 3, which exceeds tileCount 3 -> null.
        expect(
          three.tileAt(
            const Duration(seconds: 35),
            duration: const Duration(seconds: 100),
          ),
          isNull,
        );
      },
    );

    test('negative target and non-positive duration yield no tile', () {
      expect(
        mapper.tileAt(const Duration(microseconds: -1), duration: duration),
        isNull,
      );
      expect(mapper.tileAt(Duration.zero, duration: Duration.zero), isNull);
      expect(
        mapper.tileAt(Duration.zero, duration: const Duration(seconds: -5)),
        isNull,
      );
      expect(
        mapper.tilesCovering(Duration.zero, duration: Duration.zero),
        isEmpty,
      );
    });

    test('tilesCovering mirrors tileAt', () {
      final covering = mapper.tilesCovering(
        const Duration(seconds: 25),
        duration: duration,
      );
      expect(covering.length, 1);
      expect(covering.single.index, 2);
    });
  });

  group('Trickplay trailing partial sheet and pixelRect', () {
    // 3 columns x 2 rows, 7 tiles: sheet 1 holds only tile index 6 at c0 r0.
    final meta = _meta(
      tileWidth: 16,
      tileHeight: 16,
      columns: 3,
      rows: 2,
      tileCount: 7,
      imageWidth: 48,
      imageHeight: 32,
    );
    final mapper = TrickplayTileMapper(meta);
    const duration = Duration(seconds: 70);

    test('sheet distribution across the trailing partial sheet', () {
      expect(meta.sheetCount, 2);
      final sheet0 = List.generate(
        6,
        (i) => mapper.tileAt(Duration(seconds: i * 10), duration: duration)!,
      );
      expect(sheet0.map((t) => t.sheet).toSet(), {0});
      expect(sheet0.map((t) => 'c${t.column}r${t.row}').toList(), [
        'c0r0',
        'c1r0',
        'c2r0',
        'c0r1',
        'c1r1',
        'c2r1',
      ]);
      final last = mapper.tileAt(
        const Duration(seconds: 60),
        duration: duration,
      )!;
      expect(last.index, 6);
      expect(last.sheet, 1);
      expect(last.column, 0);
      expect(last.row, 0);
      expect(
        mapper.pixelRect(last),
        const TimelinePixelRect(x: 0, y: 0, width: 16, height: 16),
      );
      expect(
        mapper.tileAt(const Duration(seconds: 70), duration: duration)!.index,
        6,
      );
    });

    test('pixelRect computes x/y for each tile of sheet 0', () {
      final tile = mapper.tileAt(
        const Duration(seconds: 40),
        duration: duration,
      )!;
      expect(tile.index, 4);
      expect(tile.column, 1);
      expect(tile.row, 1);
      expect(
        mapper.pixelRect(tile),
        const TimelinePixelRect(x: 16, y: 16, width: 16, height: 16),
      );
    });

    test('pixelRect rejects out-of-range index, mismatched sheet and overflow', () {
      expect(
        mapper.pixelRect(
          const TrickplayTile(
            index: 7,
            sheet: 1,
            column: 0,
            row: 0,
            start: Duration.zero,
            end: Duration.zero,
          ),
        ),
        isNull,
      );
      expect(
        mapper.pixelRect(
          const TrickplayTile(
            index: -1,
            sheet: 0,
            column: 0,
            row: 0,
            start: Duration.zero,
            end: Duration.zero,
          ),
        ),
        isNull,
      );
      expect(
        mapper.pixelRect(
          const TrickplayTile(
            index: 0,
            sheet: 1,
            column: 0,
            row: 0,
            start: Duration.zero,
            end: Duration.zero,
          ),
        ),
        isNull,
      );
      expect(
        mapper.pixelRect(
          const TrickplayTile(
            index: 0,
            sheet: 0,
            column: 1,
            row: 0,
            start: Duration.zero,
            end: Duration.zero,
          ),
        ),
        isNull,
      );
      // Metadata validation rejects grids larger than the sheet; a forged
      // tile object with a mismatched index/sheet/column/row is rejected above.
      // A sheet with exactly-fitting rects still computes the last column.
      final exactly = TrickplayTileMapper(
        _meta(
          tileWidth: 10,
          tileHeight: 16,
          columns: 3,
          rows: 1,
          imageWidth: 30,
          imageHeight: 16,
          tileCount: 3,
        ),
      );
      expect(
        exactly.pixelRect(
          const TrickplayTile(
            index: 2,
            sheet: 0,
            column: 2,
            row: 0,
            start: Duration.zero,
            end: Duration.zero,
          ),
        ),
        const TimelinePixelRect(x: 20, y: 0, width: 10, height: 16),
      );
    });
  });

  group('cropTimelineImage', () {
    test(
      'crops each quadrant of a 2x2 colour sheet to the expected colour',
      () async {
        await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
          // 32x32 sheet: TL red, TR green, BL blue, BR yellow, 16px tiles.
          final sheet = await encodeTestPng(32, 32, (ui.Canvas canvas) {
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
          final rects = const <TimelinePixelRect>[
            TimelinePixelRect(x: 0, y: 0, width: 16, height: 16),
            TimelinePixelRect(x: 16, y: 0, width: 16, height: 16),
            TimelinePixelRect(x: 0, y: 16, width: 16, height: 16),
            TimelinePixelRect(x: 16, y: 16, width: 16, height: 16),
          ];
          final expected = <ui.Color>[kRed, kGreen, kBlue, kYellow];
          for (int i = 0; i < rects.length; i++) {
            final out = await cropTimelineImage(
              sheet,
              crop: rects[i],
              maxWidth: 64,
              maxHeight: 64,
            );
            expect(out, isNotNull, reason: 'quadrant $i');
            expect(
              out!.sublist(0, 8),
              Uint8List.fromList([
                0x89,
                0x50,
                0x4E,
                0x47,
                0x0D,
                0x0A,
                0x1A,
                0x0A,
              ]),
            );
            final decoded = await decodePng(out);
            expect(decoded.width, 16);
            expect(decoded.height, 16);
            final (int r, int g, int b, int a) = decoded.pixel(8, 8);
            expect(
              (r, g, b, a),
              (
                expected[i].r.toInt(),
                expected[i].g.toInt(),
                expected[i].b.toInt(),
                255,
              ),
            );
          }
        });
      },
    );

    test('downscales proportionally without upscaling', () async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        final sheet = await solidPng(64, 32, kCyan);
        // Crop 40x20, bounds 20x20 -> 20x10.
        final down = await cropTimelineImage(
          sheet,
          crop: const TimelinePixelRect(x: 8, y: 4, width: 40, height: 20),
          maxWidth: 20,
          maxHeight: 20,
        );
        final d1 = await decodePng(down!);
        expect((d1.width, d1.height), (20, 10));
        // Crop 10x5, bounds 320x180 -> stays 10x5 (no upscale).
        final same = await cropTimelineImage(
          sheet,
          crop: const TimelinePixelRect(x: 0, y: 0, width: 10, height: 5),
          maxWidth: 320,
          maxHeight: 180,
        );
        final d2 = await decodePng(same!);
        expect((d2.width, d2.height), (10, 5));
      });
    });

    test(
      'returns null for empty, corrupt, out-of-bounds and invalid limits',
      () async {
        await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
          final sheet = await solidPng(32, 32, kRed);
          const ok = TimelinePixelRect(x: 0, y: 0, width: 16, height: 16);
          expect(await cropTimelineImage(Uint8List(0), crop: ok), isNull);
          expect(
            await cropTimelineImage(Uint8List.fromList([1, 2, 3, 4]), crop: ok),
            isNull,
          );
          final huge = await cropTimelineImage(
            Uint8List(TimelineBudget.maxImageBytes + 1),
            crop: ok,
          );
          expect(huge, isNull);
          expect(
            await cropTimelineImage(
              sheet,
              crop: const TimelinePixelRect(x: 0, y: 0, width: 0, height: 16),
            ),
            isNull,
          );
          expect(
            await cropTimelineImage(
              sheet,
              crop: const TimelinePixelRect(x: -1, y: 0, width: 16, height: 16),
            ),
            isNull,
          );
          expect(
            await cropTimelineImage(
              sheet,
              crop: const TimelinePixelRect(x: 20, y: 0, width: 16, height: 16),
            ),
            isNull,
          );
          expect(
            await cropTimelineImage(
              sheet,
              crop: const TimelinePixelRect(x: 0, y: 30, width: 16, height: 16),
            ),
            isNull,
          );
          expect(await cropTimelineImage(sheet, crop: ok, maxWidth: 0), isNull);
          expect(
            await cropTimelineImage(sheet, crop: ok, maxHeight: -3),
            isNull,
          );
          expect(
            await cropTimelineImage(sheet, crop: ok, maxWidth: 641),
            isNull,
          );
          expect(
            await cropTimelineImage(sheet, crop: ok, maxHeight: 641),
            isNull,
          );
          // Boundary 640 is accepted.
          expect(
            await cropTimelineImage(
              sheet,
              crop: ok,
              maxWidth: 640,
              maxHeight: 640,
            ),
            isNotNull,
          );
        });
      },
    );

    test('oversized but well-formed PNG metadata is rejected before pixel allocation', () async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        // 4097px wide exceeds maxImageDimension. Generate metadata-only PNG by
        // hand: signature + IHDR(4097x1) + valid CRC + IEND.
        final ihdr = _pngChunk('IHDR', <int>[
          0, 0, 0x10, 0x01, // width 4097
          0, 0, 0, 1, // height 1
          8, 6, 0, 0, 0,
        ]);
        final bytes = Uint8List.fromList(<int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
          ...ihdr,
          ..._pngChunk('IEND', const <int>[]),
        ]);
        expect(
          await cropTimelineImage(
            bytes,
            crop: const TimelinePixelRect(x: 0, y: 0, width: 1, height: 1),
          ),
          isNull,
        );

        await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
          // 3000x5000 passes the per-axis 4096 cap but is 15M pixels > 12M.
          final pixelsIhdr = _pngChunk('IHDR', <int>[
            0, 0, 0x0B, 0xB8, // width 3000
            0, 0, 0x13, 0x88, // height 5000
            8, 6, 0, 0, 0,
          ]);
          final pixelsBytes = Uint8List.fromList(<int>[
            0x89,
            0x50,
            0x4E,
            0x47,
            0x0D,
            0x0A,
            0x1A,
            0x0A,
            ...pixelsIhdr,
            ..._pngChunk('IEND', const <int>[]),
          ]);
          expect(
            await cropTimelineImage(
              pixelsBytes,
              crop: const TimelinePixelRect(x: 0, y: 0, width: 1, height: 1),
            ),
            isNull,
          );
          // Non-image bytes fail cleanly without throwing.
          expect(
            await cropTimelineImage(
              Uint8List.fromList('GIF89a'.codeUnits + List<int>.filled(32, 0)),
              crop: const TimelinePixelRect(x: 0, y: 0, width: 4, height: 4),
            ),
            isNull,
          );
          expect(
            await cropTimelineImage(
              Uint8List.fromList(List<int>.generate(64, (i) => i * 7 & 0xFF)),
              crop: const TimelinePixelRect(x: 0, y: 0, width: 4, height: 4),
            ),
            isNull,
          );
        });
      });
    });
  });

  group('createTrickplayLoader', () {
    late Uint8List sheet0;
    late Uint8List sheet1;

    setUpAll(() async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        sheet0 = await encodeTestPng(32, 32, (ui.Canvas canvas) {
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
        sheet1 = await solidPng(32, 32, kMagenta);
      });
    });

    test('identities follow the deterministic mapping', () {
      final loader = createTrickplayLoader(
        metadata: _meta(tileCount: 7, columns: 3, rows: 2, imageWidth: 48),
        duration: const Duration(seconds: 70),
        loadSheet: (index, cancel) async => null,
      );
      expect(loader.tileIdentitiesFor(Duration.zero), ['trickplay:0']);
      expect(loader.tileIdentitiesFor(const Duration(milliseconds: 9999)), [
        'trickplay:0',
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: 10)), [
        'trickplay:1',
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: 60)), [
        'trickplay:6',
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: 70)), [
        'trickplay:6',
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: 200)), [
        'trickplay:6',
      ]);
      expect(loader.tileIdentitiesFor(const Duration(seconds: -1)), isEmpty);
      final short = createTrickplayLoader(
        metadata: _meta(tileCount: 2),
        duration: const Duration(seconds: 25),
        loadSheet: (index, cancel) async => null,
      );
      expect(short.tileIdentitiesFor(const Duration(seconds: 15)), [
        'trickplay:1',
      ]);
      expect(short.tileIdentitiesFor(const Duration(seconds: 20)), isEmpty);
      expect(short.tileIdentitiesFor(const Duration(seconds: 30)), isEmpty);
    });

    test(
      'loads the right sheet and crops the right tile with real colours',
      () async {
        await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
          final calls = <int>[];
          final loader = createTrickplayLoader(
            metadata: _meta(tileCount: 7, columns: 3, rows: 2, imageWidth: 48),
            duration: const Duration(seconds: 70),
            loadSheet: (index, cancel) async {
              calls.add(index);
              return index == 0 ? sheet0 : sheet1;
            },
            maxWidth: 16,
            maxHeight: 16,
          );
          final first = await loader.loadIdentified(
            const Duration(seconds: 25),
            TimelineCancelToken(),
          );
          expect(first, isNotNull);
          expect(first!.identity, 'trickplay:2');
          expect(calls, [0]);
          // Tile 2 is sheet 0 column 2 row 0: beyond 32px sheet0 (48 wide meta,
          // real image 32) -> crop returns null. Use tile 1 (green) instead.
          final second = await loader.loadIdentified(
            const Duration(seconds: 15),
            TimelineCancelToken(),
          );
          expect(second, isNotNull);
          expect(second!.identity, 'trickplay:1');
          final decoded = await decodePng(second.bytes);
          final (int r, int g, int b, int a) = decoded.pixel(8, 8);
          expect((r, g, b, a), (0, 255, 0, 255));

          final last = await loader.loadIdentified(
            const Duration(seconds: 65),
            TimelineCancelToken(),
          );
          expect(last!.identity, 'trickplay:6');
          final dLast = await decodePng(last.bytes);
          expect(dLast.pixel(8, 8), (255, 0, 255, 255));
          expect(calls, [0, 0, 1]);
          final viaCall = await loader.call(
            const Duration(seconds: 0),
            TimelineCancelToken(),
          );
          expect(viaCall, isNotNull);
          final dViaCall = await decodePng(viaCall!);
          expect(dViaCall.pixel(8, 8), (255, 0, 0, 255));
        });
      },
    );

    test(
      'missing sheet, throwing sheet and cancelled token return null',
      () async {
        await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
          var calls = 0;
          final missing = createTrickplayLoader(
            metadata: _meta(),
            duration: const Duration(seconds: 100),
            loadSheet: (index, cancel) async {
              calls++;
              return null;
            },
          );
          expect(
            await missing.loadIdentified(
              const Duration(seconds: 5),
              TimelineCancelToken(),
            ),
            isNull,
          );
          expect(calls, 1);

          final throwing = createTrickplayLoader(
            metadata: _meta(),
            duration: const Duration(seconds: 100),
            loadSheet: (index, cancel) async =>
                throw StateError('network down'),
          );
          expect(
            await throwing.loadIdentified(
              const Duration(seconds: 5),
              TimelineCancelToken(),
            ),
            isNull,
          );

          var afterCancel = 0;
          final cancelled = TimelineCancelToken()..cancel();
          final guarded = createTrickplayLoader(
            metadata: _meta(),
            duration: const Duration(seconds: 100),
            loadSheet: (index, cancel) async {
              afterCancel++;
              return sheet0;
            },
          );
          expect(
            await guarded.loadIdentified(const Duration(seconds: 5), cancelled),
            isNull,
          );
          expect(afterCancel, 0);
        });
      },
    );

    test('sheet loader timeout returns null after providerTimeout', () async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
        var childCancelled = false;
        final loader = createTrickplayLoader(
          metadata: _meta(),
          duration: const Duration(seconds: 100),
          loadSheet: (index, cancel) {
            cancel.onCancel(() => childCancelled = true);
            return Future<Uint8List?>.delayed(
              const Duration(seconds: 5),
              () => sheet0,
            );
          },
        );
        final sw = Stopwatch()..start();
        final result = await loader.loadIdentified(
          const Duration(seconds: 5),
          TimelineCancelToken(),
        );
        sw.stop();
        expect(result, isNull);
        expect(childCancelled, isTrue);
        expect(sw.elapsed, lessThan(const Duration(seconds: 4)));
      });
    });

    test(
      'invalid crop limits return null without calling the sheet loader',
      () async {
        var calls = 0;
        final loader = createTrickplayLoader(
          metadata: _meta(),
          duration: const Duration(seconds: 100),
          loadSheet: (index, cancel) async {
            calls++;
            return sheet0;
          },
          maxWidth: 0,
        );
        expect(
          await loader.loadIdentified(Duration.zero, TimelineCancelToken()),
          isNull,
        );
        expect(calls, 0);
      },
    );
  });
}

List<int> _pngChunk(String type, List<int> data) {
  final List<int> out = <int>[
    ..._be32(data.length),
    ...type.codeUnits,
    ...data,
  ];
  int crc = 0xFFFFFFFF;
  for (final int byte in type.codeUnits.followedBy(data)) {
    crc ^= byte;
    for (int k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  crc ^= 0xFFFFFFFF;
  out.addAll(_be32(crc));
  return out;
}

List<int> _be32(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];
