/// Shared test harness for the follow-center tests.
///
/// Imports only the public module entry, exactly like the host (A) will.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

/// Recorded `onMark` call.
class MarkCall {
  MarkCall(this.workId, this.changes);

  final String workId;
  final Map<String, bool?> changes;
}

/// Recorded `onOpen` call.
class OpenCall {
  OpenCall(this.workId, this.episodeId, this.startMs);

  final String workId;
  final String? episodeId;
  final int startMs;
}

/// Fake host that records every callback and can gate or fail each one.
class FollowHost {
  FollowHost({
    required this.scope,
    required this.works,
    FollowBook? book,
    DateTime? now,
    this.tv = false,
    this.brightness,
  }) : book = book ?? FollowBook.empty(),
       now = now ?? DateTime(2026, 12, 18, 10, 0);

  String scope;
  List<FollowWork> works;
  FollowBook book;
  DateTime now;
  bool tv;
  Brightness? brightness;

  final List<FollowBook> saveCalls = <FollowBook>[];
  final List<MarkCall> markCalls = <MarkCall>[];
  final List<OpenCall> openCalls = <OpenCall>[];
  int refreshCalls = 0;

  bool saveResult = true;
  bool markResult = true;
  bool saveThrows = false;
  bool markThrows = false;
  bool openThrows = false;
  bool refreshThrows = false;

  /// When true, successful marks are written back into [works] as a refreshed
  /// snapshot (like the real host).
  bool applyMarksToWorks = false;

  /// When false, a successful save does not mutate [book] or notify (used to
  /// isolate late-result tests across scope changes).
  bool persistBookOnSave = true;

  Completer<bool>? saveGate;
  Completer<bool>? markGate;
  Completer<void>? openGate;
  Completer<void>? refreshGate;

  /// Optional hook invoked after a successful refresh (before returning).
  Future<void> Function(FollowHost host)? onRefreshAction;

  final Set<VoidCallback> _listeners = <VoidCallback>{};

  void attach(VoidCallback listener) => _listeners.add(listener);

  void detach(VoidCallback listener) => _listeners.remove(listener);

  void notify() {
    for (final listener in _listeners.toList()) {
      listener();
    }
  }

  Future<bool> onSave(FollowBook next) async {
    saveCalls.add(next);
    final gate = saveGate;
    final bool ok;
    if (gate != null) {
      ok = await gate.future;
    } else {
      ok = saveResult;
    }
    if (saveThrows) throw StateError('save failed');
    if (ok && persistBookOnSave) {
      book = next;
      notify();
    }
    return ok;
  }

  Future<bool> onMark(String workId, Map<String, bool?> changes) async {
    markCalls.add(MarkCall(workId, Map<String, bool?>.of(changes)));
    final gate = markGate;
    final bool ok;
    if (gate != null) {
      ok = await gate.future;
    } else {
      ok = markResult;
    }
    if (markThrows) throw StateError('mark failed');
    if (ok && applyMarksToWorks) {
      works = <FollowWork>[
        for (final work in works)
          if (work.id == workId)
            followWorkWithWatchedOverrides(work, changes)
          else
            work,
      ];
      notify();
    }
    return ok;
  }

  Future<void> onOpen(String workId, String? episodeId, int startMs) async {
    openCalls.add(OpenCall(workId, episodeId, startMs));
    final gate = openGate;
    if (gate != null) await gate.future;
    if (openThrows) throw StateError('open failed');
  }

  Future<void> onRefresh() async {
    refreshCalls++;
    final gate = refreshGate;
    if (gate != null) await gate.future;
    if (refreshThrows) throw StateError('refresh failed');
    final action = onRefreshAction;
    if (action != null) await action(this);
  }
}

/// Hosts a [FollowCenter] and rebuilds it when the host calls [FollowHost.notify].
class FollowHarness extends StatefulWidget {
  const FollowHarness({super.key, required this.host});

  final FollowHost host;

  @override
  State<FollowHarness> createState() => _FollowHarnessState();
}

class _FollowHarnessState extends State<FollowHarness> {
  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.host.attach(_rebuild);
  }

  @override
  void didUpdateWidget(covariant FollowHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host != widget.host) {
      oldWidget.host.detach(_rebuild);
      widget.host.attach(_rebuild);
    }
  }

  @override
  void dispose() {
    widget.host.detach(_rebuild);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    return RepaintBoundary(
      key: const ValueKey<String>('follow-shot-boundary'),
      child: FollowCenter(
        scope: host.scope,
        works: host.works,
        book: host.book,
        now: host.now,
        tv: host.tv,
        onSave: host.onSave,
        onOpen: host.onOpen,
        onMark: host.onMark,
        onRefresh: host.onRefresh,
        brightness: host.brightness,
      ),
    );
  }
}

