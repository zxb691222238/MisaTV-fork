import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'layer_test_support.dart';

/// Captures the exact rendered pixels of one borderless preview layer.
Future<RawBitmap> _captureLayer(
  WidgetTester tester, {
  required double width,
  required double height,
  required Duration duration,
  required Duration? target,
  required List<TimelineMark> marks,
  double trackInset = 12,
  TimelineSource? source,
  bool lowMemory = false,
}) async {
  final GlobalKey boundaryKey = GlobalKey();
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: boundaryKey,
          child: SizedBox(
            width: width,
            height: height,
            child: TimelinePreviewLayer(
              sessionKey: 'pixels',
              duration: duration,
              target: target,
              trackInset: trackInset,
              spaceAbove: height / 2,
              marks: marks,
              source: source,
              lowMemory: lowMemory,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  final RenderRepaintBoundary boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  RawBitmap? bitmap;
  await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (data != null) {
      bitmap = RawBitmap(
        width.toInt(),
        height.toInt(),
        data.buffer.asUint8List(),
      );
    }
    image.dispose();
  });
  return bitmap!;
}

/// Counts opaque pixels in a horizontal band around the track centre line.
int _opaqueInBand(
  RawBitmap bitmap,
  int centerY,
  int halfHeight,
  int xStart,
  int xEnd,
) {
  int count = 0;
  for (int y = centerY - halfHeight; y <= centerY + halfHeight; y++) {
    if (y < 0 || y >= bitmap.height) continue;
    for (int x = xStart; x < xEnd && x < bitmap.width; x++) {
      if (x < 0) continue;
      final (int r, int g, int b, int a) = bitmap.at(x, y);
      if (a > 200 && r + g + b > 100) count++;
    }
  }
  return count;
}

List<int> _maskRows(RawBitmap bitmap, int centerX, int centerY, int half) {
  final List<int> rows = <int>[];
  for (int y = centerY - half; y <= centerY + half; y++) {
    int width = 0;
    for (int x = centerX - half; x <= centerX + half; x++) {
      if (x < 0 || x >= bitmap.width || y < 0 || y >= bitmap.height) continue;
      final (int r, int g, int b, int a) = bitmap.at(x, y);
      if (a > 200 && r + g + b > 120) width++;
    }
    rows.add(width);
  }
  return rows;
}

Color _dominantColor(RawBitmap bitmap, int centerX, int centerY, int half) {
  int rSum = 0;
  int gSum = 0;
  int bSum = 0;
  int n = 0;
  for (int y = centerY - half; y <= centerY + half; y++) {
    for (int x = centerX - half; x <= centerX + half; x++) {
      if (x < 0 || x >= bitmap.width || y < 0 || y >= bitmap.height) continue;
      final (int r, int g, int b, int a) = bitmap.at(x, y);
      if (a > 200 && r + g + b > 120) {
        rSum += r;
        gSum += g;
        bSum += b;
        n++;
      }
    }
  }
  if (n == 0) return const Color(0x00000000);
  return Color.fromARGB(255, rSum ~/ n, gSum ~/ n, bSum ~/ n);
}

