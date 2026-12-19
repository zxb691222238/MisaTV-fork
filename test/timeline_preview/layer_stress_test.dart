import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'layer_test_support.dart';

/// One layer instance whose inputs are driven step by step with virtual time.
class _Rig {
  _Rig(this.tester, {required this.source}) {
    stats = StatsSink();
  }

  final WidgetTester tester;
  TimelineSource? source;
  Object sessionKey = 'stress-session-1';
  Duration duration = const Duration(seconds: 200);
  Duration? target;
  late final StatsSink stats;
  int targetChanges = 0;

  Future<void> pumpWidget({Duration advance = Duration.zero}) async {
    await tester.pumpWidget(
      layerHarness(
        width: 400,
        height: 180,
        sessionKey: sessionKey,
        duration: duration,
        target: target,
        trackInset: 12,
        spaceAbove: 130,
        source: source,
        onStats: stats.call,
      ),
    );
    if (advance > Duration.zero) {
      await tester.pump(advance);
    } else {
      await tester.pump();
    }
  }

  Future<void> setTarget(
    Duration? next, {
    Duration advance = Duration.zero,
  }) async {
    target = next;
    if (next != null) targetChanges++;
    await pumpWidget(advance: advance);
  }

  Future<void> changeSession(
    Object next, {
    Duration advance = Duration.zero,
  }) async {
    sessionKey = next;
    await pumpWidget(advance: advance);
  }

  Future<void> changeSource(
    TimelineSource? next, {
    Duration advance = Duration.zero,
  }) async {
    source = next;
    await pumpWidget(advance: advance);
  }

  Future<void> setLowMemory() async {}

  String badge() {
    final Finder f = find.byKey(const Key('timeline-preview-time'));
    if (f.evaluate().isEmpty) return '<none>';
    return tester.widget<Text>(f).data ?? '<null>';
  }
}

