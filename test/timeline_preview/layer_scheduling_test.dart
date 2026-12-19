import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'layer_test_support.dart';

/// Pumps a layer harness through a sequence of targets and sessions.
class Driver {
  Driver(
    this.tester, {
    this.duration = const Duration(minutes: 10),
    this.source,
    this.lowMemory = false,
    this.width = 400,
    this.height = 160,
    this.spaceAbove = 120,
    this.marks = const <TimelineMark>[],
    this.layerKey,
  });

  final WidgetTester tester;
  final Duration duration;
  TimelineSource? source;
  Object sessionKey = 'session-1';
  Duration? target;
  bool lowMemory;
  double width;
  double height;
  double spaceAbove;
  double trackInset = 12;
  List<TimelineMark> marks = marks0;
  final Key? layerKey;
  static const List<TimelineMark> marks0 = <TimelineMark>[];
  final StatsSink stats = StatsSink();

  Future<void> pump({Duration advance = Duration.zero}) async {
    await tester.pumpWidget(
      layerHarness(
        layerKey: layerKey,
        width: width,
        height: height,
        sessionKey: sessionKey,
        duration: duration,
        target: target,
        trackInset: trackInset,
        spaceAbove: spaceAbove,
        marks: marks,
        source: source,
        lowMemory: lowMemory,
        onStats: stats.call,
      ),
    );
    if (advance > Duration.zero) {
      await tester.pump(advance);
    } else {
      await tester.pump();
    }
  }

  Future<void> go(
    Duration? next, {
    Duration advance = const Duration(milliseconds: 100),
  }) async {
    target = next;
    await pump(advance: advance);
  }

  String badge() {
    final Finder f = find.byKey(const Key('timeline-preview-time'));
    if (f.evaluate().isEmpty) return '<none>';
    return tester.widget<Text>(f).data ?? '<null>';
  }
}

FakeIdentifiedSource tileSource({
  Duration tileLength = const Duration(seconds: 10),
  Uint8List? bytes,
  List<Object> Function(Duration target)? tiles,
}) {
  return FakeIdentifiedSource(
    tiles:
        tiles ??
        (Duration t) => <Object>[
          'tile:${t.inSeconds ~/ (tileLength.inSeconds)}',
        ],
    bytesPerTile: (Object id) => bytes ?? solidPng(160, 90, 40, 160, 220),
  );
}

