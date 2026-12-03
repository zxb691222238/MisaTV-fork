import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/platform/portable_app_data_io.dart';

/// 这些用例针对「重启后 userdata 全部消失」和并发丢更新的真实故障。
Future<void> _writeKeysFromIsolate(List<Object?> message) async {
  final root = message[0]! as String;
  final lane = message[1]! as int;
  final count = message[2]! as int;
  final reply = message[3]! as SendPort;
  try {
    final stores = List.generate(4, (_) => PortablePrefsStore(root));
    final results = await Future.wait([
      for (var i = 0; i < count; i++)
        stores[i % stores.length].setValue(
          'String',
          'flutter.cross.$lane.$i',
          'isolate-$lane-$i',
        ),
    ]);
    reply.send(
      results.every((success) => success)
          ? true
          : 'setValue returned false (${results.where((success) => !success).length} failures)',
    );
  } catch (error, stackTrace) {
    reply.send('$error\n$stackTrace');
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('misa_prefs_');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  File prefsFile() => File('${dir.path}/shared_preferences.json');
  File tempFile() => File('${dir.path}/shared_preferences.json.tmp');

  group('原子写', () {
    test('写入后不残留 .tmp 文件', () async {
      final store = PortablePrefsStore(dir.path);
      await store.setValue('String', 'flutter.a', '1');
      expect(prefsFile().existsSync(), isTrue);
      expect(
        tempFile().existsSync(),
        isFalse,
        reason: '成功后应把临时文件 rename 掉，不留残骸',
      );
    });

    test('内容始终是合法 JSON（不会出现写了一半的文件）', () async {
      final store = PortablePrefsStore(dir.path);
      for (var i = 0; i < 20; i++) {
        await store.setValue('String', 'flutter.k$i', 'v$i');
        final raw = await prefsFile().readAsString();
        expect(() => jsonDecode(raw), returnsNormally, reason: '第 $i 次写入');
      }
    });

    test('重复写入覆盖旧值，不残留旧键', () async {
      final store = PortablePrefsStore(dir.path);
      await store.setValue('String', 'flutter.a', 'old');
      await store.setValue('String', 'flutter.a', 'new');
      final all = await PortablePrefsStore(dir.path).getAll();
      expect(all['flutter.a'], 'new');
    });

    test('替换失败保留旧主文件和最新 .tmp', () async {
      await PortablePrefsStore(dir.path).setValue('String', 'flutter.a', 'old');
      final oldRaw = await prefsFile().readAsString();
      final failingStore = PortablePrefsStore(
        dir.path,
        replace: (_, _) => false,
      );

      final saved = await failingStore.setValue('String', 'flutter.b', 'new');

      expect(saved, isFalse);
      expect(await prefsFile().readAsString(), oldRaw);
      expect(tempFile().existsSync(), isTrue);
      expect(jsonDecode(await tempFile().readAsString()), {
        'flutter.a': 'old',
        'flutter.b': 'new',
      });
      // 失败后正常主文件仍优先，不能误读这次留下的新 .tmp。
      expect(await PortablePrefsStore(dir.path).getAll(), {'flutter.a': 'old'});
    });
  });

  group('从 .tmp 恢复', () {
    test('主文件为 0 字节时用 .tmp 恢复', () async {
      // 模拟：进程在 rename 之前被强杀，主文件已被截断成空。
      await prefsFile().writeAsString('');
      await tempFile().writeAsString(jsonEncode({'flutter.sub': '恢复出来的订阅'}));

      final all = await PortablePrefsStore(dir.path).getAll();
      expect(all['flutter.sub'], '恢复出来的订阅');
    });

    test('恢复后把 .tmp 落成正式文件，下次不再依赖它', () async {
      await prefsFile().writeAsString('');
      await tempFile().writeAsString(jsonEncode({'flutter.x': '1'}));

      final store = PortablePrefsStore(dir.path);
      await store.getAll();
      // 恢复动作会把内容写回主文件。
      final raw = await prefsFile().readAsString();
      expect(raw.trim(), isNotEmpty);
      expect(jsonDecode(raw)['flutter.x'], '1');
    });

    test('主文件正常时不读 .tmp（避免用陈旧数据覆盖）', () async {
      await prefsFile().writeAsString(jsonEncode({'flutter.a': 'main'}));
      await tempFile().writeAsString(jsonEncode({'flutter.a': 'stale'}));

      final all = await PortablePrefsStore(dir.path).getAll();
      expect(all['flutter.a'], 'main');
    });

    test('恢复替换失败时主文件和 .tmp 都保留', () async {
      await prefsFile().writeAsString('');
      await tempFile().writeAsString(jsonEncode({'flutter.recovered': '1'}));
      final store = PortablePrefsStore(dir.path, replace: (_, _) => false);

      expect(await store.getAll(), {'flutter.recovered': '1'});
      expect(await prefsFile().readAsString(), isEmpty);
      expect(jsonDecode(await tempFile().readAsString()), {
        'flutter.recovered': '1',
      });
    });

    test('.tmp 也是空时按空偏好处理，不抛异常', () async {
      await prefsFile().writeAsString('');
      await tempFile().writeAsString('');
      expect(() => PortablePrefsStore(dir.path).getAll(), returnsNormally);
    });
  });

  group('并发写', () {
    test('同 root 多实例大量并发写不丢键', () async {
      const instanceCount = 8;
      const keysPerInstance = 25;
      final stores = List.generate(
        instanceCount,
        (_) => PortablePrefsStore(dir.path),
      );

      final results = await Future.wait([
        for (var instance = 0; instance < instanceCount; instance++)
          for (var i = 0; i < keysPerInstance; i++)
            stores[instance].setValue(
              'String',
              'flutter.concurrent.$instance.$i',
              '$instance-$i',
            ),
      ]);

      expect(results, everyElement(isTrue));
      final raw = jsonDecode(await prefsFile().readAsString()) as Map;
      expect(raw.length, instanceCount * keysPerInstance);
      for (var instance = 0; instance < instanceCount; instance++) {
        for (var i = 0; i < keysPerInstance; i++) {
          expect(raw['flutter.concurrent.$instance.$i'], '$instance-$i');
        }
      }
      expect(tempFile().existsSync(), isFalse);
    });

    test(
      'Windows 跨 isolate 并发写不丢键',
      () async {
        const laneCount = 4;
        const keysPerLane = 25;
        final ports = List.generate(laneCount, (_) => ReceivePort());
        final isolates = <Isolate>[];
        try {
          for (var lane = 0; lane < laneCount; lane++) {
            isolates.add(
              await Isolate.spawn(_writeKeysFromIsolate, [
                dir.path,
                lane,
                keysPerLane,
                ports[lane].sendPort,
              ]),
            );
          }

          final stores = List.generate(4, (_) => PortablePrefsStore(dir.path));
          final parentWrites = Future.wait([
            for (var i = 0; i < keysPerLane; i++)
              stores[i % stores.length].setValue(
                'String',
                'flutter.cross.parent.$i',
                'parent-$i',
              ),
          ]);
          final isolateResults = await Future.wait([
            for (final port in ports) port.first,
          ]).timeout(const Duration(seconds: 45));

          expect(
            isolateResults,
            everyElement(isTrue),
            reason: 'isolate results: $isolateResults',
          );
          expect(
            await parentWrites.timeout(const Duration(seconds: 45)),
            everyElement(isTrue),
          );

          final raw = jsonDecode(await prefsFile().readAsString()) as Map;
          expect(raw.length, (laneCount + 1) * keysPerLane);
          for (var lane = 0; lane < laneCount; lane++) {
            for (var i = 0; i < keysPerLane; i++) {
              expect(raw['flutter.cross.$lane.$i'], 'isolate-$lane-$i');
            }
          }
          for (var i = 0; i < keysPerLane; i++) {
            expect(raw['flutter.cross.parent.$i'], 'parent-$i');
          }
          expect(tempFile().existsSync(), isFalse);
        } finally {
          for (final isolate in isolates) {
            isolate.kill(priority: Isolate.immediate);
          }
          for (final port in ports) {
            port.close();
          }
        }
      },
      skip: !Platform.isWindows,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('基本读写', () {
    test('写入后可跨实例读回', () async {
      final store = PortablePrefsStore(dir.path);
      await store.setValue('String', 'flutter.a', '1');
      await store.setValue('StringList', 'flutter.list', ['x', 'y']);

      final reopened = PortablePrefsStore(dir.path);
      final all = await reopened.getAll();
      expect(all['flutter.a'], '1');
      expect(all['flutter.list'], ['x', 'y']);
    });

    test('只回读 flutter. 前缀，clear 不误删其它键', () async {
      final store = PortablePrefsStore(dir.path);
      await store.setValue('String', 'flutter.a', '1');
      await store.setValue('String', 'other.b', '2');

      expect((await store.getAll()).keys, ['flutter.a']);
      await store.clear();
      expect(await store.getAll(), isEmpty);

      final raw = await prefsFile().readAsString();
      expect(raw, contains('other.b'));
    });

    test('remove 生效', () async {
      final store = PortablePrefsStore(dir.path);
      await store.setValue('String', 'flutter.a', '1');
      await store.remove('flutter.a');
      expect(await store.getAll(), isEmpty);
    });

    test('损坏文件容错为空白', () async {
      await prefsFile().writeAsString('{坏数据');
      expect(await PortablePrefsStore(dir.path).getAll(), isEmpty);
    });
  });
}
