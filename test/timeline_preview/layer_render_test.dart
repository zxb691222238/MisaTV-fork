import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

import 'layer_test_support.dart';

/// Where rendered PNG screenshots are written.
///
/// Evidence screenshots belong to B's materials directory, never to the
/// source delivery tree. The directory is supplied by the environment
/// (`MISA_03CB_SHOT_DIR`); when unset (e.g. when the host project runs these
/// tests) nothing is written to disk and only in-memory rendering is checked.
String? _shotsDirFromEnvironment() {
  final String? dir = Platform.environment['MISA_03CB_SHOT_DIR'];
  if (dir == null || dir.trim().isEmpty) return null;
  return dir.trim();
}

const List<TimelineMark> _demoMarks = <TimelineMark>[
  TimelineMark(at: Duration(minutes: 10), kind: TimelineMarkKind.bookmark),
  TimelineMark(at: Duration(minutes: 25), kind: TimelineMarkKind.chapter),
  TimelineMark(at: Duration(minutes: 40), kind: TimelineMarkKind.introEnd),
  TimelineMark(at: Duration(minutes: 60), kind: TimelineMarkKind.outroStart),
  TimelineMark(at: Duration(minutes: 50), kind: TimelineMarkKind.chapter),
];

class _Scene {
  _Scene({
    required this.name,
    required this.width,
    required this.height,
    required this.duration,
    required this.target,
    required this.spaceAbove,
    this.source,
    this.lowMemory = false,
    this.marks = _demoMarks,
  });

  final String name;
  final double width;
  final double height;
  final Duration duration;
  final Duration? target;
  final double spaceAbove;
  final TimelineSource? source;
  final bool lowMemory;
  final List<TimelineMark> marks;
}

bool _fontsLoaded = false;

/// Best-effort load of the Flutter SDK's Roboto so screenshots show real
/// digits instead of the test Ahem blocks. Failure is non-fatal.
Future<bool> _loadShotFont() async {
  if (_fontsLoaded) return true;
  try {
    final String exe = Platform.resolvedExecutable.replaceAll('\\', '/');
    final int idx = exe.lastIndexOf('/artifacts/engine/');
    if (idx < 0) return false;
    final String fontsDir = '${exe.substring(0, idx)}/artifacts/material_fonts';
    final File regular = File('$fontsDir/roboto-regular.ttf');
    if (!regular.existsSync()) return false;
    final FontLoader loader = FontLoader('Roboto')
      ..addFont(
        Future<ByteData>.value(ByteData.sublistView(regular.readAsBytesSync())),
      );
    await loader.load();
    _fontsLoaded = true;
    return true;
  } catch (_) {
    return false;
  }
}

