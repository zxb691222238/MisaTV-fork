// MISA-06-01 B：下载管理页缓存按成员清理 / 设备级清理 UI 与确认后复核。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:kniephos/services/relay/stream_cache_io.dart';
import 'package:kniephos/ui/pages/video_downloads_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void _enlarge(WidgetTester tester) {
  tester.view.physicalSize = const Size(1100, 3600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester, {int cycles = 120}) async {
  for (var i = 0; i < cycles; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      220,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

class _Fx {
  _Fx(this.root, this.cacheDir, this.store, this.manager, this.cache);

  final Directory root;
  final Directory cacheDir;
  final LocalStore store;
  final VideoDownloadManager manager;
  final StreamDiskCache cache;

  Future<void> dispose() async {
    manager.dispose();
    await LocalRelay.instance.stop();
    try {
      await root.delete(recursive: true);
    } catch (_) {}
    try {
      await cacheDir.delete(recursive: true);
    } catch (_) {}
  }
}

Future<_Fx> _fx() async {
  SharedPreferences.setMockInitialValues({});
  final root = await Directory.systemTemp.createTemp('misa_cache_ui_root_');
  final cacheDir = await Directory.systemTemp.createTemp('misa_cache_ui_');
  await LocalRelay.instance.stop();
  await LocalRelay.instance.start(
    fileRoot: root.path,
    driveTokens: () => {},
    rules: () => [],
    purifyEnabled: () => false,
    cacheDir: () => root.path,
    cacheEnabled: () => false,
  );
  final store = await LocalStore.create();
  final manager = VideoDownloadManager(store)..loadIfNeeded();
  final cache = StreamDiskCache(
    dir: cacheDir.path,
    enabled: () => true,
    limitMb: () => 1024,
  );
  return _Fx(root, cacheDir, store, manager, cache);
}

Future<String> _put(
  StreamDiskCache cache,
  String url,
  int size, {
  String owner = '',
  bool persistable = true,
  bool wholeResource = true,
}) async {
  final key = StreamDiskCache.keyOf(url);
  final data = List<int>.generate(size, (i) => (i * 3 + 1) % 251);
  final writer = await cache.open(
    key,
    contentType: 'video/mp4',
    length: data.length,
    persistable: persistable,
    wholeResource: wholeResource,
    owner: owner,
  );
  writer!.add(data);
  await writer.commit();
  return key;
}

Future<void> _pump(
  WidgetTester tester,
  _Fx fx, {
  required String memberId,
  bool isChild = false,
}) async {
  _enlarge(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: VideoDownloadsPage(
        manager: fx.manager,
        memberId: memberId,
        isChild: isChild,
        freeSpaceProvider: (dir) async => 987654321,
        cache: fx.cache,
        settingsStore: DownloadSettingsStore(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _settle(tester);
}

void main() {
  testWidgets('按成员清理只删本档案可清理条目，提示数量与实际一致；其他/共享/保留/在播不动', (tester) async {
    _enlarge(tester);
    final fx = (await tester.runAsync(_fx))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    final jiaA = await tester.runAsync(
      () =>
          _put(fx.cache, 'https://a.example.com/jia-a.mp4', 100, owner: 'jia'),
    );
    final jiaRetained = await tester.runAsync(
      () => _put(
        fx.cache,
        'https://a.example.com/jia-ret.mp4',
        120,
        owner: 'jia',
      ),
    );
    final jiaPinned = await tester.runAsync(
      () => _put(
        fx.cache,
        'https://a.example.com/jia-pin.mp4',
        140,
        owner: 'jia',
      ),
    );
    final ming = await tester.runAsync(
      () =>
          _put(fx.cache, 'https://a.example.com/ming.mp4', 160, owner: 'ming'),
    );
    final shared = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/shared.mp4', 180),
    );
    final uncertain = await tester.runAsync(() async {
      final key = await _put(
        fx.cache,
        'https://a.example.com/legacy.mp4',
        200,
        owner: 'jia',
      );
      final meta = File(
        p.join(fx.cacheDir.path, key.substring(0, 2), '$key.json'),
      );
      final raw = await meta.readAsString();
      final decoded = jsonDecode(raw);
      final map = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
      map['owner'] = p.join(fx.cacheDir.path, 'downloads', 'legacy.mp4');
      await meta.writeAsString(jsonEncode(map));
      return key;
    });
    await tester.runAsync(() async {
      await fx.cache.retainKey(jiaRetained!);
      fx.cache.pinKey(jiaPinned!);
    });
    // 页面使用同一缓存实例（保留/在播标记在实例内），元数据归属在读取时
    // 已按旧记录规则保守归一（路径归属 → 归属待确认）。
    await tester.pumpWidget(
      MaterialApp(
        home: VideoDownloadsPage(
          manager: fx.manager,
          memberId: 'jia',
          isChild: false,
          freeSpaceProvider: (dir) async => 987654321,
          cache: fx.cache,
          settingsStore: DownloadSettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _settle(tester);

    // 其他成员条目、归属待确认旧条目不展示；共享条目对成人可见。
    expect(find.byKey(ValueKey('cache-entry-$ming')), findsNothing);
    expect(find.byKey(ValueKey('cache-entry-$uncertain')), findsNothing);
    expect(find.byKey(ValueKey('cache-entry-$shared')), findsOneWidget);
    expect(find.byKey(ValueKey('cache-entry-$jiaA')), findsOneWidget);

    await _scrollTo(tester, find.byKey(const ValueKey('clear-stream-cache')));
    await tester.tap(find.byKey(const ValueKey('clear-stream-cache')));
    await _settle(tester);
    expect(find.text('清理本档案缓存'), findsOneWidget);
    expect(find.textContaining('仅清理当前档案名下未保留、未在播放的缓存条目 1 项'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('清理本档案'),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('已清理本档案 1 项'), findsOneWidget);
    expect(find.textContaining('实际回收 100 B'), findsOneWidget);
    expect(find.textContaining('未触碰其他/共享条目 3 项'), findsOneWidget);
    final remaining = await tester.runAsync(
      () async => {
        for (final key in [
          jiaA!,
          jiaRetained!,
          jiaPinned!,
          ming!,
          shared!,
          uncertain!,
        ])
          key: await fx.cache.lookup(key) != null,
      },
    );
    expect(remaining![jiaA], isFalse);
    expect(remaining[jiaRetained], isTrue);
    expect(remaining[jiaPinned], isTrue);
    expect(remaining[ming], isTrue);
    expect(remaining[shared], isTrue);
    expect(remaining[uncertain], isTrue);
  });

  testWidgets('确认框打开后条目被改为保留：执行前复核并跳过，不按旧预览删除', (tester) async {
    final fx = (await tester.runAsync(_fx))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    final key = await tester.runAsync(
      () =>
          _put(fx.cache, 'https://a.example.com/jia-a.mp4', 100, owner: 'jia'),
    );
    await _pump(tester, fx, memberId: 'jia');
    await _scrollTo(tester, find.byKey(const ValueKey('clear-stream-cache')));
    await tester.tap(find.byKey(const ValueKey('clear-stream-cache')));
    await _settle(tester);
    expect(find.textContaining('缓存条目 1 项'), findsOneWidget);
    // 确认框打开期间该条目被保留。
    await tester.runAsync(() => fx.cache.retainKey(key!));
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('清理本档案'),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('已清理本档案 0 项'), findsOneWidget);
    expect(find.textContaining('跳过 1 项'), findsOneWidget);
    final exists = await tester.runAsync(
      () async => await fx.cache.lookup(key!) != null,
    );
    expect(exists, isTrue);
  });

  testWidgets('儿童视图看不到共享/其他档案条目与设备级入口，只能清理本档案条目', (tester) async {
    final fx = (await tester.runAsync(_fx))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    final jia = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/jia.mp4', 90, owner: 'jia'),
    );
    final shared = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/shared.mp4', 110),
    );
    final ming = await tester.runAsync(
      () =>
          _put(fx.cache, 'https://a.example.com/ming.mp4', 130, owner: 'ming'),
    );
    await _pump(tester, fx, memberId: 'jia', isChild: true);
    expect(find.byKey(ValueKey('cache-entry-$jia')), findsOneWidget);
    expect(find.byKey(ValueKey('cache-entry-$shared')), findsNothing);
    expect(find.byKey(ValueKey('cache-entry-$ming')), findsNothing);
    expect(find.byKey(const ValueKey('device-cache-scope')), findsNothing);
    await _scrollTo(tester, find.byKey(const ValueKey('clear-stream-cache')));
    await tester.tap(find.byKey(const ValueKey('clear-stream-cache')));
    await _settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('清理本档案'),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('已清理本档案 1 项'), findsOneWidget);
    final state = await tester.runAsync(
      () async => (
        jia: await fx.cache.lookup(jia!) != null,
        shared: await fx.cache.lookup(shared!) != null,
        ming: await fx.cache.lookup(ming!) != null,
      ),
    );
    expect(state!.jia, isFalse);
    expect(state.shared, isTrue);
    expect(state.ming, isTrue);
  });

  testWidgets('成人设备级清理单独显示范围与数量，只清未保留未在播的非待确认条目', (tester) async {
    final fx = (await tester.runAsync(_fx))!;
    addTearDown(() => tester.runAsync(fx.dispose));
    final jia = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/jia.mp4', 100, owner: 'jia'),
    );
    final ming = await tester.runAsync(
      () =>
          _put(fx.cache, 'https://a.example.com/ming.mp4', 120, owner: 'ming'),
    );
    final shared = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/shared.mp4', 140),
    );
    final retained = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/ret.mp4', 160, owner: 'jia'),
    );
    final pinned = await tester.runAsync(
      () => _put(fx.cache, 'https://a.example.com/pin.mp4', 180, owner: 'ming'),
    );
    await tester.runAsync(() async {
      await fx.cache.retainKey(retained!);
      fx.cache.pinKey(pinned!);
    });
    await _pump(tester, fx, memberId: 'jia');
    await _scrollTo(
      tester,
      find.byKey(const ValueKey('device-clear-stream-cache')),
    );
    expect(find.text('设备级空间管理（所有档案）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('device-clear-stream-cache')));
    await _settle(tester);
    expect(find.text('设备级清理缓存'), findsOneWidget);
    expect(find.textContaining('所有档案未保留、未在播放的缓存条目 3 项'), findsOneWidget);
    expect(find.textContaining('包含其他档案与共享条目'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('设备级清理'),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('设备级清理完成：清理 3 项'), findsOneWidget);
    expect(find.textContaining('实际回收 360 B'), findsOneWidget);
    final state = await tester.runAsync(
      () async => {
        jia: await fx.cache.lookup(jia!) != null,
        ming: await fx.cache.lookup(ming!) != null,
        shared: await fx.cache.lookup(shared!) != null,
        retained: await fx.cache.lookup(retained!) != null,
        pinned: await fx.cache.lookup(pinned!) != null,
      },
    );
    expect(state![jia], isFalse);
    expect(state[ming], isFalse);
    expect(state[shared], isFalse);
    expect(state[retained], isTrue);
    expect(state[pinned], isTrue);
  });
}