void main() {
  group('badge time formatting follows contract', () {
    final List<(Duration target, Duration duration, String expected)> cases =
        <(Duration, Duration, String)>[
          (Duration.zero, const Duration(minutes: 5), '0:00'),
          (const Duration(seconds: 59), const Duration(minutes: 5), '0:59'),
          (const Duration(seconds: 61), const Duration(minutes: 5), '1:01'),
          (
            const Duration(minutes: 59, seconds: 59),
            const Duration(minutes: 59, seconds: 59, milliseconds: 500),
            '59:59',
          ),
          (
            const Duration(minutes: 59, seconds: 59),
            const Duration(hours: 2),
            '0:59:59',
          ),
          (Duration.zero, const Duration(hours: 1), '0:00:00'),
          (const Duration(hours: 1), const Duration(hours: 2), '1:00:00'),
          (
            const Duration(hours: 1, minutes: 2, seconds: 3),
            const Duration(hours: 2),
            '1:02:03',
          ),
          (
            const Duration(hours: 13, minutes: 45, seconds: 7),
            const Duration(hours: 14),
            '13:45:07',
          ),
          (
            const Duration(milliseconds: 999),
            const Duration(minutes: 5),
            '0:00',
          ),
          (
            const Duration(seconds: 1, milliseconds: 999),
            const Duration(minutes: 5),
            '0:01',
          ),
        ];
    for (final c in cases) {
      testWidgets(
        '${c.$1.inMilliseconds}ms of ${c.$2.inMilliseconds}ms shows ${c.$3}',
        (tester) async {
          await tester.pumpWidget(
            layerHarness(
              width: 400,
              height: 150,
              sessionKey: 'fmt',
              duration: c.$2,
              target: c.$1,
              spaceAbove: 100,
            ),
          );
          await tester.pump();
          final Finder badge = find.byKey(const Key('timeline-preview-time'));
          expect(badge, findsOneWidget);
          expect(tester.widget<Text>(badge).data, c.$3);
          expect(find.text(c.$3), findsOneWidget);
        },
      );
    }

    testWidgets('formatTimelineTime public helper agrees with rendered badge', (
      tester,
    ) async {
      expect(
        formatTimelineTime(
          const Duration(seconds: 61),
          duration: const Duration(minutes: 5),
        ),
        '1:01',
      );
      expect(
        formatTimelineTime(
          const Duration(hours: 13, minutes: 45, seconds: 7),
          duration: const Duration(hours: 14),
        ),
        '13:45:07',
      );
    });

    testWidgets(
      'negative target clamps to zero and oversize target clamps to duration',
      (tester) async {
        await tester.pumpWidget(
          layerHarness(
            width: 400,
            height: 150,
            sessionKey: 'clamp',
            duration: const Duration(minutes: 2),
            target: const Duration(seconds: -30),
            spaceAbove: 100,
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('timeline-preview-time')), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('timeline-preview-time')))
              .data,
          '0:00',
        );
        final Rect negativeRect = tester.getRect(
          find.byKey(const Key('timeline-preview-time')),
        );

        await tester.pumpWidget(
          layerHarness(
            width: 400,
            height: 150,
            sessionKey: 'clamp',
            duration: const Duration(minutes: 2),
            target: const Duration(minutes: 9),
            spaceAbove: 100,
          ),
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('timeline-preview-time')))
              .data,
          '2:00',
        );
        final Rect oversizeRect = tester.getRect(
          find.byKey(const Key('timeline-preview-time')),
        );
        expect(oversizeRect.center.dx, greaterThan(negativeRect.center.dx));
        expect(oversizeRect.left, greaterThanOrEqualTo(0));
        expect(oversizeRect.right, lessThanOrEqualTo(400));
        expect(oversizeRect.top, greaterThanOrEqualTo(0));
        expect(oversizeRect.bottom, lessThanOrEqualTo(150));
      },
    );

    testWidgets('target null renders no time text and no image', (
      tester,
    ) async {
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:0'],
        bytesPerTile: (Object id) => solidPng(100, 60, 10, 20, 30),
      );
      final StatsSink sink = StatsSink();
      await tester.pumpWidget(
        layerHarness(
          width: 400,
          height: 150,
          sessionKey: 'null-target',
          duration: const Duration(minutes: 2),
          target: null,
          source: source,
          onStats: sink.call,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('timeline-preview-time')), findsNothing);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
      expect(find.byType(Text), findsNothing);
      expect(source.loadCalls, isEmpty);
      expect(source.loadIdentifiedCalls, 0);
      expect(sink.latest!.displayedTargetMs, isNull);
      expect(sink.latest!.displayedIdentity, isNull);
    });

    testWidgets('duration <= 0 fetches nothing and draws no marks', (
      tester,
    ) async {
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:0'],
        bytesPerTile: (Object id) => solidPng(100, 60, 10, 20, 30),
      );
      final StatsSink sink = StatsSink();
      await tester.pumpWidget(
        layerHarness(
          width: 300,
          height: 100,
          sessionKey: 'zero-duration',
          duration: Duration.zero,
          target: const Duration(seconds: 5),
          marks: const <TimelineMark>[
            TimelineMark(at: Duration.zero, kind: TimelineMarkKind.bookmark),
            TimelineMark(
              at: Duration(seconds: 1),
              kind: TimelineMarkKind.chapter,
            ),
          ],
          source: source,
          onStats: sink.call,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(source.loadCalls, isEmpty);
      expect(find.byType(RawImage), findsNothing);
      expect(sink.latest!.loadsStarted, 0);
      // No mark pixels anywhere around the centre line.
      final RawBitmap bmp = await _captureLayer(
        tester,
        width: 300,
        height: 100,
        duration: Duration.zero,
        target: null,
        marks: const <TimelineMark>[
          TimelineMark(at: Duration.zero, kind: TimelineMarkKind.bookmark),
        ],
      );
      expect(_opaqueInBand(bmp, 50, 6, 0, 300), 0);

      final FakeIdentifiedSource negative = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:0'],
        bytesPerTile: (Object id) => solidPng(100, 60, 10, 20, 30),
      );
      await tester.pumpWidget(
        layerHarness(
          width: 300,
          height: 100,
          sessionKey: 'negative-duration',
          duration: const Duration(seconds: -5),
          target: const Duration(seconds: 5),
          marks: const <TimelineMark>[
            TimelineMark(at: Duration.zero, kind: TimelineMarkKind.bookmark),
          ],
          source: negative,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(negative.loadCalls, isEmpty);
    });

    testWidgets(
      'badge stays fully inside the layer for edge targets and narrow windows',
      (tester) async {
        for (final (double width, double height) in <(double, double)>[
          (40, 96),
          (120, 96),
          (220, 120),
          (900, 160),
        ]) {
          for (final Duration target in <Duration>[
            Duration.zero,
            const Duration(minutes: 30),
            const Duration(minutes: 90),
          ]) {
            await tester.pumpWidget(
              layerHarness(
                width: width,
                height: height,
                sessionKey: 'bounds',
                duration: const Duration(minutes: 90),
                target: target,
                spaceAbove: height / 2,
              ),
            );
            await tester.pump();
            final Finder badge = find.byKey(const Key('timeline-preview-time'));
            expect(
              badge,
              findsOneWidget,
              reason: '${width}x$height at $target must show time',
            );
            expect(tester.takeException(), isNull);
            final Rect rect = tester.getRect(badge);
            final Rect box = Rect.fromLTWH(0, 0, width, height);
            expect(rect.left, greaterThanOrEqualTo(box.left - 0.001));
            expect(rect.top, greaterThanOrEqualTo(box.top - 0.001));
            expect(rect.right, lessThanOrEqualTo(box.right + 0.001));
            expect(rect.bottom, lessThanOrEqualTo(box.bottom + 0.001));
          }
        }
      },
    );
  });

  group('mark drawing', () {
    testWidgets('four mark kinds have pairwise different colours and shapes', (
      tester,
    ) async {
      const List<TimelineMark> marks = <TimelineMark>[];
      final List<TimelineMark> four = <TimelineMark>[
        const TimelineMark(
          at: Duration(seconds: 10),
          kind: TimelineMarkKind.bookmark,
        ),
        const TimelineMark(
          at: Duration(seconds: 20),
          kind: TimelineMarkKind.chapter,
        ),
        const TimelineMark(
          at: Duration(seconds: 30),
          kind: TimelineMarkKind.introEnd,
        ),
        const TimelineMark(
          at: Duration(seconds: 40),
          kind: TimelineMarkKind.outroStart,
        ),
      ];
      expect(marks, isEmpty);
      final RawBitmap bmp = await _captureLayer(
        tester,
        width: 412,
        height: 100,
        duration: const Duration(seconds: 50),
        target: null,
        marks: four,
        trackInset: 12,
      );
      // 412 - 24 = 388 track; ratio = at / 50s.
      final List<int> xs = <int>[
        12 + (388 * 0.2).round(),
        12 + (388 * 0.4).round(),
        12 + (388 * 0.6).round(),
        12 + (388 * 0.8).round(),
      ];
      final List<Color> colors = <Color>[];
      final List<List<int>> profiles = <List<int>>[];
      for (int i = 0; i < 4; i++) {
        final int x = xs[i];
        final int count = _opaqueInBand(bmp, 50, 8, x - 8, x + 9);
        if (count == 0) {
          final StringBuffer buf = StringBuffer(
            'mark $i at x=$x empty; pixels near: ',
          );
          for (int yy = 46; yy <= 54; yy++) {
            for (int xx = x - 4; xx <= x + 5; xx++) {
              final (int r, int g, int b, int a) = bmp.at(xx, yy);
              if (a > 0) buf.write('($xx,$yy:$r,$g,$b,$a) ');
            }
          }
          debugPrint(buf.toString());
        }
        expect(count, greaterThan(0), reason: 'mark $i must be drawn');
        // Sample around the mark centre (marks are drawn on the centre line).
        final Color centerColor = _dominantColor(bmp, x, 50, 6);
        expect(centerColor.a, greaterThan(0));
        colors.add(centerColor);
        profiles.add(_maskRows(bmp, x, 50, 7));
      }
      for (int i = 0; i < 4; i++) {
        for (int j = i + 1; j < 4; j++) {
          expect(
            colors[i],
            isNot(equals(colors[j])),
            reason: 'kinds $i and $j need distinct colours',
          );
          expect(
            profiles[i],
            isNot(equals(profiles[j])),
            reason: 'kinds $i and $j need distinct shapes',
          );
        }
      }
      // A circle profile is symmetric, the triangle is bottom-heavy, the square constant.
      final List<int> circle = profiles[0];
      final List<int> diamond = profiles[1];
      final List<int> triangle = profiles[2];
      final List<int> square = profiles[3];
      expect(circle.first, lessThan(circle[circle.length ~/ 2]));
      expect(circle.last, lessThan(circle[circle.length ~/ 2]));
      expect(diamond.first, lessThan(diamond[diamond.length ~/ 2]));
      expect(diamond.last, lessThan(diamond[diamond.length ~/ 2]));
      // The triangle is bottom-heavy: its widest row sits below the centre.
      int widestRow(List<int> profile) {
        int best = 0;
        for (int i = 1; i < profile.length; i++) {
          if (profile[i] > profile[best]) best = i;
        }
        return best;
      }

      expect(widestRow(triangle), greaterThan(triangle.length ~/ 2));
      expect(widestRow(circle), lessThanOrEqualTo(circle.length ~/ 2));
      expect(triangle, isNot(equals(square)));
      expect(square.toSet().length, lessThanOrEqualTo(3));
    });

    testWidgets(
      'mark x positions follow trackInset formula and clamp per kind',
      (tester) async {
        final RawBitmap bmp = await _captureLayer(
          tester,
          width: 212,
          height: 80,
          duration: const Duration(seconds: 100),
          target: null,
          marks: const <TimelineMark>[
            TimelineMark(
              at: Duration(seconds: 0),
              kind: TimelineMarkKind.bookmark,
            ),
            TimelineMark(
              at: Duration(seconds: 50),
              kind: TimelineMarkKind.chapter,
            ),
            TimelineMark(
              at: Duration(seconds: 100),
              kind: TimelineMarkKind.introEnd,
            ),
          ],
          trackInset: 12,
        );
        int leftMost = -1;
        int rightMost = -1;
        for (int x = 0; x < 212; x++) {
          if (_opaqueInBand(bmp, 40, 5, x, x + 1) > 0) {
            if (leftMost < 0) leftMost = x;
            rightMost = x;
          }
        }
        // Track is [12, 200]; marks at ratio 0, 0.5, 1.
        expect(leftMost, inInclusiveRange(8, 13));
        expect(rightMost, inInclusiveRange(198, 204));
      },
    );

    testWidgets('out-of-range marks are ignored and never drawn', (
      tester,
    ) async {
      final RawBitmap bmp = await _captureLayer(
        tester,
        width: 300,
        height: 80,
        duration: const Duration(seconds: 100),
        target: null,
        marks: const <TimelineMark>[
          TimelineMark(
            at: Duration(seconds: -1),
            kind: TimelineMarkKind.bookmark,
          ),
          TimelineMark(
            at: Duration(seconds: 101),
            kind: TimelineMarkKind.chapter,
          ),
        ],
        trackInset: 12,
      );
      expect(_opaqueInBand(bmp, 40, 8, 0, 300), 0);
    });

    testWidgets('dense and coincident marks (>512) do not throw or overflow', (
      tester,
    ) async {
      final List<TimelineMark> dense = List<TimelineMark>.generate(
        600,
        (int i) => TimelineMark(
          at: Duration(milliseconds: (i * 30) % 60000),
          kind: TimelineMarkKind.values[i % 4],
        ),
      );
      final StatsSink sink = StatsSink();
      await tester.pumpWidget(
        layerHarness(
          width: 300,
          height: 90,
          sessionKey: 'dense',
          duration: const Duration(minutes: 1),
          target: const Duration(seconds: 30),
          marks: dense,
          spaceAbove: 45,
          source: null,
          onStats: sink.call,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('0:30'), findsOneWidget);

      final List<TimelineMark> coincident = List<TimelineMark>.generate(
        600,
        (int i) => const TimelineMark(
          at: Duration(milliseconds: 12345),
          kind: TimelineMarkKind.chapter,
        ),
      );
      final RawBitmap bmp = await _captureLayer(
        tester,
        width: 300,
        height: 80,
        duration: const Duration(minutes: 1),
        target: null,
        marks: coincident,
      );
      final int expectedX = 12 + ((300 - 24) * (12345 / 60000)).round();
      expect(
        _opaqueInBand(bmp, 40, 6, expectedX - 6, expectedX + 7),
        greaterThan(0),
      );
    });

    testWidgets(
      'degenerate geometry is safe: zero size, negative/oversize inset, 40px narrow',
      (tester) async {
        final List<(double, double, double)> geometries =
            <(double, double, double)>[
              (0, 0, 12),
              (0, 100, 12),
              (300, 0, 12),
              (40, 96, 12),
              (300, 80, -4),
              (300, 80, 200),
              (300, 80, 150),
              (20, 60, 12),
            ];
        for (final (double w, double h, double inset) in geometries) {
          await tester.pumpWidget(
            layerHarness(
              width: w,
              height: h,
              sessionKey: 'degenerate',
              duration: const Duration(seconds: 30),
              target: const Duration(seconds: 15),
              trackInset: inset,
              spaceAbove: h / 2,
              marks: const <TimelineMark>[
                TimelineMark(
                  at: Duration.zero,
                  kind: TimelineMarkKind.bookmark,
                ),
                TimelineMark(
                  at: Duration(seconds: 30),
                  kind: TimelineMarkKind.outroStart,
                ),
              ],
              source: null,
            ),
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: '${w}x$h inset $inset',
          );
          final Finder badge = find.byKey(const Key('timeline-preview-time'));
          if (w > 0 && h > 0) {
            expect(badge, findsOneWidget);
            final Rect rect = tester.getRect(badge);
            expect(rect.left, greaterThanOrEqualTo(-0.001));
            expect(rect.top, greaterThanOrEqualTo(-0.001));
            expect(rect.right, lessThanOrEqualTo(w + 0.001));
            expect(rect.bottom, lessThanOrEqualTo(h + 0.001));
          }
        }
      },
    );
  });
}