/// Pumps the scene over a dark backdrop inside a RepaintBoundary.
Future<GlobalKey> _pumpScene(
  WidgetTester tester,
  _Scene scene, {
  Key? layerKey,
}) async {
  // The default 800x600 test surface would clip wider scenes.
  tester.view.physicalSize = Size(scene.width + 32, scene.height + 32);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final bool useShotFont = await _loadShotFont();
  final GlobalKey boundaryKey = GlobalKey();
  final Widget content = Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: boundaryKey,
        child: ColoredBox(
          color: const Color(0xFF1B2230),
          child: SizedBox(
            width: scene.width,
            height: scene.height,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned.fill(
                  child: TimelinePreviewLayer(
                    key: layerKey,
                    sessionKey: 'scene-${scene.name}',
                    duration: scene.duration,
                    target: scene.target,
                    trackInset: 12,
                    spaceAbove: scene.spaceAbove,
                    marks: scene.marks,
                    source: scene.source,
                    lowMemory: scene.lowMemory,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpWidget(
    useShotFont
        ? DefaultTextStyle(
            style: const TextStyle(
              fontFamily: 'Roboto',
              color: Color(0xFFFFFFFF),
              fontSize: 12,
            ),
            child: content,
          )
        : content,
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await settleImages(tester);
  return boundaryKey;
}

Future<Uint8List?> _capturePng(
  WidgetTester tester,
  GlobalKey boundaryKey,
) async {
  Uint8List? bytes;
  await tester.runAsync(() async {
    final RenderRepaintBoundary boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    if (data != null) bytes = data.buffer.asUint8List();
    image.dispose();
  });
  return bytes;
}

Future<String> _saveShot(
  WidgetTester tester,
  _Scene scene, {
  Key? layerKey,
}) async {
  final GlobalKey boundaryKey = await _pumpScene(
    tester,
    scene,
    layerKey: layerKey,
  );
  final Uint8List? png = await _capturePng(tester, boundaryKey);
  expect(png, isNotNull, reason: 'scene ${scene.name} produced no PNG bytes');
  final String? shotsDir = _shotsDirFromEnvironment();
  if (shotsDir == null) {
    // No evidence directory configured: render happened in memory only.
    return '${scene.name} (in memory only)';
  }
  final Directory dir = Directory(shotsDir);
  final String path = '${dir.path}/${scene.name}';
  await tester.runAsync(() async {
    await dir.create(recursive: true);
    await File(path).writeAsBytes(png!, flush: true);
  });
  final File written = File(path);
  expect(written.existsSync(), isTrue);
  expect(written.lengthSync(), greaterThan(200));
  return path;
}

FakeIdentifiedSource _sceneSource({bool lowMemory = false}) {
  // A single 320x180 two-tone PNG per identity (two tone makes orientation
  // visible; the layer decodes to its budget and shows it above the track).
  final Uint8List normal = twoTonePng(320, 180, 230, 120, 60, 60, 120, 220);
  final Uint8List low = twoTonePng(160, 90, 230, 120, 60, 60, 120, 220);
  return FakeIdentifiedSource(
    tiles: (Duration t) => <Object>['scene:${t.inSeconds}'],
    bytesPerTile: (Object id) => lowMemory ? low : normal,
  );
}

void main() {
  testWidgets('wide window screenshot + callout geometry', (tester) async {
    final _Scene scene = _Scene(
      name: 'wide_900x160_space120.png',
      width: 900,
      height: 160,
      duration: const Duration(minutes: 90),
      target: const Duration(minutes: 45),
      spaceAbove: 120,
      source: _sceneSource(),
    );
    final GlobalKey boundaryKey = await _pumpScene(
      tester,
      scene,
      layerKey: const Key('layer'),
    );
    final String path = await _saveShot(
      tester,
      scene,
      layerKey: const Key('layer'),
    );
    debugPrint('SHOT $path');
    boundaryKey;
    // Re-pump the scene to run geometry assertions on the same rendered layer.
    await tester.pump();
    final Finder layerFinder = find.byKey(const Key('layer'));
    final Rect layerRect = tester.getRect(layerFinder);
    expect(layerRect, const Rect.fromLTWH(0, 0, 900, 160));

    final Finder badgeFinder = find.byKey(const Key('timeline-preview-time'));
    expect(badgeFinder, findsOneWidget);
    final Rect badgeRect = tester.getRect(badgeFinder);
    expect(badgeRect.left, greaterThanOrEqualTo(layerRect.left));
    expect(badgeRect.top, greaterThanOrEqualTo(layerRect.top));
    expect(badgeRect.right, lessThanOrEqualTo(layerRect.right));
    expect(badgeRect.bottom, lessThanOrEqualTo(layerRect.bottom));
    expect(tester.widget<Text>(badgeFinder).data, '0:45:00');
    expect(tester.widget<Text>(badgeFinder).style!.color, isNotNull);

    final Finder imageFinder = find.byKey(const Key('timeline-preview-image'));
    expect(imageFinder, findsOneWidget);
    final Rect imageRect = tester.getRect(imageFinder);
    final double centerY = 80;
    expect(
      imageRect.bottom,
      lessThanOrEqualTo(centerY),
      reason: 'image above track centre',
    );
    expect(
      imageRect.top,
      greaterThanOrEqualTo(centerY - 120 - 0.001),
      reason: 'within spaceAbove',
    );
    expect(imageRect.top, greaterThanOrEqualTo(layerRect.top));
    expect(imageRect.left, greaterThanOrEqualTo(layerRect.left));
    expect(imageRect.right, lessThanOrEqualTo(layerRect.right));
    expect(imageRect.width, lessThanOrEqualTo(TimelineBudget.maxDecodeWidth));
    expect(find.byType(RawImage), findsOneWidget);
    final RawImage raw = tester.widget<RawImage>(imageFinder);
    expect(raw.image!.width, lessThanOrEqualTo(TimelineBudget.maxDecodeWidth));
    expect(
      raw.image!.height,
      lessThanOrEqualTo(TimelineBudget.maxDecodeHeight),
    );
    // Callout stays above the track centre, never at the bottom half.
    expect(imageRect.bottom, lessThanOrEqualTo(badgeRect.top + 0.001));
    // Horizontal centre follows the target ratio: 12 + 876 * 0.5 = 450.
    expect((imageRect.center.dx - 450).abs(), lessThanOrEqualTo(0.5));
    // Badge text is the visible Text widget inside the badge.
    expect(
      find.descendant(of: imageFinder, matching: find.byType(Image)),
      findsNothing,
    );
  });

  testWidgets(
    'narrow window screenshot (220x120) and narrow no-image variant',
    (tester) async {
      final _Scene narrow = _Scene(
        name: 'narrow_220x120.png',
        width: 220,
        height: 120,
        duration: const Duration(minutes: 90),
        target: const Duration(minutes: 60),
        spaceAbove: 120,
        source: _sceneSource(),
      );
      final String path = await _saveShot(tester, narrow);
      debugPrint('SHOT $path');
      await tester.pump();
      final Rect badgeRect = tester.getRect(
        find.byKey(const Key('timeline-preview-time')),
      );
      expect(badgeRect.left, greaterThanOrEqualTo(0));
      expect(badgeRect.right, lessThanOrEqualTo(220));
      expect(badgeRect.top, greaterThanOrEqualTo(0));
      expect(badgeRect.bottom, lessThanOrEqualTo(120));
      expect(badgeRect.right - badgeRect.left, lessThanOrEqualTo(220));

      final _Scene veryNarrow = _Scene(
        name: 'narrow_120x96_no_room.png',
        width: 120,
        height: 96,
        duration: const Duration(minutes: 90),
        target: const Duration(minutes: 60),
        spaceAbove: 48,
        source: _sceneSource(),
        marks: const <TimelineMark>[
          TimelineMark(
            at: Duration(minutes: 7),
            kind: TimelineMarkKind.bookmark,
          ),
          TimelineMark(
            at: Duration(minutes: 88),
            kind: TimelineMarkKind.outroStart,
          ),
        ],
      );
      final String path2 = await _saveShot(tester, veryNarrow);
      debugPrint('SHOT $path2');
      await tester.pump();
      expect(find.byKey(const Key('timeline-preview-time')), findsOneWidget);
      expect(
        find.byKey(const Key('timeline-preview-image')),
        findsNothing,
        reason: 'no vertical room for the minimum image size: badge only',
      );
      final Rect badge2 = tester.getRect(
        find.byKey(const Key('timeline-preview-time')),
      );
      expect(badge2.left, greaterThanOrEqualTo(0));
      expect(badge2.right, lessThanOrEqualTo(120));
      expect(badge2.top, greaterThanOrEqualTo(0));
      expect(badge2.bottom, lessThanOrEqualTo(96));
    },
  );

  testWidgets(
    'low memory decodes and displays smaller than normal for the same input',
    (tester) async {
      final Uint8List input = twoTonePng(320, 180, 230, 120, 60, 60, 120, 220);
      double? normalWidth;
      double? lowWidth;
      for (final bool lowMemory in <bool>[false, true]) {
        final FakeIdentifiedSource source = FakeIdentifiedSource(
          tiles: (Duration t) => <Object>['lm:${t.inSeconds}'],
          bytesPerTile: (Object id) => input,
        );
        final _Scene scene = _Scene(
          name: lowMemory
              ? 'low_memory_320x180_space160.png'
              : 'normal_for_low_memory_compare.png',
          width: 320,
          height: 260,
          duration: const Duration(minutes: 90),
          target: const Duration(minutes: 30),
          spaceAbove: 200,
          source: source,
          lowMemory: lowMemory,
        );
        final String path = await _saveShot(
          tester,
          scene,
          layerKey: const Key('scene-layer'),
        );
        debugPrint('SHOT $path');
        await tester.pump();
        final Finder imageFinder = find.byKey(
          const Key('timeline-preview-image'),
        );
        expect(imageFinder, findsOneWidget);
        final RawImage raw = tester.widget<RawImage>(imageFinder);
        final Rect rect = tester.getRect(imageFinder);
        final int maxW = lowMemory
            ? TimelineBudget.lowMemoryMaxDecodeWidth
            : TimelineBudget.maxDecodeWidth;
        final int maxH = lowMemory
            ? TimelineBudget.lowMemoryMaxDecodeHeight
            : TimelineBudget.maxDecodeHeight;
        expect(raw.image!.width, lessThanOrEqualTo(maxW));
        expect(raw.image!.height, lessThanOrEqualTo(maxH));
        expect(rect.width, lessThanOrEqualTo(maxW.toDouble() + 0.001));
        expect(rect.bottom, lessThanOrEqualTo(130));
        expect(rect.top, greaterThanOrEqualTo(130 - 200 - 0.001));
        if (lowMemory) {
          lowWidth = rect.width;
          expect(raw.image!.width, 160);
          expect(raw.image!.height, 90);
        } else {
          normalWidth = rect.width;
          expect(raw.image!.width, 320);
          expect(raw.image!.height, 180);
        }
      }
      expect(lowWidth!, lessThan(normalWidth!));
    },
  );

  testWidgets(
    'no-image scenes render time and marks only (source null, null bytes, bad bytes)',
    (tester) async {
      final _Scene noSource = _Scene(
        name: 'no_image_source_null.png',
        width: 480,
        height: 140,
        duration: const Duration(minutes: 30),
        target: const Duration(minutes: 12, seconds: 34),
        spaceAbove: 100,
        marks: _demoMarks,
      );
      final String p1 = await _saveShot(tester, noSource);
      debugPrint('SHOT $p1');
      await tester.pump();
      expect(find.text('12:34'), findsOneWidget);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);

      final _Scene nullBytes = _Scene(
        name: 'no_image_null_bytes.png',
        width: 480,
        height: 140,
        duration: const Duration(minutes: 30),
        target: const Duration(minutes: 12, seconds: 34),
        spaceAbove: 100,
        source: FakeIdentifiedSource(
          tiles: (Duration t) => <Object>['none:${t.inSeconds}'],
          bytesPerTile: (Object id) => null,
        ),
      );
      final String p2 = await _saveShot(tester, nullBytes);
      debugPrint('SHOT $p2');
      await tester.pump();
      expect(find.text('12:34'), findsOneWidget);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);

      final _Scene badBytes = _Scene(
        name: 'no_image_bad_bytes.png',
        width: 480,
        height: 140,
        duration: const Duration(minutes: 30),
        target: const Duration(minutes: 12, seconds: 34),
        spaceAbove: 100,
        source: FakeIdentifiedSource(
          tiles: (Duration t) => <Object>['bad:${t.inSeconds}'],
          bytesPerTile: (Object id) =>
              Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]),
        ),
      );
      final String p3 = await _saveShot(tester, badBytes);
      debugPrint('SHOT $p3');
      await tester.pump();
      expect(find.text('12:34'), findsOneWidget);
      expect(find.byKey(const Key('timeline-preview-image')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '4K synthetic input, duration 1:35:00, timeline ends and long-duration format',
    (tester) async {
      final Uint8List png4k = twoTonePng(3840, 2160, 20, 80, 160, 220, 180, 40);
      expect(png4k.length, greaterThan(1024));
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['k4:${t.inSeconds}'],
        bytesPerTile: (Object id) => png4k,
      );
      const Duration duration = Duration(hours: 1, minutes: 35);
      final _Scene scene = _Scene(
        name: 'uhd_4k_input_1h35m.png',
        width: 640,
        height: 200,
        duration: duration,
        target: const Duration(minutes: 40),
        spaceAbove: 160,
        source: source,
        marks: const <TimelineMark>[
          TimelineMark(at: Duration.zero, kind: TimelineMarkKind.bookmark),
          TimelineMark(
            at: Duration(hours: 1, minutes: 35),
            kind: TimelineMarkKind.outroStart,
          ),
        ],
      );
      final String path = await _saveShot(
        tester,
        scene,
        layerKey: const Key('uhd-layer'),
      );
      debugPrint('SHOT $path');
      await tester.pump();
      expect(find.text('0:40:00'), findsOneWidget);
      final RawImage raw = tester.widget<RawImage>(
        find.byKey(const Key('timeline-preview-image')),
      );
      expect(
        raw.image!.width,
        lessThanOrEqualTo(TimelineBudget.maxDecodeWidth),
      );
      expect(
        raw.image!.height,
        lessThanOrEqualTo(TimelineBudget.maxDecodeHeight),
      );
      expect(raw.image!.width, 320);
      expect(raw.image!.height, 180);
      final Rect imageRect = tester.getRect(
        find.byKey(const Key('timeline-preview-image')),
      );
      expect(imageRect.width, lessThanOrEqualTo(TimelineBudget.maxDecodeWidth));

      // target = 0 and target = duration both clamp and show time.
      for (final (Duration, String) c in <(Duration, String)>[
        (Duration.zero, '0:00:00'),
        (duration, '1:35:00'),
        (const Duration(hours: 2), '1:35:00'),
        (const Duration(seconds: -3), '0:00:00'),
      ]) {
        await tester.pumpWidget(
          layerHarness(
            width: 640,
            height: 200,
            sessionKey: 'uhd-ends',
            duration: duration,
            target: c.$1,
            spaceAbove: 160,
            source: null,
          ),
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('timeline-preview-time')))
              .data,
          c.$2,
        );
        final Rect rect = tester.getRect(
          find.byKey(const Key('timeline-preview-time')),
        );
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(640));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(200));
      }
    },
  );

  testWidgets(
    'extreme aspect ratio and oversize spaceAbove stay inside the layer',
    (tester) async {
      final Uint8List tall = solidPng(60, 400, 200, 60, 60);
      final FakeIdentifiedSource source = FakeIdentifiedSource(
        tiles: (Duration t) => <Object>['tall'],
        bytesPerTile: (Object id) => tall,
      );
      await tester.pumpWidget(
        layerHarness(
          width: 300,
          height: 120,
          sessionKey: 'aspect',
          duration: const Duration(minutes: 5),
          target: const Duration(minutes: 4),
          spaceAbove: 500, // more than the layer height
          source: source,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await settleImages(tester);
      expect(tester.takeException(), isNull);
      final Rect badge = tester.getRect(
        find.byKey(const Key('timeline-preview-time')),
      );
      final Rect layer = const Rect.fromLTWH(0, 0, 300, 120);
      expect(layer.contains(badge.topLeft), isTrue);
      expect(badge.right, lessThanOrEqualTo(300));
      expect(badge.bottom, lessThanOrEqualTo(120));
      final Finder img = find.byKey(const Key('timeline-preview-image'));
      if (img.evaluate().isNotEmpty) {
        final Rect r = tester.getRect(img);
        expect(r.left, greaterThanOrEqualTo(0));
        expect(r.right, lessThanOrEqualTo(300));
        expect(r.top, greaterThanOrEqualTo(0));
        expect(r.bottom, lessThanOrEqualTo(60));
      }
    },
  );

  testWidgets(
    'repeated create and dispose (>=20 cycles) is safe, also with pending loads',
    (tester) async {
      for (int cycle = 0; cycle < 24; cycle++) {
        final GatedIdentifiedSource source = GatedIdentifiedSource(
          tiles: (Duration t) => <Object>['cycle:$cycle:${t.inSeconds}'],
        );
        await tester.pumpWidget(
          layerHarness(
            width: 360,
            height: 120,
            sessionKey: 'cycle-$cycle',
            duration: const Duration(minutes: 5),
            target: Duration(seconds: cycle),
            spaceAbove: 80,
            source: source,
            lowMemory: cycle.isEven,
          ),
        );
        await tester.pump(const Duration(milliseconds: 90));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        for (final GatedCall call in source.calls) {
          expect(
            call.cancel.cancelled,
            isTrue,
            reason: 'cycle $cycle left an uncancelled token',
          );
        }
        expect(source.hostDisposed, isFalse);
        // Late completions after dispose must not throw.
        for (final GatedCall call in source.calls) {
          if (!call.completer.isCompleted) {
            source.completeCall(
              call,
              identity: (call.candidates.first as String),
            );
          }
        }
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'cycle $cycle');
      }
    },
  );
}