void main() {
  testWidgets(
    'debounce 80ms coalesces rapid target changes to the last valid target',
    (tester) async {
      final FakeIdentifiedSource source = tileSource();
      final Driver d = Driver(tester, source: source);
      await d.pump();
      final List<Duration> targets = <Duration>[
        const Duration(seconds: 1),
        const Duration(seconds: 2),
        const Duration(seconds: 3),
        const Duration(seconds: 11),
        const Duration(seconds: 12),
      ];
      for (int i = 0; i < targets.length; i++) {
        d.target = targets[i];
        await d.pump();
        expect(d.badge(), formatTimelineTime(targets[i], duration: d.duration));
        expect(
          source.loadIdentifiedCalls,
          0,
          reason: 'no fetch before quiet period',
        );
        if (i < targets.length - 1) {
          // 70ms apart keeps every change inside the 80ms quiet window.
          await tester.pump(const Duration(milliseconds: 70));
          expect(
            source.loadIdentifiedCalls,
            0,
            reason: '70ms < 80ms quiet period',
          );
        }
      }
      // 79ms after the last change is still inside the quiet period.
      await tester.pump(const Duration(milliseconds: 79));
      expect(source.loadIdentifiedCalls, 0, reason: '79ms after last change');
      await tester.pump(const Duration(milliseconds: 1));
      expect(source.loadIdentifiedCalls, 1);
      expect(source.loadCalls.single, const Duration(seconds: 12));
      expect(d.stats.latest!.requestsScheduled, 1);
      await settleImages(tester);
      expect(d.stats.latest!.displayedTargetMs, 12000);
      expect(d.stats.latest!.displayedIdentity, 'tile:1');
    },
  );

  testWidgets(
    'two targets in the same tile make one call; adjacent tiles make two',
    (tester) async {
      final FakeIdentifiedSource source = tileSource();
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 12));
      expect(source.loadIdentifiedCalls, 1);
      expect(source.loadCalls.last, const Duration(seconds: 12));
      final String firstIdentity = d.stats.latest!.displayedIdentity.toString();
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'tile:1');

      // Same tile: cached identity, no request at all.
      final int before = source.loadIdentifiedCalls;
      await d.go(const Duration(seconds: 19));
      expect(d.badge(), '0:19');
      expect(
        source.loadIdentifiedCalls,
        before,
        reason: 'same tile must coalesce',
      );
      expect(d.stats.latest!.displayedIdentity, 'tile:1');
      expect(firstIdentity, isNotEmpty);

      // Adjacent tile loads once more.
      await d.go(const Duration(seconds: 20));
      expect(source.loadIdentifiedCalls, before + 1);
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'tile:2');
      expect(d.stats.latest!.displayedTargetMs, 20000);

      // Back to the first tile: still cached from before (2 entries kept).
      await d.go(const Duration(seconds: 13));
      expect(source.loadIdentifiedCalls, before + 1);
      expect(d.stats.latest!.displayedIdentity, 'tile:1');
      expect(d.stats.latest!.cacheEntries, 2);
    },
  );

  testWidgets(
    'plain source fetches each distinct target once and cancels stale in-flight work',
    (tester) async {
      final GatedPlainSource source = GatedPlainSource();
      final Driver d = Driver(tester, source: source);
      await d.pump();

      await d.go(const Duration(seconds: 10));
      expect(source.calls.length, 1);
      expect(source.calls.single.target, const Duration(seconds: 10));
      expect(source.calls.single.cancel.cancelled, isFalse);
      expect(d.badge(), '0:10');

      await d.go(const Duration(seconds: 20));
      expect(source.calls.length, 2);
      expect(
        source.calls[0].cancel.cancelled,
        isTrue,
        reason: 'old target request cancelled',
      );
      expect(source.calls[1].cancel.cancelled, isFalse);
      expect(d.stats.latest!.cancellations, 1);
      expect(d.stats.latest!.loadsStarted, 2);

      // Late result of the cancelled request is discarded.
      source.completeCall(source.calls[0]);
      await tester.pump();
      await settleImages(tester, rounds: 2);
      expect(
        source.calls.length,
        2,
        reason: 'no extra call for discarded result',
      );
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(d.stats.latest!.staleResultsDiscarded, 1);
      expect(d.badge(), '0:20');

      // The live request completes and is cached/displayed.
      source.completeCall(source.calls[1]);
      await tester.pump();
      await settleImages(tester);
      expect(
        d.stats.latest!.displayedIdentity,
        'exact:${const Duration(seconds: 20).inMicroseconds}',
      );
      expect(d.stats.latest!.cacheEntries, 1);
      expect(d.stats.latest!.displayedTargetMs, 20000);
      expect(
        d.stats.latest!.maxInFlight,
        lessThanOrEqualTo(TimelineBudget.maxConcurrentLoads),
      );

      // Back to 10s: that exact target never completed successfully and was
      // cancelled, so it is fetched fresh once.
      await d.go(const Duration(seconds: 10));
      expect(source.calls.length, 3);
      expect(source.calls[2].target, const Duration(seconds: 10));
    },
  );

  testWidgets(
    'in-flight work never exceeds maxConcurrentLoads; queue serves newest target first when a slot frees',
    (tester) async {
      // Candidates: t<10 -> [C]; 10<=t<20 -> [T1, C]; t>=20 -> [T2, T1, C].
      final GatedIdentifiedSource source = GatedIdentifiedSource(
        tiles: (Duration t) {
          if (t.inSeconds < 10) return <Object>['C'];
          if (t.inSeconds < 20) return <Object>['T1', 'C'];
          return <Object>['T2', 'T1', 'C'];
        },
      );
      final Driver d = Driver(
        tester,
        source: source,
        duration: const Duration(minutes: 1),
      );
      await d.pump();

      await d.go(const Duration(seconds: 5));
      expect(source.calls.length, 1);
      expect(source.calls[0].candidates.first, 'C');
      expect(source.active, 1);

      // New target keeps C as a candidate (coalesced, not cancelled) and adds T1.
      await d.go(const Duration(seconds: 15));
      expect(source.calls.length, 2);
      expect(
        source.calls[0].cancel.cancelled,
        isFalse,
        reason: 'shared identity stays in flight',
      );
      expect(source.calls[1].candidates.first, 'T1');
      expect(source.active, 2);
      expect(source.maxActive, 2);
      expect(d.stats.latest!.maxInFlight, 2);

      // Third target: T1 and C are still candidates, T2 is the wanted one; both
      // slots are busy so T2 must wait in the queue (no third call, no overflow).
      await d.go(const Duration(seconds: 25));
      expect(
        source.calls.length,
        2,
        reason: 'queued behind the concurrency cap',
      );
      expect(source.active, 2);
      expect(source.maxActive, TimelineBudget.maxConcurrentLoads);
      expect(d.stats.latest!.maxInFlight, lessThanOrEqualTo(2));

      // C settles empty: not cached, slot free -> queued T2 starts, newer than T1.
      source.completeNull(source.calls[0]);
      await tester.pump();
      expect(source.calls.length, 3);
      expect(source.calls[2].candidates.first, 'T2');
      expect(source.active, 2);
      expect(source.maxActive, 2);
      expect(d.badge(), '0:25');

      // T1 settles empty, T2 settles with a real image -> T2 is shown.
      source.completeNull(source.calls[1]);
      await tester.pump();
      final GatedCall t2Call = source.calls[2];
      source.completeCall(t2Call, identity: 'T2');
      await tester.pump();
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'T2');
      expect(d.stats.latest!.displayedTargetMs, 25000);
      expect(
        source.maxActive,
        lessThanOrEqualTo(TimelineBudget.maxConcurrentLoads),
      );
      expect(source.hostDisposed, isFalse);
    },
  );

  testWidgets(
    'load timeout at 5s cancels the source token, counts an error and keeps the time',
    (tester) async {
      final GatedIdentifiedSource source = GatedIdentifiedSource(
        tiles: (Duration t) => <Object>['slow:${t.inSeconds}'],
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 30));
      expect(source.calls.length, 1);
      expect(source.calls.single.cancel.cancelled, isFalse);
      expect(d.badge(), '0:30');

      // d.go already advanced 100ms: debounce fired at +80ms, so the 5s deadline
      // is 4980ms of virtual time away from here.
      await tester.pump(const Duration(milliseconds: 4979));
      expect(source.calls.single.cancel.cancelled, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(source.calls.single.cancel.cancelled, isTrue);
      expect(d.stats.latest!.loadErrors, 1);
      expect(d.stats.latest!.cancellations, 1);
      expect(
        d.badge(),
        '0:30',
        reason: 'time remains visible while image failed',
      );
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);

      // A late completion after the timeout is stale: no cache, no display, no retry.
      await settleImages(tester, rounds: 0);
      source.completeCall(source.calls.single);
      await tester.pump();
      await settleImages(tester, rounds: 2);
      expect(d.stats.latest!.staleResultsDiscarded, 1);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.badge(), '0:30');
      await d.go(const Duration(seconds: 30));
      expect(source.calls.length, 1, reason: 'failed identity is not retried');
    },
  );

  testWidgets('sessionKey change clears cache and cancels in-flight loads', (
    tester,
  ) async {
    final GatedIdentifiedSource source = GatedIdentifiedSource(
      tiles: (Duration t) => <Object>['tile:${t.inSeconds ~/ 10}'],
    );
    final Driver d = Driver(tester, source: source);
    await d.pump();

    // Cache one image first.
    await d.go(const Duration(seconds: 3));
    final GatedCall first = source.calls[0];
    source.completeCall(first, identity: 'tile:0');
    await tester.pump();
    await settleImages(tester);
    expect(d.stats.latest!.displayedIdentity, 'tile:0');
    expect(d.stats.latest!.cacheEntries, 1);

    // Start another target and leave it in flight.
    await d.go(const Duration(seconds: 25));
    expect(source.calls.length, 2);
    expect(d.stats.latest!.cacheBytes, greaterThan(0));

    d.sessionKey = 'session-2';
    await d.pump(advance: const Duration(milliseconds: 10));
    expect(source.calls[1].cancel.cancelled, isTrue);
    expect(d.stats.latest!.sessionChanges, 1);
    expect(d.stats.latest!.cancellations, 1);
    expect(d.stats.latest!.cacheEntries, 0);
    expect(d.stats.latest!.cacheBytes, 0);
    expect(d.stats.latest!.displayedIdentity, isNull);
    expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
    expect(d.badge(), '0:25');

    // Late result from the old session is discarded.
    source.completeCall(source.calls[1], identity: 'tile:2');
    await tester.pump();
    await settleImages(tester, rounds: 2);
    expect(d.stats.latest!.staleResultsDiscarded, 1);
    expect(d.stats.latest!.cacheEntries, 0);
    expect(d.stats.latest!.displayedIdentity, isNull);

    // New session fetches fresh (cache was cleared even for tile:0).
    await d.go(const Duration(seconds: 3));
    expect(source.calls.length, 3);
  });

  testWidgets(
    'source replacement cancels old requests and never disposes the host source',
    (tester) async {
      final GatedIdentifiedSource first = GatedIdentifiedSource(
        tiles: (Duration t) => <Object>['a:${t.inSeconds}'],
      );
      final GatedIdentifiedSource second = GatedIdentifiedSource(
        tiles: (Duration t) => <Object>['b:${t.inSeconds}'],
      );
      final Driver d = Driver(tester, source: first);
      await d.pump();
      await d.go(const Duration(seconds: 10));
      expect(first.calls.length, 1);
      expect(d.stats.latest!.displayedIdentity, isNull);

      d.source = second;
      await d.pump(advance: const Duration(milliseconds: 100));
      expect(first.calls.single.cancel.cancelled, isTrue);
      expect(first.hostDisposed, isFalse);
      expect(first.loadsStarted, 1, reason: 'old source receives no new call');
      expect(second.calls.length, 1);
      expect(second.calls.single.candidates.first, 'b:10');

      // Old source's late answer is ignored.
      first.completeCall(first.calls.single, identity: 'a:10');
      await tester.pump();
      await settleImages(tester, rounds: 2);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.stats.latest!.staleResultsDiscarded, 1);

      second.completeCall(second.calls.single, identity: 'b:10');
      await tester.pump();
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'b:10');
      expect(second.hostDisposed, isFalse);
    },
  );

  testWidgets(
    'target set to null cancels in-flight loads and starts no request',
    (tester) async {
      final GatedIdentifiedSource source = GatedIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:${t.inSeconds ~/ 10}'],
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 12));
      expect(source.calls.length, 1);

      await d.go(null);
      expect(source.calls.single.cancel.cancelled, isTrue);
      expect(d.stats.latest!.cancellations, 1);
      expect(d.badge(), '<none>');
      expect(d.stats.latest!.displayedTargetMs, isNull);
      expect(d.stats.latest!.displayedIdentity, isNull);

      // Late bytes from the cancelled target are not shown.
      source.completeCall(source.calls.single, identity: 'tile:1');
      await tester.pump();
      await settleImages(tester, rounds: 2);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(find.byKey(const Key('timeline-preview-time')), findsNothing);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);

      // Advance virtual time: still no further requests.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 10));
      expect(source.calls.length, 1);
      expect(d.stats.latest!.requestsScheduled, 1);
    },
  );

  testWidgets(
    'cached candidate shows immediately when a new target still contains it',
    (tester) async {
      // Target 12s: candidates [tile:1, chapter:cover]. Target 33s: [tile:3, tile:1, chapter:cover]
      // Reversed priority: the newer target's own tile is missing, so the cached
      // lower-priority candidate is shown without another source call.
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) {
          if (t.inSeconds == 12) return <Object>['tile:1', 'chapter:c'];
          return <Object>['tile:3', 'tile:1', 'chapter:c'];
        },
        bytesPerTile: (Object id) => id == 'tile:1'
            ? solidPng(160, 90, 200, 40, 40)
            : solidPng(160, 90, 40, 40, 200),
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 12));
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'tile:1');
      final int calls = source.loadIdentifiedCalls;

      await d.go(
        const Duration(seconds: 33),
        advance: const Duration(milliseconds: 1),
      );
      // Same frame as the target change: cached candidate is displayed at once.
      expect(find.byKey(const Key('timeline-preview-image')), findsOneWidget);
      expect(d.stats.latest!.displayedIdentity, 'tile:1');
      expect(d.badge(), '0:33');
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        source.loadIdentifiedCalls,
        calls,
        reason: 'cached candidate covers target',
      );
    },
  );

  testWidgets(
    'new target without cached candidate removes the old image in the same frame',
    (tester) async {
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:${t.inSeconds ~/ 10}'],
        bytesPerTile: (Object id) => solidPng(160, 90, 20, 200, 120),
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 12));
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'tile:1');

      // Fast reverse move to a tile that is not cached: image disappears at once.
      d.target = const Duration(seconds: 2);
      await tester.pumpWidget(
        layerHarness(
          width: d.width,
          height: d.height,
          sessionKey: d.sessionKey,
          duration: d.duration,
          target: d.target,
          trackInset: d.trackInset,
          spaceAbove: d.spaceAbove,
          source: source,
          onStats: d.stats.call,
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(d.stats.latest!.displayedTargetMs, 2000);
      expect(d.badge(), '0:02');
      // Cache itself survives the move for a later revisit.
      expect(d.stats.latest!.cacheEntries, 1);

      await tester.pump(const Duration(milliseconds: 100));
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 'tile:0');
    },
  );

  testWidgets(
    'LRU entry budget (lowMemory 6 entries) evicts least recently used',
    (tester) async {
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['t:${t.inSeconds}'],
        bytesPerTile: (Object id) => solidPng(32, 18, 100, 100, 100),
      );
      final Driver d = Driver(tester, source: source, lowMemory: true);
      await d.pump();
      for (int i = 1; i <= 6; i++) {
        await d.go(Duration(seconds: i));
        await settleImages(tester);
      }
      expect(d.stats.latest!.cacheEntries, 6);
      expect(d.stats.latest!.loadsStarted, 6);
      expect(d.stats.latest!.cacheEvictions, 0);
      expect(d.stats.latest!.displayedIdentity, 't:6');

      // Revisit 1: hit, touches t:1 to most-recently-used; t:2 is now LRU.
      await d.go(const Duration(seconds: 1));
      expect(d.stats.latest!.displayedIdentity, 't:1');
      expect(
        d.stats.latest!.loadsStarted,
        6,
        reason: 'cache hit must not call source',
      );
      expect(d.stats.latest!.cacheEntries, 6);

      // Add t:7: evicts exactly one entry (the LRU, t:2).
      await d.go(const Duration(seconds: 7));
      await settleImages(tester);
      expect(d.stats.latest!.cacheEntries, 6);
      expect(d.stats.latest!.cacheEvictions, 1);
      expect(d.stats.latest!.loadsStarted, 7);

      // t:1 survived (was touched): still a hit.
      await d.go(const Duration(seconds: 1));
      expect(d.stats.latest!.displayedIdentity, 't:1');
      expect(d.stats.latest!.loadsStarted, 7);

      // t:2 was the victim: revisiting it must call the source again.
      await d.go(const Duration(seconds: 2));
      expect(d.stats.latest!.loadsStarted, 8);
      expect(d.stats.latest!.cacheEvictions, 2);
      expect(d.stats.latest!.cacheEntries, 6);
      await settleImages(tester);
      expect(d.stats.latest!.displayedIdentity, 't:2');
    },
  );

  testWidgets('normal entry budget caps at 24 entries', (tester) async {
    final FakeIdentifiedSource source = FakeIdentifiedSource(
      tiles: (Duration t) => <Object>['n:${t.inSeconds}'],
      bytesPerTile: (Object id) => solidPng(24, 14, 120, 90, 60),
    );
    final Driver d = Driver(tester, source: source);
    await d.pump();
    for (int i = 1; i <= 30; i++) {
      await d.go(Duration(seconds: i));
      await settleImages(tester, rounds: 2);
    }
    expect(d.stats.latest!.cacheEntries, TimelineBudget.maxCacheEntries);
    expect(d.stats.latest!.cacheEntries, 24);
    expect(d.stats.latest!.cacheEvictions, 6);
    expect(d.stats.latest!.loadsStarted, 30);
    expect(
      d.stats.latest!.cacheBytes,
      lessThanOrEqualTo(TimelineBudget.maxCacheBytes),
    );
    expect(d.stats.latest!.displayedIdentity, 'n:30');
  });

  testWidgets(
    'lowMemory byte budget (512KiB) evicts encoded entries over the limit',
    (tester) async {
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['big:${t.inSeconds}'],
        bytesPerTile: (Object id) {
          final int seed = int.parse((id as String).split(':').last);
          return noisePng(200, 200, seed);
        },
      );
      final int sampleBytes = noisePng(200, 200, 1).length;
      expect(sampleBytes, greaterThan(100 * 1024));
      final Driver d = Driver(tester, source: source, lowMemory: true);
      await d.pump();
      for (int i = 1; i <= 6; i++) {
        await d.go(Duration(seconds: i));
        await settleImages(tester);
        expect(
          d.stats.latest!.cacheBytes,
          lessThanOrEqualTo(TimelineBudget.lowMemoryMaxCacheBytes),
          reason: 'byte budget must hold after every insert',
        );
      }
      expect(d.stats.latest!.cacheEvictions, greaterThanOrEqualTo(1));
      expect(
        d.stats.latest!.cacheEntries,
        lessThanOrEqualTo(TimelineBudget.lowMemoryMaxCacheEntries),
      );
      expect(
        d.stats.latest!.cacheBytes,
        lessThanOrEqualTo(TimelineBudget.lowMemoryMaxCacheBytes),
      );
      expect(d.stats.latest!.displayedIdentity, 'big:6');
    },
  );

  testWidgets(
    'bad bytes decode failure is not retried and only time stays visible',
    (tester) async {
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['same:tile'],
        bytesPerTile: (Object id) =>
            Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]),
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 5));
      await settleImages(tester);
      expect(source.loadIdentifiedCalls, 1);
      expect(d.stats.latest!.loadErrors, 1);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.stats.latest!.cacheBytes, 0);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
      expect(d.badge(), '0:05');

      // Same identity for a different target: still no retry.
      await d.go(const Duration(seconds: 15));
      await settleImages(tester, rounds: 2);
      expect(source.loadIdentifiedCalls, 1);
      expect(d.stats.latest!.loadErrors, 1);
      expect(d.badge(), '0:15');

      // Same target again: no retry.
      await d.go(const Duration(seconds: 5));
      await settleImages(tester, rounds: 2);
      expect(source.loadIdentifiedCalls, 1);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
    },
  );

  testWidgets(
    'null and throwing sources fail soft, count errors only for exceptions, never retry',
    (tester) async {
      // null -> missing preview, not an error, no retry
      final FakeIdentifiedSource empty = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['missing:tile'],
        bytesPerTile: (Object id) => null,
      );
      final Driver d = Driver(tester, source: empty);
      await d.pump();
      await d.go(const Duration(seconds: 7));
      await settleImages(tester, rounds: 2);
      expect(empty.loadIdentifiedCalls, 1);
      expect(d.stats.latest!.loadErrors, 0);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(d.badge(), '0:07');
      await d.go(const Duration(seconds: 17));
      await settleImages(tester, rounds: 2);
      expect(
        empty.loadIdentifiedCalls,
        1,
        reason: 'missing identity is not retried',
      );

      // throwing -> caught, counted as load error, time remains
      final FakeIdentifiedSource throwing = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['boom'],
      );
      final FakePlainSource plainThrows = FakePlainSource((
        Duration t,
        TimelineCancel c,
      ) async {
        throw StateError('boom');
      });
      final Driver d2 = Driver(
        tester,
        source: plainThrows,
        layerKey: const ValueKey<String>('fresh-layer'),
      );
      await d2.pump();
      await d2.go(const Duration(seconds: 9));
      await settleImages(tester, rounds: 3);
      expect(tester.takeException(), isNull);
      expect(plainThrows.loadCalls.length, 1);
      expect(d2.stats.latest!.loadErrors, 1);
      expect(d2.stats.latest!.displayedIdentity, isNull);
      expect(d2.badge(), '0:09');
      expect(d2.stats.latest!.loadsStarted, 1);
      expect(throwing.loadIdentifiedCalls, 0);
    },
  );

  testWidgets(
    'identified result with an identity outside the request candidates is discarded',
    (tester) async {
      final GatedIdentifiedSource source = GatedIdentifiedSource(
        tiles: (Duration t) => <Object>['allowed'],
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 4));
      source.completeCall(source.calls.single, identity: 'rogue');
      await tester.pump();
      await settleImages(tester, rounds: 2);
      expect(d.stats.latest!.staleResultsDiscarded, 1);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.badge(), '0:04');
    },
  );

  testWidgets(
    'layer dispose cancels in-flight loads and late completions never setState',
    (tester) async {
      final GatedIdentifiedSource source = GatedIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:${t.inSeconds}'],
      );
      final Driver d = Driver(tester, source: source);
      await d.pump();
      await d.go(const Duration(seconds: 8));
      expect(source.calls.length, 1);

      // Unmount the layer entirely.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(source.calls.single.cancel.cancelled, isTrue);
      expect(source.hostDisposed, isFalse);
      expect(tester.takeException(), isNull);

      // Late completion after dispose: no exception, no rebuild, no cache.
      source.completeCall(source.calls.single, identity: 'tile:0');
      await tester.pump();
      await settleImages(tester, rounds: 2);
      expect(tester.takeException(), isNull);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.stats.latest!.displayedIdentity, isNull);
      expect(source.loadsStarted, 1);
    },
  );

  testWidgets(
    'oversize encoded bytes are decoded for display without entering the cache',
    (tester) async {
      final Uint8List huge = noisePng(
        520,
        420,
        7,
      ); // ~650KB > 512KiB lowMemory budget
      expect(huge.length, greaterThan(TimelineBudget.lowMemoryMaxCacheBytes));
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['huge'],
        bytesPerTile: (Object id) => huge,
      );
      final Driver d = Driver(tester, source: source, lowMemory: true);
      await d.pump();
      await d.go(const Duration(seconds: 5));
      await settleImages(tester, rounds: 8);
      expect(d.stats.latest!.cacheEntries, 0);
      expect(d.stats.latest!.cacheBytes, 0);
      expect(d.stats.latest!.displayedIdentity, 'huge');
      expect(find.byKey(const Key('timeline-preview-image')), findsOneWidget);
      final RawImage raw = tester.widget<RawImage>(
        find.byKey(const Key('timeline-preview-image')),
      );
      expect(
        raw.image!.width,
        lessThanOrEqualTo(TimelineBudget.lowMemoryMaxDecodeWidth),
      );
      expect(
        raw.image!.height,
        lessThanOrEqualTo(TimelineBudget.lowMemoryMaxDecodeHeight),
      );
    },
  );
}
