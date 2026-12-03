// 诊断脚本：输出就是它的产出，用 print 是刻意的。
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:kniephos/services/party/syncplay_client.dart';

/// 真实服务器联调（需要外网）。用 `dart tool/live_syncplay_check.dart` 跑。
///
/// 为什么不在 flutter_test 里跑：父目录的测试用的是 FakeAsync，
/// RawSocket 的同步 read() 在假时钟下会报 `SocketException: Read failed`，
/// 那是环境限制而非实现缺陷（同样的代码独立进程跑完全正常）。
Future<void> main() async {
  final client = SyncplayClient(host: 'syncplay.pl', port: 8996);
  final errors = <String>[];
  var states = 0;
  var joined = false;
  client.errors.listen(errors.add);
  client.stateEvents.listen((_) => states++);
  client.roomEvents.listen((e) {
    if (e.kind == SyncplayRoomEventKind.joined) joined = true;
  });

  await client.connect(enableTls: true);
  print('connect+TLS ok');
  final room = 'MisaTV-CHK-${DateTime.now().millisecondsSinceEpoch % 100000}';
  await client.joinRoom(room: room, username: 'probe');
  print('joinRoom ok: $room');
  await client.setFile(name: 'MISAURL1:payload', duration: 100, size: 1000);
  print('setFile ok');
  await client.publish(position: 42.5, paused: false, force: true);
  print('publish ok');
  await Future<void>.delayed(const Duration(seconds: 4));
  await client.disconnect();

  final ok = joined && states > 0 && errors.isEmpty;
  print('joined=$joined states=$states errors=$errors');
  print(ok ? 'RESULT: PASS' : 'RESULT: FAIL');
  exit(ok ? 0 : 1);
}
