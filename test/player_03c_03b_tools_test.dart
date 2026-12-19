// 03B 剩余工具：PNG 帧截图（编码/真实文件/PlayerPage 调用）、字幕毫秒偏移
// （真实文件与文本边界、PlayerPage 菜单预览/取消/归零/记忆/无痕）、音量标准化能力表。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/app_variant.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/audio_loudness_capability.dart';
import 'package:kniephos/services/player/frame_capture.dart';
import 'package:kniephos/services/player/frame_storage_io.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/player/player_kernel_hooks.dart';
import 'package:kniephos/services/player/png_encoder.dart';
import 'package:kniephos/services/player/subtitle_offset_files.dart';
import 'package:kniephos/services/player/subtitle_shift.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _site = SourceBean(key: 'siteA', name: '甲源', type: 1, api: '');
const _detail = VodDetail(
  id: 'X',
  name: '截图测试片',
  year: '2024',
  type: '电视剧',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1'), Episode(name: '第2集', url: 'A2')],
  },
);

class _ResolveSource extends SourceService {
  _ResolveSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async =>
      PlayResult(url: 'https://example.invalid/$rawUrl.mp4', flag: flag);

  @override
  Future<List<VodItem>> search(SourceBean site, String keyword) async =>
      const [];

  @override
  Future<VodDetail?> detail(
    SourceBean site,
    String id, {
    String name = '',
  }) async => null;
}

class _Platform extends VideoPlayerPlatform {
  final List<StreamController<VideoEvent>> _events = [];
  final List<String?> openedUris = [];
  final Map<int, Duration> positions = {};

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events.add(StreamController<VideoEvent>());
    openedUris.add(options.dataSource.uri);
    positions[id] = Duration.zero;
    return id;
  }

  void finishOpen(
    int id, {
    Duration duration = const Duration(minutes: 45),
    Size size = const Size(320, 180),
  }) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: duration,
        size: size,
      ),
    );
  }

  void emitPlaying(int id, bool playing) {
    _events[id].add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: playing,
      ),
    );
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions[playerId] = position;
  }

  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

Future<AppState> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _ResolveSource(http);
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final runtime = await ViewerMemberRuntime.bootstrap(store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  await app.setPlayerSettings(
    app.playerSettings.copyWith(
      autoPlayNext: false,
      autoSwitchLine: true,
      useFfmpeg: false,
      rememberProgress: true,
      immersiveMode: false,
    ),
  );
  return app;
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

PlayerPage _page({
  int episodeIndex = 0,
  bool ephemeral = false,
  String? versionId,
}) => PlayerPage(
  key: UniqueKey(),
  session: PlayerSession(
    detail: _detail,
    site: _site,
    flag: 'A',
    episodeIndex: episodeIndex,
    episodes: _detail.episodeList('A'),
    initialPlay: PlayResult(
      url:
          'https://example.invalid/${_detail.episodeList('A')[episodeIndex].url}.mp4',
      flag: 'A',
    ),
    ephemeral: ephemeral,
    versionId: versionId,
  ),
);

Future<void> _pump(WidgetTester tester, int steps, {int ms = 20}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

/// 非 TV 版点控制栏「选集」；TV 版选集入口在遥控器聚合菜单（C 键 → 选集）。
Future<void> _openEpisodes(WidgetTester tester) async {
  if (!kMisaTv) {
    await _tap(tester, find.byKey(const ValueKey('chrome-action-episodes')));
    return;
  }
  await tester.tapAt(const Offset(640, 300));
  await tester.pump();
  await _pump(tester, 4);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.pump();
  await _pump(tester, 22);
  expect(find.text('菜单'), findsWidgets);
  await _tap(tester, find.text('选集'));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  if (finder.evaluate().isEmpty || finder.hitTestable().evaluate().isEmpty) {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 300));
    await mouse.moveTo(const Offset(642, 302));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await mouse.removePointer();
  }
  try {
    await tester.ensureVisible(finder);
    await tester.pump();
  } catch (_) {}
  if (finder.evaluate().isEmpty) {
    await tester.tapAt(const Offset(640, 300));
    await tester.pump();
    await _pump(tester, 6);
  }
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump(const Duration(milliseconds: 80));
}