void main() {
  testWidgets('virtual-time stress: >=100 target changes across forward, reverse, repeats, '
      'slow-then-fast, source/session switches, null target and dispose', (tester) async {
    // Controlled identified source: candidates are deterministic tiles; every
    // call waits on a Completer so the test decides who finishes late.
    List<Object> tilesFor(Duration t) {
      final int tile = t.inSeconds ~/ 10;
      return <Object>['stress:tile:$tile'];
    }

    final GatedIdentifiedSource sourceA = GatedIdentifiedSource(
      tiles: tilesFor,
    );
    final GatedIdentifiedSource sourceB = GatedIdentifiedSource(
      tiles: (Duration t) => <Object>['stressB:tile:${t.inSeconds ~/ 10}'],
    );
    final Uint8List imageBytes = solidPng(160, 90, 90, 170, 230);
    final _Rig rig = _Rig(tester, source: sourceA);
    await rig.pumpWidget();
    await tester.pump(const Duration(milliseconds: 100));
    int changesBefore = rig.targetChanges;

    // Phase 1: forward scan over 0..79s in 1s steps, sub-debounce presses.
    for (int s = 0; s <= 79; s++) {
      await rig.setTarget(
        Duration(seconds: s),
        advance: const Duration(milliseconds: 20),
      );
    }
    // A request starts only after the quiet window.
    expect(
      sourceA.calls.length,
      0,
      reason: 'forward scan changes land inside the quiet window',
    );
    await tester.pump(const Duration(milliseconds: 90));
    expect(
      sourceA.calls.length,
      1,
      reason: 'forward scan coalesces into one load',
    );
    expect(sourceA.calls.single.target, const Duration(seconds: 79));
    expect(rig.badge(), '1:19');
    // Complete the first scan request; then settle the decoder for cached tiles.
    sourceA.completeCall(sourceA.calls[0], bytes: imageBytes);
    await tester.pump();
    await settleImages(tester);
    expect(rig.stats.latest!.displayedIdentity, 'stress:tile:7');

    // Phase 2: reverse scan 79..0 with slower pacing so most tiles get requested.
    for (int s = 79; s >= 0; s--) {
      await rig.setTarget(
        Duration(seconds: s),
        advance: const Duration(milliseconds: 30),
      );
      // Complete whatever just started so the pipeline keeps moving.
      for (final GatedCall c in sourceA.calls) {
        if (!c.completer.isCompleted) {
          sourceA.completeCall(c, bytes: imageBytes);
        }
      }
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 120));
    for (final GatedCall c in sourceA.calls) {
      if (!c.completer.isCompleted) sourceA.completeCall(c, bytes: imageBytes);
    }
    await tester.pump();
    await settleImages(tester);
    expect(rig.badge(), '0:00');
    expect(rig.targetChanges - changesBefore, greaterThan(100));

    // Phase 3: repeat one target 12 times: the first settle may fetch it once
    // (the reverse scan can have evicted it), repeats add no further call.
    await rig.setTarget(
      const Duration(seconds: 33),
      advance: const Duration(milliseconds: 90),
    );
    for (final GatedCall c in sourceA.calls) {
      if (!c.completer.isCompleted) sourceA.completeCall(c, bytes: imageBytes);
    }
    await tester.pump();
    await settleImages(tester);
    final int callsBeforeRepeat = sourceA.calls.length;
    for (int i = 0; i < 12; i++) {
      await rig.setTarget(
        const Duration(seconds: 33),
        advance: const Duration(milliseconds: 20),
      );
    }
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      sourceA.calls.length,
      callsBeforeRepeat,
      reason: 'repeated target must be served from cache',
    );
    expect(rig.stats.latest!.displayedIdentity, 'stress:tile:3');

    // Phase 4: slow start then fast sweep. A slow request on tile "90s" is held
    // in flight; rapid changes move away (cancelling it), then settle on 150s.
    await rig.setTarget(const Duration(seconds: 90));
    await tester.pump(const Duration(milliseconds: 90));
    final GatedCall slowCall = sourceA.calls.last;
    expect(slowCall.target, const Duration(seconds: 90));
    expect(slowCall.cancel.cancelled, isFalse);
    for (int s = 91; s <= 149; s += 2) {
      await rig.setTarget(
        Duration(seconds: s),
        advance: const Duration(milliseconds: 10),
      );
    }
    expect(
      slowCall.cancel.cancelled,
      isTrue,
      reason: 'superseded slow request cancelled',
    );
    await rig.setTarget(
      const Duration(seconds: 150),
      advance: const Duration(milliseconds: 120),
    );
    final GatedCall fastCall = sourceA.calls.last;
    expect(fastCall.target, const Duration(seconds: 150));
    expect(fastCall.cancel.cancelled, isFalse);
    // Complete the fast request first.
    sourceA.completeCall(fastCall, bytes: imageBytes);
    await tester.pump();
    await settleImages(tester);
    expect(rig.stats.latest!.displayedIdentity, 'stress:tile:15');
    expect(rig.stats.latest!.displayedTargetMs, 150000);
    // The old slow request returns late: must be discarded and not shown.
    final int staleBefore = rig.stats.latest!.staleResultsDiscarded;
    sourceA.completeCall(
      slowCall,
      bytes: imageBytes,
      identity: 'stress:tile:9',
    );
    await tester.pump();
    await settleImages(tester, rounds: 2);
    expect(rig.stats.latest!.staleResultsDiscarded, greaterThan(staleBefore));
    expect(rig.stats.latest!.displayedIdentity, 'stress:tile:15');
    expect(rig.stats.latest!.cacheEntries, isNot(contains('stress:tile:9')));

    // Phase 5: source switch while a call is in flight on sourceA.
    await rig.setTarget(const Duration(seconds: 161));
    await tester.pump(const Duration(milliseconds: 90));
    final GatedCall preSwitch = sourceA.calls.last;
    expect(preSwitch.cancel.cancelled, isFalse);
    final int callsA = sourceA.calls.length;
    await rig.changeSource(sourceB, advance: const Duration(milliseconds: 100));
    expect(preSwitch.cancel.cancelled, isTrue);
    expect(sourceB.calls.length, 1);
    expect(sourceB.calls.single.candidates.first, 'stressB:tile:16');
    expect(sourceA.calls.length, callsA, reason: 'old source no longer called');
    // Late result from the old source is discarded.
    sourceA.completeCall(preSwitch, bytes: imageBytes);
    await tester.pump();
    await settleImages(tester, rounds: 2);
    expect(rig.stats.latest!.displayedIdentity, isNull);
    // Complete the new source request.
    sourceB.completeCall(sourceB.calls.single, bytes: imageBytes);
    await tester.pump();
    await settleImages(tester);
    expect(rig.stats.latest!.displayedIdentity, 'stressB:tile:16');

    // Phase 6: sessionKey change while sourceB has a request in flight.
    await rig.setTarget(const Duration(seconds: 172));
    await tester.pump(const Duration(milliseconds: 90));
    final GatedCall beforeSession = sourceB.calls.last;
    expect(beforeSession.cancel.cancelled, isFalse);
    await rig.changeSession(
      'stress-session-2',
      advance: const Duration(milliseconds: 10),
    );
    expect(beforeSession.cancel.cancelled, isTrue);
    expect(rig.stats.latest!.sessionChanges, 1);
    expect(rig.stats.latest!.cacheEntries, 0);
    expect(rig.stats.latest!.cacheBytes, 0);
    expect(rig.stats.latest!.displayedIdentity, isNull);
    sourceB.completeCall(beforeSession, bytes: imageBytes);
    await tester.pump();
    await settleImages(tester, rounds: 2);
    expect(rig.stats.latest!.displayedIdentity, isNull);

    // Recover in the new session: fetch 172s again and complete it.
    await rig.setTarget(
      const Duration(seconds: 173),
      advance: const Duration(milliseconds: 90),
    );
    final GatedCall newSessionCall = sourceB.calls.last;
    expect(newSessionCall.target, const Duration(seconds: 173));
    sourceB.completeCall(newSessionCall, bytes: imageBytes);
    await tester.pump();
    await settleImages(tester);
    expect(rig.stats.latest!.displayedIdentity, 'stressB:tile:17');
    expect(rig.stats.latest!.displayedTargetMs, 173000);

    // Phase 7: target cleared while a request is in flight -> cancel, no new call.
    await rig.setTarget(const Duration(seconds: 184));
    await tester.pump(const Duration(milliseconds: 90));
    final GatedCall beforeNull = sourceB.calls.last;
    final int callsBeforeNull = sourceB.calls.length;
    await rig.setTarget(null);
    expect(beforeNull.cancel.cancelled, isTrue);
    expect(rig.badge(), '<none>');
    expect(rig.stats.latest!.displayedTargetMs, isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      sourceB.calls.length,
      callsBeforeNull,
      reason: 'null target starts nothing',
    );
    sourceB.completeCall(beforeNull, bytes: imageBytes);
    await tester.pump();
    await settleImages(tester, rounds: 2);
    expect(rig.stats.latest!.displayedIdentity, isNull);

    // Phase 8: start a request, then dispose the layer; complete late after dispose.
    await rig.setTarget(const Duration(seconds: 137));
    await tester.pump(const Duration(milliseconds: 90));
    final GatedCall beforeDispose = sourceB.calls.last;
    expect(beforeDispose.cancel.cancelled, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(beforeDispose.cancel.cancelled, isTrue);
    expect(tester.takeException(), isNull);
    // Late completion after dispose must not throw or mutate anything.
    sourceB.completeCall(beforeDispose, bytes: imageBytes);
    await tester.pump();
    expect(tester.takeException(), isNull);
    final TimelinePreviewStats sessionOne = rig.stats.latest!;
    final String sessionOneLine =
        'STRESS_STATS_SESSION1 loadsStarted=${sessionOne.loadsStarted} '
        'scheduled=${sessionOne.requestsScheduled} maxInFlight=${sessionOne.maxInFlight} '
        'cancellations=${sessionOne.cancellations} cacheHits=${sessionOne.cacheHits} '
        'cacheMisses=${sessionOne.cacheMisses} cacheEvictions=${sessionOne.cacheEvictions} '
        'loadErrors=${sessionOne.loadErrors} staleResultsDiscarded=${sessionOne.staleResultsDiscarded} '
        'sessionChanges=${sessionOne.sessionChanges} cacheEntries=${sessionOne.cacheEntries} '
        'cacheBytes=${sessionOne.cacheBytes} displayedTargetMs=${sessionOne.displayedTargetMs} '
        'displayedIdentity=${sessionOne.displayedIdentity}';
    debugPrint(sessionOneLine);
    expect(
      sessionOne.maxInFlight,
      lessThanOrEqualTo(TimelineBudget.maxConcurrentLoads),
    );
    expect(sessionOne.cancellations, greaterThan(0));
    expect(sessionOne.staleResultsDiscarded, greaterThan(0));
    expect(sessionOne.sessionChanges, greaterThanOrEqualTo(1));
    // The last stats snapshot is emitted before unmount; the image had been
    // detached when the target moved on, and the dispose cancel is verified on
    // the source token above.
    expect(sessionOne.displayedIdentity, isNull);
    expect(sessionOne.loadsStarted, 11);
    expect(sessionOne.requestsScheduled, 11);
    expect(sessionOne.cacheHits, greaterThan(0));
    expect(sessionOne.cacheMisses, greaterThan(0));
    expect(sessionOne.maxInFlight, 1);
    // Final layer: same session, fresh instance. The last valid target (137s)
    // must resolve to its own tile identity; earlier late results must not appear.
    final GatedIdentifiedSource finalSource = GatedIdentifiedSource(
      tiles: (Duration t) => <Object>['stressB:tile:${t.inSeconds ~/ 10}'],
    );
    await tester.pumpWidget(
      layerHarness(
        width: 400,
        height: 180,
        sessionKey: 'stress-session-final',
        duration: const Duration(seconds: 200),
        target: const Duration(seconds: 137),
        trackInset: 12,
        spaceAbove: 130,
        source: finalSource,
        onStats: rig.stats.call,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(finalSource.calls.length, 1);
    for (final GatedCall c in finalSource.calls) {
      if (!c.completer.isCompleted) {
        finalSource.completeCall(c, bytes: imageBytes);
      }
    }
    await tester.pump();
    await settleImages(tester);
    expect(rig.stats.latest!.displayedTargetMs, 137000);
    expect(rig.stats.latest!.displayedIdentity, 'stressB:tile:13');
    expect(tester.takeException(), isNull);

    final TimelinePreviewStats s = rig.stats.latest!;
    debugPrint(sessionOneLine);
    final String counters =
        'STRESS_STATS targetChanges=${rig.targetChanges} '
        'callsA=${sourceA.calls.length} callsB=${sourceB.calls.length} '
        'callsFinal=${finalSource.calls.length} '
        'loadsStarted=${s.loadsStarted} scheduled=${s.requestsScheduled} '
        'maxInFlight=${s.maxInFlight} cancellations=${s.cancellations} '
        'cacheHits=${s.cacheHits} cacheMisses=${s.cacheMisses} '
        'cacheEvictions=${s.cacheEvictions} loadErrors=${s.loadErrors} '
        'staleResultsDiscarded=${s.staleResultsDiscarded} '
        'sessionChanges=${s.sessionChanges} '
        'cacheEntries=${s.cacheEntries} cacheBytes=${s.cacheBytes} '
        'displayedTargetMs=${s.displayedTargetMs} '
        'displayedIdentity=${s.displayedIdentity}';
    debugPrint(counters);

    expect(rig.targetChanges, greaterThanOrEqualTo(100));
    expect(s.maxInFlight, lessThanOrEqualTo(TimelineBudget.maxConcurrentLoads));
    expect(
      sourceA.maxActive,
      lessThanOrEqualTo(TimelineBudget.maxConcurrentLoads),
    );
    expect(
      sourceB.maxActive,
      lessThanOrEqualTo(TimelineBudget.maxConcurrentLoads),
    );
    expect(s.loadsStarted, 1);
    expect(s.displayedTargetMs, 137000);
    expect(s.displayedIdentity, 'stressB:tile:13');
    expect(s.cacheEntries, 1, reason: 'only the final target tile is cached');
    expect(s.cacheBytes, imageBytes.length);
    expect(rig.badge(), '2:17');
  });

  testWidgets(
    'preview off vs on: fake source call and byte counters (simulation only)',
    (tester) async {
      // These counters come from a FAKE source (simulated). They do not measure
      // device network traffic or process memory.
      Future<(int calls, int bytes)> run({required bool previewOn}) async {
        final FakeIdentifiedSource fake = FakeIdentifiedSource(
          tiles: (Duration t) => <Object>['compare:${t.inSeconds ~/ 10}'],
          bytesPerTile: (Object id) => solidPng(160, 90, 60, 160, 220),
        );
        for (int i = 0; i < 120; i++) {
          final Duration target = Duration(seconds: (i * 7) % 180);
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: SizedBox(
                width: 400,
                height: 160,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    const Positioned.fill(
                      child: ColoredBox(color: Color(0xFF203040)),
                    ),
                    if (previewOn)
                      Positioned.fill(
                        child: TimelinePreviewLayer(
                          sessionKey: previewOn ? 'compare-on' : 'compare-off',
                          duration: const Duration(minutes: 4),
                          target: target,
                          trackInset: 12,
                          spaceAbove: 110,
                          marks: const <TimelineMark>[
                            TimelineMark(
                              at: Duration(seconds: 20),
                              kind: TimelineMarkKind.bookmark,
                            ),
                          ],
                          source: fake,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        if (previewOn) {
          await tester.pump(const Duration(milliseconds: 120));
          await settleImages(tester, rounds: 3);
        }
        return (fake.loadIdentifiedCalls, fake.bytesServed);
      }

      final (int offCalls, int offBytes) = await run(previewOn: false);
      expect(tester.takeException(), isNull);
      final (int onCalls, int onBytes) = await run(previewOn: true);
      expect(tester.takeException(), isNull);
      debugPrint(
        'ON_OFF_COMPARE (fake source simulation; NOT measured device traffic or '
        'process memory) changes=120 previewOff: calls=$offCalls bytes=$offBytes '
        'previewOn: calls=$onCalls bytes=$onBytes',
      );
      expect(offCalls, 0);
      expect(offBytes, 0);
      expect(onCalls, greaterThan(0));
      expect(onBytes, greaterThan(0));
    },
  );
}