/// Minimal app wrapper providing Navigator / Overlay / MediaQuery without any
/// Material ancestor, mirroring the module's widget-only contract.
Widget followTestApp(FollowHost host) {
  return WidgetsApp(
    color: const Color(0xFF000000),
    pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) {
      return PageRouteBuilder<T>(
        settings: settings,
        pageBuilder: (context, animation, secondaryAnimation) =>
            builder(context),
      );
    },
    home: FollowHarness(host: host),
  );
}

/// Pumps a [FollowCenter] wired to [host] inside [followTestApp].
Future<void> pumpFollowCenter(
  WidgetTester tester,
  FollowHost host, {
  Size size = const Size(1280, 800),
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(followTestApp(host));
  if (settle) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Loads a real Chinese font from Windows so widget tests lay out text with
/// realistic glyph metrics and screenshots show readable Chinese.
Future<void> loadFollowTestFonts() async {
  const candidates = <String>[
    'C:/Windows/Fonts/Deng.ttf',
    'C:/Windows/Fonts/simhei.ttf',
  ];
  for (final path in candidates) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = await file.readAsBytes();
    final data = ByteData.view(
      bytes.buffer,
      bytes.offsetInBytes,
      bytes.lengthInBytes,
    );
    for (final family in <String>['Microsoft YaHei UI', 'MiSans']) {
      final loader = FontLoader(family)..addFont(Future<ByteData>.value(data));
      await loader.load();
    }
    return;
  }
}

/// Captures the follow center into `MISA_04B_SHOT_DIR/<fileName>.png` when the
/// environment variable is set; otherwise does nothing.
Future<bool> captureFollowScreenshot(
  WidgetTester tester,
  String fileName,
) async {
  final dir = Platform.environment['MISA_04B_SHOT_DIR'];
  if (dir == null || dir.isEmpty) return false;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey<String>('follow-shot-boundary')),
  );
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data?.buffer.asUint8List();
  });
  if (bytes == null) throw StateError('failed to encode screenshot $fileName');
  final outDir = Directory(dir)..createSync(recursive: true);
  File('${outDir.path}${Platform.pathSeparator}$fileName.png')
      .writeAsBytesSync(bytes);
  return true;
}

/// Standard episode fixture.
FollowEpisode ep({
  required String id,
  required int? order,
  String? label,
  bool regular = true,
  bool trusted = true,
  bool available = true,
  bool? watched,
  int positionMs = 0,
  int durationMs = 0,
  DateTime? lastPlayedAt,
  DateTime? scheduledAt,
  bool estimated = false,
}) {
  return (
    id: id,
    label: label ?? (order == null ? id : '第$order集'),
    order: order,
    regular: regular,
    trusted: trusted,
    available: available,
    watched: watched,
    positionMs: positionMs,
    durationMs: durationMs,
    lastPlayedAt: lastPlayedAt,
    scheduledAt: scheduledAt,
    estimated: estimated,
  );
}

/// Standard work fixture.
FollowWork followWork({
  required String id,
  required String title,
  String? subtitle,
  bool? ended,
  required List<FollowEpisode> episodes,
}) {
  return (
    id: id,
    title: title,
    subtitle: subtitle,
    ended: ended,
    episodes: episodes,
  );
}

/// Episodes 1..[to] (inclusive) with ids `<prefix><n>` and orders `<n>`.
List<FollowEpisode> numberedEpisodes(
  int from,
  int to, {
  String prefix = 'e',
  String labelPrefix = '第',
  bool? watched,
  bool? Function(int order)? watchedFor,
  bool available = true,
}) {
  return <FollowEpisode>[
    for (var i = from; i <= to; i++)
      ep(
        id: '$prefix$i',
        order: i,
        label: '$labelPrefix$i集',
        watched: watchedFor == null ? watched : watchedFor(i),
        available: available,
      ),
  ];
}

/// A complete 1..16 sample work.
FollowWork sampleSixteen({
  String id = 'w1',
  String title = '连载剧',
  bool? ended = false,
  bool? watched,
  bool? Function(int order)? watchedFor,
  List<FollowEpisode> extra = const <FollowEpisode>[],
  String prefix = 'e',
}) {
  return followWork(
    id: id,
    title: title,
    ended: ended,
    episodes: <FollowEpisode>[
      ...numberedEpisodes(
        1,
        16,
        prefix: prefix,
        watched: watched,
        watchedFor: watchedFor,
      ),
      ...extra,
    ],
  );
}