({int width, int height, Uint8List rgba}) _decodePng(Uint8List png) {
  expect(png.sublist(0, 8), [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  var offset = 8;
  int? width;
  int? height;
  final idat = BytesBuilder();
  while (offset < png.length) {
    final len = ByteData.sublistView(png, offset, offset + 4).getUint32(0);
    final type = ascii.decode(png.sublist(offset + 4, offset + 8));
    final data = png.sublist(offset + 8, offset + 8 + len);
    if (type == 'IHDR') {
      final bd = ByteData.sublistView(data);
      width = bd.getUint32(0);
      height = bd.getUint32(4);
      expect(data[8], 8, reason: 'bit depth 8');
      expect(data[9], 6, reason: 'RGBA');
    } else if (type == 'IDAT') {
      idat.add(data);
    }
    offset += 12 + len;
  }
  expect(width, isNotNull);
  expect(height, isNotNull);
  final w = width!;
  final h = height!;
  final raw = Uint8List.fromList(ZLibDecoder().convert(idat.takeBytes()));
  final stride = w * 4;
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    final rowStart = y * (stride + 1);
    expect(raw[rowStart], 0, reason: 'filter None');
    rgba.setRange(
      y * stride,
      y * stride + stride,
      Uint8List.sublistView(raw, rowStart + 1, rowStart + 1 + stride),
    );
  }
  return (width: w, height: h, rgba: rgba);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late Directory tempRoot;
  late VideoPlayerPlatform previousPlatform;
  String? overrideSupportPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempRoot = await Directory.systemTemp.createTemp('misatv-03c-tools-');
    supportDir = Directory('${tempRoot.path}/support')
      ..createSync(recursive: true);
    overrideSupportPath = null;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          return overrideSupportPath ?? supportDir.path;
        });
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, (call) async {
          switch (call.method) {
            case 'isMaximized':
            case 'isFullScreen':
            case 'isMinimized':
            case 'isPreventClose':
            case 'isSkipTaskbar':
              return false;
            case 'getSize':
            case 'getPosition':
              return <double>[0, 0];
            case 'getBounds':
              return <String, double>{
                'x': 0,
                'y': 0,
                'width': 1280,
                'height': 800,
              };
            default:
              return null;
          }
        });
    previousPlatform = VideoPlayerPlatform.instance;
    PlayerKernelHooks.debugSetExternalSubtitle = null;
    PlayerKernelHooks.debugSnapshot = null;
    PlayerKernelHooks.debugSetProperty = null;
    SubtitleOffsetFiles.resetHooks();
    debugFrameStoreOverride = null;
  });

  tearDown(() async {
    VideoPlayerPlatform.instance = previousPlatform;
    PlayerKernelHooks.debugSetExternalSubtitle = null;
    PlayerKernelHooks.debugSnapshot = null;
    PlayerKernelHooks.debugSetProperty = null;
    SubtitleOffsetFiles.resetHooks();
    debugFrameStoreOverride = null;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    const windowChannel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowChannel, null);
    if (await tempRoot.exists()) {
      try {
        await tempRoot.delete(recursive: true);
      } catch (_) {}
    }
  });

  group('字幕毫秒偏移：文本边界与真实文件', () {
    const srt =
        '1\n00:00:01,000 --> 00:00:02,000\n第一句\n\n'
        '2\n00:00:00,100 --> 00:00:00,200\n极短句\n';
    test('SRT 0/+500/-250ms 边界、丢弃越界条目、不改源文本', () {
      expect(shiftSubtitleText(srt, 0), srt);
      final plus = shiftSubtitleText(srt, 500);
      expect(plus, contains('00:00:01,500 --> 00:00:02,500'));
      expect(plus, contains('00:00:00,600 --> 00:00:00,700'));
      final minus = shiftSubtitleText(srt, -250);
      expect(minus, contains('00:00:00,750 --> 00:00:01,750'));
      expect(minus, isNot(contains('极短句')), reason: '结束时间 <=0 的条目丢弃');
      final clamp = shiftSubtitleText(
        '1\n00:00:00,100 --> 00:00:01,000\nA\n',
        -300,
      );
      expect(clamp, contains('00:00:00,000 --> 00:00:00,700'));
      expect(srt, contains('00:00:01,000 --> 00:00:02,000'));
    });

    test('WebVTT 与 ASS 偏移', () {
      const vtt = 'WEBVTT\n\n00:01.000 --> 00:02.000\nHello\n';
      final vttPlus = shiftSubtitleText(vtt, 500);
      expect(vttPlus, contains('WEBVTT'));
      expect(vttPlus, contains('00:01.500 --> 00:02.500'));
      final vttMinus = shiftSubtitleText(vtt, -250);
      expect(vttMinus, contains('00:00.750 --> 00:01.750'));

      const ass =
          '[Events]\n'
          'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
          'Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,你好\n';
      final assPlus = shiftSubtitleText(ass, 500);
      expect(
        assPlus,
        contains('Dialogue: 0,0:00:01.50,0:00:02.50,Default,,0,0,0,,你好'),
      );
      final assMinus = shiftSubtitleText(ass, -250);
      expect(
        assMinus,
        contains('Dialogue: 0,0:00:00.75,0:00:01.75,Default,,0,0,0,,你好'),
      );
    });

    test('真实文件写出偏移副本：源文件不变、文件名带偏移、内容可读', () async {
      final source = File('${tempRoot.path}/movie.srt');
      await source.writeAsString(srt);
      final before = await source.readAsString();
      final p1 = await SubtitleOffsetFiles.writeShifted(
        text: before,
        offsetMs: 500,
        originalName: 'movie.srt',
        seq: 1,
      );
      expect(p1, isNot(source.path));
      expect(p1, endsWith('.srt'));
      expect(p1, contains('offset_p500'));
      final out1 = await File(p1).readAsString();
      expect(out1, contains('00:00:01,500 --> 00:00:02,500'));
      expect(await source.readAsString(), before, reason: '不得覆盖源字幕');
      final p2 = await SubtitleOffsetFiles.writeShifted(
        text: before,
        offsetMs: -250,
        originalName: 'movie.srt',
        seq: 2,
      );
      expect(p2, contains('offset_n250'));
      expect(
        await File(p2).readAsString(),
        contains('00:00:00,750 --> 00:00:01,750'),
      );
    });

    test('偏移记忆：成员/集/可信版本键隔离、归零覆盖新时间戳、无痕不写', () async {
      final store = await LocalStore.create();
      final s = SubtitleOffsetStore(store);
      final k1 = SubtitleOffsetStore.keyFor(
        resource: 'siteA|X',
        episode: '1',
        versionId: 'standard',
      );
      final k2 = SubtitleOffsetStore.keyFor(
        resource: 'siteA|X',
        episode: '2',
        versionId: 'standard',
      );
      final k3 = SubtitleOffsetStore.keyFor(
        resource: 'siteA|X',
        episode: '1',
        versionId: 'director',
      );
      final k4 = SubtitleOffsetStore.keyFor(resource: 'siteA|X', episode: '1');
      expect({k1, k2, k3, k4}.length, 4);
      expect(await s.setOffset(k1, 500), isTrue);
      expect(s.offsetMsFor(k1), 500);
      expect(s.offsetMsFor(k2), 0);
      expect(s.offsetMsFor(k3), 0);
      expect(await s.setOffset(k1, 0), isTrue);
      expect(s.offsetMsFor(k1), 0, reason: '归零以新时间戳覆盖旧值');
      expect(await s.setOffset(k2, 250, incognito: true), isFalse);
      expect(s.offsetMsFor(k2), 0, reason: '无痕不写入');
      expect(
        SubtitleOffsetStore(
          store,
          viewerId: const ViewerId('viewer-b'),
        ).offsetMsFor(k1),
        0,
        reason: '成员隔离',
      );
    });
  });

  group('视频帧 PNG 编码与保存', () {
    test('RGBA→PNG 可解码、宽高方向颜色正确、IEND 完整', () async {
      final rgba = Uint8List.fromList([
        255, 0, 0, 255, // (0,0) 红
        0, 255, 0, 255, // (1,0) 绿
        0, 0, 255, 255, // (0,1) 蓝
        255, 255, 255, 128, // (1,1) 半透明白
      ]);
      final png = encodeRgbaPng(rgba, 2, 2);
      final decoded = _decodePng(png);
      expect(decoded.width, 2);
      expect(decoded.height, 2);
      expect(decoded.rgba, rgba.toList());
      // 通过 Flutter 引擎真实解码 PNG，证明可打开。
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 2);
      expect(frame.image.height, 2);
      frame.image.dispose();
      codec.dispose();
    });

    test('captureFrameToPng：落盘唯一文件、保留方向、失败不写文件', () async {
      RawVideoFrame frame(int w, int h, int r) => RawVideoFrame(
        width: w,
        height: h,
        rgba: Uint8List.fromList([
          for (var i = 0; i < w * h; i++) ...[r, 10, 20, 255],
        ]),
      );
      final r1 = await captureFrameToPng(
        title: '片名 https://secret.example/video?token=abc',
        snapshot: () async => frame(4, 2, 200),
      );
      expect(r1.ok, isTrue, reason: r1.message);
      expect(r1.width, 4);
      expect(r1.height, 2);
      final file1 = File(r1.path!);
      expect(await file1.exists(), isTrue);
      final name = file1.path.split(Platform.pathSeparator).last;
      expect(name, startsWith('MisaTV_'));
      expect(name, endsWith('.png'));
      expect(name, isNot(contains('http')));
      expect(name, isNot(contains('secret')));
      final png1 = await file1.readAsBytes();
      final decoded = _decodePng(png1);
      expect(decoded.width, 4);
      expect(decoded.height, 2);
      expect(decoded.rgba.sublist(0, 4), [200, 10, 20, 255]);

      // 同名再保存不覆盖：生成不同路径。
      final r2 = await captureFrameToPng(
        title: '片名 https://secret.example/video?token=abc',
        snapshot: () async => frame(4, 2, 201),
      );
      expect(r2.ok, isTrue);
      expect(r2.path, isNot(r1.path));
      expect(await file1.readAsBytes(), png1, reason: '旧文件不被覆盖');

      final noFrame = await captureFrameToPng(
        title: 't',
        snapshot: () async => null,
      );
      expect(noFrame.ok, isFalse);
      expect(noFrame.errorCode, 'noFrame');
      expect(noFrame.path, isNull);

      final timeout = await captureFrameToPng(
        title: 't',
        snapshot: () => Completer<RawVideoFrame?>().future,
        timeout: const Duration(milliseconds: 40),
      );
      expect(timeout.ok, isFalse);
      expect(timeout.errorCode, 'timeout');

      final bad = await captureFrameToPng(
        title: 't',
        snapshot: () async =>
            RawVideoFrame(rgba: Uint8List(3), width: 2, height: 2),
      );
      expect(bad.ok, isFalse);
      expect(bad.errorCode, 'badData');

      final beforeCount = Directory('${supportDir.path}/screenshots')
          .listSync()
          .whereType<File>()
          .length;
      expect(beforeCount, 2, reason: '失败路径不写出文件');

      // 写入目录不可用（支持目录被文件占用）→ 明确失败。
      final blocker = File('${tempRoot.path}/blocked');
      await blocker.writeAsString('x');
      overrideSupportPath = blocker.path;
      final fail = await captureFrameToPng(
        title: 't',
        snapshot: () async => frame(2, 2, 100),
      );
      expect(fail.ok, isFalse);
      expect(fail.errorCode, 'writeFailed');
      overrideSupportPath = null;
    });

    test('音量标准化能力表：仅 Windows libmdk 支持真实响度/限幅，其余不展示无效开关', () {
      expect(kAudioLoudnessCapabilities.length, 6);
      for (final c in kAudioLoudnessCapabilities) {
        final expected = c.kernel == PlaybackKernelId.windowsFvpLibmdk;
        expect(
          c.canOfferNormalizationToggle,
          expected,
          reason: '${c.displayName} 的标准化开关能力与内核事实不一致',
        );
        expect(c.evidence, isNotEmpty);
        expect(c.limitation, isNotEmpty);
      }
      expect(
        audioLoudnessCapabilityFor(PlaybackKernelId.windowsFvpLibmdk)
            .supportsLoudnessNormalization,
        isTrue,
      );
      expect(AudioLoudnessPlan.remainingWork, isNotEmpty);
    });
  });

  group('PlayerPage 接入：截图与字幕偏移菜单', () {
    testWidgets('截图：用户点击后保存真实帧 PNG（颜色/宽高/内容对应），无帧/超时/切集取消/写失败', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      final app = await _makeApp();
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      final stored = <({String path, String title, Uint8List png})>[];
      var storeSeq = 0;
      debugFrameStoreOverride = (png, title) async {
        final path = 'memory://screenshots/${++storeSeq}.png';
        stored.add((path: path, title: title, png: png));
        return FrameStoreOutcome(path: path);
      };
      var snapshotMode = 'ok';
      int? requestedW;
      int? requestedH;
      var pendingSnapshot = Completer<Uint8List?>();
      PlayerKernelHooks.debugSnapshot = (controller, {width, height}) async {
        requestedW = width;
        requestedH = height;
        if (snapshotMode == 'null') return null;
        if (snapshotMode == 'timeout') return pendingSnapshot.future;
        if (snapshotMode == 'pending') return pendingSnapshot.future;
        final w = width ?? 2;
        final h = height ?? 2;
        final bytes = Uint8List(w * h * 4);
        for (var i = 0; i < w * h; i++) {
          bytes[i * 4] = 12;
          bytes[i * 4 + 1] = 34;
          bytes[i * 4 + 2] = 56;
          bytes[i * 4 + 3] = 255;
        }
        return bytes;
      };
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0, size: const Size(320, 180));
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);

      // 打开播放设置入口执行截图。
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      expect(find.text('保存当前画面'), findsOneWidget);
      await _tap(tester, find.text('保存当前画面'));
      await _pump(tester, 8);
      expect(requestedW, 320);
      expect(requestedH, 180);
      expect(stored, hasLength(1));
      expect(stored.single.title.contains('http'), isFalse);
      final decoded = _decodePng(stored.single.png);
      expect(decoded.width, 320);
      expect(decoded.height, 180);
      expect(decoded.rgba.sublist(0, 4), [12, 34, 56, 255]);
      expect(find.textContaining('已保存截图'), findsOneWidget);

      // 无帧：明确提示，不写文件。
      snapshotMode = 'null';
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('保存当前画面'));
      await _pump(tester, 8);
      expect(stored, hasLength(1));
      expect(find.textContaining('没有可捕获的视频帧'), findsOneWidget);

      // 超时：不写文件。
      snapshotMode = 'timeout';
      pendingSnapshot = Completer<Uint8List?>();
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('保存当前画面'));
      await tester.pump(const Duration(seconds: 4));
      await _pump(tester, 10);
      expect(stored, hasLength(1));
      expect(find.textContaining('截图超时'), findsOneWidget);

      // 切集：挂起截图完成后必须丢弃，不写旧帧。
      snapshotMode = 'pending';
      pendingSnapshot = Completer<Uint8List?>();
      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      await _tap(tester, find.text('保存当前画面'));
      await _pump(tester, 4);
      await _openEpisodes(tester);
      await tester.ensureVisible(find.text('第2集'));
      await tester.pump();
      await tester.tap(find.text('第2集'), warnIfMissed: false);
      await tester.pump(const Duration(seconds: 9));
      await _pump(tester, 12);
      platform.finishOpen(
        platform.openedUris.length - 1,
        size: const Size(320, 180),
      );
      await _pump(tester, 8);
      pendingSnapshot.complete(Uint8List(320 * 180 * 4));
      await _pump(tester, 8);
      expect(stored, hasLength(1), reason: '切集后旧截图丢弃，不写出文件');
      expect(find.textContaining('本次截图已取消'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('字幕偏移菜单：+500 预览、-250 精确输入、取消恢复、确定记忆、重启恢复', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      const subtitlePath = 'C:/virtual/movie.srt';
      const sourceText = '1\n00:00:01,000 --> 00:00:02,000\n第一句\n';
      final virtualFiles = <String, String>{};
      var seq = 0;
      SubtitleOffsetFiles.debugReadText = (path) async =>
          path == subtitlePath ? sourceText : null;
      SubtitleOffsetFiles.debugWriteShifted =
          (shifted, offsetMs, originalName) async {
            final path = 'memory://sub/${++seq}_${offsetMs}_$originalName';
            virtualFiles[path] = shifted;
            return path;
          };
      final appliedPaths = <String>[];
      PlayerKernelHooks.debugSetExternalSubtitle = (_, path) {
        appliedPaths.add(path);
      };
      final app = await _makeApp();
      await app.savePlayerSubtitleChoice('siteA|X', '1', {
        'mode': 'local',
        'path': subtitlePath,
      });
      app.subtitleChoices = app.store.loadSubtitleChoices();
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);
      expect(appliedPaths, isNotEmpty);
      expect(appliedPaths.last, subtitlePath, reason: '初始偏移 0 直接加载源外挂字幕');

      await _tap(tester, find.byKey(const ValueKey('chrome-action-subtitles')));
      expect(
        find.byKey(const ValueKey('subtitle-offset-value')),
        findsOneWidget,
      );
      expect(find.textContaining('当前偏移：0 ms'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subtitle-offset-scope')),
        findsOneWidget,
      );

      // +500 即时预览。
      await _tap(
        tester,
        find.byKey(const ValueKey('subtitle-offset-plus-500')),
      );
      await _pump(tester, 6);
      expect(
        virtualFiles[appliedPaths.last],
        contains('00:00:01,500 --> 00:00:02,500'),
      );
      // 精确输入 -250。
      await tester.enterText(
        find.byKey(const ValueKey('subtitle-offset-input')),
        '-250',
      );
      await _tap(
        tester,
        find.byKey(const ValueKey('subtitle-offset-apply-input')),
      );
      await _pump(tester, 6);
      expect(
        virtualFiles[appliedPaths.last],
        contains('00:00:00,750 --> 00:00:01,750'),
      );
      // 非法输入给出错误提示且不改预览。
      await tester.enterText(
        find.byKey(const ValueKey('subtitle-offset-input')),
        'abc',
      );
      await _tap(
        tester,
        find.byKey(const ValueKey('subtitle-offset-apply-input')),
      );
      await _pump(tester, 2);
      expect(
        find.byKey(const ValueKey('subtitle-offset-error')),
        findsOneWidget,
      );

      // 取消：恢复到打开菜单前的 0 偏移（源字幕）。
      await _tap(tester, find.byKey(const ValueKey('subtitle-offset-cancel')));
      await _pump(tester, 8);
      expect(appliedPaths.last, subtitlePath, reason: '取消恢复原偏移');
      expect(
        SubtitleOffsetStore(app.store).offsetMsFor(
          SubtitleOffsetStore.keyFor(
            resource: '${app.activeProfileId ?? ''}|siteA|X',
            episode: '第1集@0',
            versionId: null,
          ),
        ),
        0,
      );

      // 重新打开：+500 并确定 → 预览并保存。
      await _tap(tester, find.byKey(const ValueKey('chrome-action-subtitles')));
      await _tap(
        tester,
        find.byKey(const ValueKey('subtitle-offset-plus-500')),
      );
      await _pump(tester, 6);
      await _tap(tester, find.byKey(const ValueKey('subtitle-offset-confirm')));
      await _pump(tester, 10);
      final savedKey = SubtitleOffsetStore.keyFor(
        resource: '${app.activeProfileId ?? ''}|siteA|X',
        episode: '第1集@0',
        versionId: null,
      );
      expect(SubtitleOffsetStore(app.store).offsetMsFor(savedKey), 500);
      expect(
        virtualFiles[appliedPaths.last],
        contains('00:00:01,500 --> 00:00:02,500'),
      );

      // 重启（新 PlayerPage 同成员同集）自动按已保存 +500 预览。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      final p2 = _Platform();
      VideoPlayerPlatform.instance = p2;
      appliedPaths.clear();
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      p2.finishOpen(0);
      await _pump(tester, 10);
      await _pump(tester, 6);
      expect(
        virtualFiles[appliedPaths.last],
        contains('00:00:01,500 --> 00:00:02,500'),
        reason: '重启后恢复记忆偏移',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));

      // 无痕：预览生效但不落盘。
      SharedPreferences.setMockInitialValues({});
      SubtitleOffsetFiles.resetHooks();
      virtualFiles.clear();
      seq = 0;
      SubtitleOffsetFiles.debugReadText = (path) async =>
          path == subtitlePath ? sourceText : null;
      SubtitleOffsetFiles
          .debugWriteShifted = (shifted, offsetMs, originalName) async {
        final path = 'memory://incognito/${++seq}_${offsetMs}_$originalName';
        virtualFiles[path] = shifted;
        return path;
      };
      appliedPaths.clear();
      final app2 = await _makeApp();
      await app2.savePlayerSubtitleChoice('siteA|X', '1', {
        'mode': 'local',
        'path': subtitlePath,
      });
      app2.subtitleChoices = app2.store.loadSubtitleChoices();
      final p3 = _Platform();
      VideoPlayerPlatform.instance = p3;
      await tester.pumpWidget(_wrap(app2, _page(ephemeral: true)));
      await _pump(tester, 8);
      p3.finishOpen(0);
      await _pump(tester, 10);
      await _pump(tester, 6);
      await _tap(tester, find.byKey(const ValueKey('chrome-action-subtitles')));
      await _tap(
        tester,
        find.byKey(const ValueKey('subtitle-offset-plus-500')),
      );
      await _pump(tester, 6);
      await _tap(tester, find.byKey(const ValueKey('subtitle-offset-confirm')));
      await _pump(tester, 10);
      expect(
        SubtitleOffsetStore(app2.store).offsetMsFor(
          SubtitleOffsetStore.keyFor(
            resource: '${app2.activeProfileId ?? ''}|siteA|X',
            episode: '第1集@0',
            versionId: null,
          ),
        ),
        0,
        reason: '无痕会话不保存字幕偏移',
      );
      expect(
        virtualFiles[appliedPaths.last],
        contains('00:00:01,500 --> 00:00:02,500'),
        reason: '无痕本次仍可预览生效',
      );
      expect(find.textContaining('无痕会话不保存字幕偏移'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('无外挂字幕/内嵌字幕时偏移控件禁用并说明原因；设置中无音量标准化无效开关', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      final app = await _makeApp();
      final platform = _Platform();
      VideoPlayerPlatform.instance = platform;
      PlayerKernelHooks.debugSetExternalSubtitle = (controller, path) {};
      await tester.pumpWidget(_wrap(app, _page()));
      await _pump(tester, 8);
      platform.finishOpen(0);
      await _pump(tester, 10);
      platform.emitPlaying(0, true);
      await _pump(tester, 4);

      await _tap(tester, find.byKey(const ValueKey('chrome-action-subtitles')));
      expect(find.textContaining('当前未加载外挂字幕'), findsOneWidget);
      final plusBtn = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('subtitle-offset-plus-500')),
      );
      expect(plusBtn.onPressed, isNull, reason: '无外挂字幕时不放无效动作');
      expect(
        find.byKey(const ValueKey('subtitle-offset-confirm')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      await _tap(tester, find.byKey(const ValueKey('chrome-action-settings')));
      expect(
        find.textContaining('音量标准化'),
        findsNothing,
        reason: '内核无响度处理能力，不展示无效标准化开关',
      );
      expect(find.text('保存当前画面'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
