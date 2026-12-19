// MISA-06-01 A1/T1：A 注入 C 的离线资源，B 服务真实监听回环地址；
// 页面资源可读、配对状态可生成、停止后端口释放并可重新启动。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/tv_assist_contract.dart';
import 'package:kniephos/services/tv_assist/tv_assist_service.dart';

Future<Map<String, String>> _assets() async {
  final html = await File('assets/tv_assist/index.html').readAsString();
  final css = await File('assets/tv_assist/app.css').readAsString();
  final js = await File('assets/tv_assist/phone.js').readAsString();
  return {'index.html': html, 'app.css': css, 'phone.js': js};
}

Future<String> _get(int port, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    final response = await request.close();
    final bytes = await response.fold<List<int>>(
      <int>[],
      (all, chunk) => all..addAll(chunk),
    );
    return utf8.decode(bytes, allowMalformed: true);
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('手机页资源可读、配对可启动、停止后端口释放并可重启', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final assets = await _assets();
    final service = TvAssistService(
      currentMemberIdProvider: () => 'viewer-default',
      memberAllowedProvider: () => true,
      defaultPort: 0,
    );
    service.setActionHandler(
      (command) async => TvAssistActionOutcome.done(message: 'ok'),
    );
    addTearDown(service.dispose);

    await service.start(
      memberId: 'viewer-default',
      tvName: '测试电视',
      assetReader: (name) => assets[name] ?? '',
      bindAddress: InternetAddress.loopbackIPv4,
      port: 0,
    );
    final port = service.port;
    expect(service.running, isTrue);
    expect(service.state.phase, TvAssistPhase.waitingScan);
    expect(service.pairing, isNotNull);
    final html = await _get(port, '/assist/');
    expect(html, contains('MisaTV 手机协助'));
    expect(html, contains('手机协助'));
    final state = jsonDecode(await _get(port, '/assist/state'));
    expect(state, isA<Map>());
    expect((state as Map)['state'], isA<Map>());
    expect((state['state'] as Map)['phase'], 'waitingScan');

    await service.stop(reason: 'test');
    expect(service.running, isFalse);
    // 同一端口可再次绑定，说明监听与页面资源已释放。
    await service.start(
      memberId: 'viewer-default',
      tvName: '测试电视',
      assetReader: (name) => assets[name] ?? '',
      bindAddress: InternetAddress.loopbackIPv4,
      port: port,
    );
    expect(service.port, port);
    expect(service.state.phase, TvAssistPhase.waitingScan);
    await service.stop(reason: 'test2');
    await service.dispose();
  });
}
