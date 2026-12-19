import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

void main() {
  test('mark kinds are the four contract values', () {
    expect(TimelineMarkKind.values, const <TimelineMarkKind>[
      TimelineMarkKind.bookmark,
      TimelineMarkKind.chapter,
      TimelineMarkKind.introEnd,
      TimelineMarkKind.outroStart,
    ]);
  });

  test('TimelineMark exposes read-only at and kind', () {
    const mark = TimelineMark(
      at: Duration(seconds: 42),
      kind: TimelineMarkKind.chapter,
    );
    expect(mark.at, const Duration(seconds: 42));
    expect(mark.kind, TimelineMarkKind.chapter);
    expect(
      mark,
      const TimelineMark(
        at: Duration(seconds: 42),
        kind: TimelineMarkKind.chapter,
      ),
    );
    expect(mark.hashCode, isNotNull);
    expect(mark.toString(), contains('chapter'));
  });

  test('TimelineCancel contract: cancelled flips and callbacks run once', () {
    final TimelineCancel cancel = TimelineCancelToken();
    expect(cancel.cancelled, isFalse);
    var calls = 0;
    cancel.onCancel(() => calls++);
    cancel.onCancel(() => calls++);
    expect(cancel.cancelled, isFalse);
    (cancel as TimelineCancelToken).cancel();
    expect(cancel.cancelled, isTrue);
    expect(calls, 2);
    cancel.cancel();
    expect(calls, 2);
  });

  test('TimelineCancel registers after cancel fires immediately', () {
    final token = TimelineCancelToken()..cancel();
    var fires = 0;
    token.onCancel(() => fires++);
    expect(fires, 1);
    expect(token.cancelled, isTrue);
  });

  test('TimelineCancel keeps notifying when one callback throws', () {
    final token = TimelineCancelToken();
    var reached = 0;
    token.onCancel(() => throw StateError('boom'));
    token.onCancel(() => reached++);
    token.cancel();
    expect(reached, 1);
  });

  test('TimelineLoader and TimelineSource shapes are usable', () async {
    final TimelineCancel token = TimelineCancelToken();
    final Timbercorder recorder = Timbercorder();
    Future<Uint8List?> loader(Duration target, TimelineCancel cancel) async {
      recorder.targets.add(target);
      return Uint8List.fromList(<int>[1, 2, 3]);
    }

    final TimelineLoader typed = loader;
    final bytes = await typed(const Duration(seconds: 5), token);
    expect(bytes, <int>[1, 2, 3]);
    expect(recorder.targets, const <Duration>[Duration(seconds: 5)]);
  });

  test('createTimelineSource accepts every public parameter', () {
    final TimelineSource source = createTimelineSource(
      trickplay: (target, cancel) async => null,
      chapter: (target, cancel) async => null,
      localVideoPath: null,
      cached: (target, cancel) async => null,
      onDemand: (target, cancel) async => null,
    );
    expect(source, isA<TimelineSource>());
    source.dispose();
    final TimelineSource empty = createTimelineSource();
    expect(empty, isA<TimelineSource>());
    empty.dispose();
  });

  testWidgets('TimelinePreviewLayer accepts every public parameter', (
    tester,
  ) async {
    TimelinePreviewStats? seen;
    final TimelineSource source = createTimelineSource(
      cached: (target, cancel) async => null,
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 360,
            height: 120,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned.fill(
                  child: TimelinePreviewLayer(
                    key: const ValueKey<String>('layer'),
                    sessionKey: 'session-a',
                    duration: const Duration(minutes: 90),
                    target: const Duration(seconds: 75),
                    trackInset: 12,
                    spaceAbove: 96,
                    marks: const <TimelineMark>[
                      TimelineMark(
                        at: Duration(seconds: 30),
                        kind: TimelineMarkKind.bookmark,
                      ),
                    ],
                    source: source,
                    lowMemory: true,
                    onStats: (stats) => seen = stats,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('0:01:15'), findsOneWidget);
    expect(seen, isNotNull);
    expect(seen!.displayedTargetMs, const Duration(seconds: 75).inMilliseconds);
    await tester.pumpWidget(const SizedBox.shrink());
    source.dispose();
  });

  testWidgets('layer renders marks with no target and no source', (
    tester,
  ) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 200,
          height: 120,
          child: TimelinePreviewLayer(
            sessionKey: 's',
            duration: const Duration(minutes: 2),
            target: null,
            trackInset: 12,
            spaceAbove: 80,
            marks: const <TimelineMark>[
              TimelineMark(
                at: Duration(seconds: 10),
                kind: TimelineMarkKind.chapter,
              ),
              TimelineMark(
                at: Duration(seconds: 20),
                kind: TimelineMarkKind.bookmark,
              ),
              TimelineMark(
                at: Duration(seconds: 30),
                kind: TimelineMarkKind.introEnd,
              ),
              TimelineMark(
                at: Duration(seconds: 40),
                kind: TimelineMarkKind.outroStart,
              ),
            ],
            source: null,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  test('trickplay mapping and crop entry points are exported', () async {
    final metadata = TrickplayMetadata(
      tileWidth: 160,
      tileHeight: 90,
      columns: 2,
      rows: 2,
      interval: const Duration(seconds: 10),
      tileCount: 3,
      imageWidth: 320,
      imageHeight: 180,
    );
    final mapper = TrickplayTileMapper(metadata);
    final tile = mapper.tileAt(
      const Duration(seconds: 25),
      duration: const Duration(minutes: 1),
    );
    expect(tile, isNotNull);
    final rect = mapper.pixelRect(tile!);
    expect(rect, isNotNull);
    final cropped = await cropTimelineImage(
      Uint8List(0),
      crop: rect!,
      maxWidth: 64,
      maxHeight: 36,
    );
    expect(cropped, isNull);
  });

  test('chapter loader entry point is exported', () {
    final TimelineUnitLoader loader = createChapterLoader(
      const <TimelineChapterImage>[],
    );
    expect(loader.tileIdentitiesFor(const Duration(seconds: 1)), isEmpty);
  });
}

class Timbercorder {
  final List<Duration> targets = <Duration>[];
}
