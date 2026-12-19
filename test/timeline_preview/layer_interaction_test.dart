import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'layer_test_support.dart';

class _Counts {
  int taps = 0;
  int panStarts = 0;
  int panUpdates = 0;
  int keys = 0;
}

class _InputProbe extends StatefulWidget {
  const _InputProbe({required this.counts});

  final _Counts counts;

  @override
  State<_InputProbe> createState() => _InputProbeState();
}

class _InputProbeState extends State<_InputProbe> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'probe-focus');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      setState(() => widget.counts.keys++);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: GestureDetector(
        key: const Key('probe-gesture'),
        behavior: HitTestBehavior.opaque,
        onTapDown: (TapDownDetails d) => setState(() => widget.counts.taps++),
        onPanStart: (DragStartDetails d) =>
            setState(() => widget.counts.panStarts++),
        onPanUpdate: (DragUpdateDetails d) =>
            setState(() => widget.counts.panUpdates++),
        child: const ColoredBox(
          key: Key('probe-box'),
          color: Color(0xFF203040),
          child: SizedBox.expand(),
        ),
      ),
    );
  }
}

class _Fixture extends StatelessWidget {
  const _Fixture({
    required this.counts,
    required this.target,
    required this.showOverlay,
    this.source,
  });

  final _Counts counts;
  final Duration? target;
  final bool showOverlay;
  final TimelineSource? source;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 360,
          height: 120,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Positioned.fill(child: _InputProbe(counts: counts)),
              if (showOverlay)
                Positioned.fill(
                  child: TimelinePreviewLayer(
                    key: const Key('layer'),
                    sessionKey: 'interaction',
                    duration: const Duration(minutes: 2),
                    target: target,
                    trackInset: 12,
                    spaceAbove: 80,
                    marks: const <TimelineMark>[
                      TimelineMark(
                        at: Duration(seconds: 30),
                        kind: TimelineMarkKind.bookmark,
                      ),
                      TimelineMark(
                        at: Duration(seconds: 40),
                        kind: TimelineMarkKind.chapter,
                      ),
                      TimelineMark(
                        at: Duration(seconds: 50),
                        kind: TimelineMarkKind.introEnd,
                      ),
                      TimelineMark(
                        at: Duration(seconds: 60),
                        kind: TimelineMarkKind.outroStart,
                      ),
                    ],
                    source: source,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

int _semanticsNodeCount(SemanticsNode node) {
  int count = 1;
  node.visitChildren((SemanticsNode child) {
    count += _semanticsNodeCount(child);
    return true;
  });
  return count;
}

void main() {
  testWidgets(
    'overlay lets pointer, drag, focus and keys reach underlying control',
    (tester) async {
      final _Counts counts = _Counts();
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['tile:${t.inSeconds ~/ 10}'],
        bytesPerTile: (Object id) => solidPng(160, 90, 200, 80, 40),
      );
      await tester.pumpWidget(
        _Fixture(
          counts: counts,
          target: const Duration(seconds: 45),
          showOverlay: true,
          source: source,
        ),
      );
      expect(find.byKey(const Key('layer')), findsOneWidget);
      expect(find.text('0:45'), findsOneWidget);
      final Offset center = tester.getCenter(
        find.byKey(const Key('probe-gesture')),
      );

      await tester.tapAt(center);
      await tester.pump();
      expect(
        counts.taps,
        greaterThanOrEqualTo(1),
        reason: 'tap must reach the probe',
      );

      final int startsBefore = counts.panStarts;
      final int updatesBefore = counts.panUpdates;
      await tester.dragFrom(center, const Offset(40, 0));
      await tester.pump();
      expect(counts.panStarts, greaterThan(startsBefore));
      expect(counts.panUpdates, greaterThan(updatesBefore));

      final HitTestResult hit = tester.hitTestOnBinding(center);
      final List<String> pathTypes = hit.path
          .map((HitTestEntry e) => e.target.runtimeType.toString())
          .toList();
      expect(
        pathTypes.any((String t) => t.contains('RenderPointerListener')),
        isTrue,
        reason:
            'hit test must reach the probe gesture listener, got $pathTypes',
      );
      expect(
        pathTypes.any((String t) => t.contains('RenderColoredBox')),
        isTrue,
        reason: 'hit test must reach the probe box, got $pathTypes',
      );
      // The overlay itself (IgnorePointer) must not appear in the hit path.
      expect(
        pathTypes.any((String t) => t.contains('RenderIgnorePointer')),
        isFalse,
        reason: 'overlay must not intercept hits, got $pathTypes',
      );

      final FocusNode? node = Focus.maybeOf(
        tester.element(find.byKey(const Key('probe-gesture'))),
      );
      expect(node, isNotNull);
      node!.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isTrue);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'probe-focus');

      final int keysBefore = counts.keys;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(counts.keys, greaterThan(keysBefore));

      // Framework-injected traversal group aside, no Focus node is added by the
      // overlay: the only explicit Focus belongs to the probe.
      expect(
        find.byWidgetPredicate(
          (Widget w) => w is Focus && w.onKeyEvent != null,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (Widget w) => w is Focus && w.debugLabel == 'probe-focus',
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('layer')),
          matching: find.byType(Focus),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('layer')),
          matching: find.byType(FocusScope),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('layer')),
          matching: find.byType(GestureDetector),
        ),
        findsNothing,
      );
      expect(find.byType(GestureDetector), findsOneWidget);
      expect(
        find.byType(RawImage),
        findsNothing,
        reason: 'no decoded image yet at this pump',
      );
    },
  );

  testWidgets('overlay adds no semantics announcer for time or marks', (
    tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final _Counts counts = _Counts();
    await tester.pumpWidget(
      _Fixture(
        counts: counts,
        target: const Duration(seconds: 45),
        showOverlay: false,
      ),
    );
    await tester.pump();
    final int withoutOverlay = _semanticsNodeCount(
      tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    await tester.pumpWidget(
      _Fixture(
        counts: counts,
        target: const Duration(seconds: 45),
        showOverlay: true,
      ),
    );
    await tester.pump();
    final int withOverlay = _semanticsNodeCount(
      tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    expect(
      withOverlay,
      withoutOverlay,
      reason: 'overlay must not add semantics nodes',
    );
    expect(find.bySemanticsLabel(RegExp('0:45')), findsNothing);
    expect(find.byKey(const Key('timeline-preview-time')), findsOneWidget);
    handle.dispose();
  });

  testWidgets(
    'overlay is purely visual and does not intercept when preview disabled',
    (tester) async {
      final _Counts counts = _Counts();
      await tester.pumpWidget(
        _Fixture(
          counts: counts,
          target: const Duration(seconds: 12),
          showOverlay: false,
        ),
      );
      expect(find.byKey(const Key('timeline-preview-time')), findsNothing);
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('probe-gesture'))),
      );
      await tester.pump();
      expect(counts.taps, greaterThanOrEqualTo(1));
    },
  );
}
