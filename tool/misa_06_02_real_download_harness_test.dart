// MISA-06-02 A · J6 真实下载夹具（Windows 本机）。
//
// 用生产 VideoDownloadManager + 本机 Range HTTP 下载 EP16/EP17 到隔离目录
// （每次在 MISA_APP_DIR 或临时目录下新建），记录每集请求数、有效字节、
// 文件 SHA-256 与源文件一致性，供 Windows 实播与重启复核使用。
// 不是预填“已完成”记录；不清理下载文件。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_identity.dart';
import 'package:kniephos/services/download/video_download_manager.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/relay/local_relay.dart';
import 'package:shared_preferences/shared_preferences.dart';

DownloadRequestIdentity _identity(String token) => DownloadRequestIdentity(
  memberId: 'viewer-default',
  scopeKind: 'subscription',
  subscriptionId: 'local-sub',
  workId: 'localA|misa-0602',
  episodeToken: token,
  versionId: 'standard',
  sourceKey: 'localA',
  vodId: 'misa-0602',
  provider: 'localA',
);

Future<void> _waitDone(VideoDownloadManager manager, String recordId) async {
  for (var i = 0; i < 1200; i++) {
    final record = manager.byId(recordId);
    if (record == null) return;
    if (record.status == VideoDownloadStatus.completed ||
        record.status == VideoDownloadStatus.failed ||
        record.status == VideoDownloadStatus.cancelled) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

String _sha(File file) => sha256.convert(file.readAsBytesSync()).toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实下载 EP16/EP17 到隔离便携目录并记录摘要', () async {
    final mediaDir = Platform.environment['MISA_REAL_MEDIA_DIR'];
    if (mediaDir == null || mediaDir.isEmpty) {
      fail('请设置 MISA_REAL_MEDIA_DIR，提供 EP16.mp4 和 EP17.mp4');
    }
    final appDir =
        Platform.environment['MISA_APP_DIR'] ??
        Directory.systemTemp.createTempSync('misa-download-').path;
    final source16 = File('$mediaDir/EP16.mp4');
    final source17 = File('$mediaDir/EP17.mp4');
    expect(source16.existsSync(), isTrue, reason: '缺少 EP16 样本');
    expect(source17.existsSync(), isTrue, reason: '缺少 EP17 样本');

    final root = Directory('$appDir/userdata')..createSync(recursive: true);
    final downloadRoot = root.createTempSync('real-downloads-');

    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final requests = <Map<String, Object>>[];
    final lan = Platform.environment['MISA_LAN_IP']?.trim().isNotEmpty == true
        ? Platform.environment['MISA_LAN_IP']!.trim()
        : '127.0.0.1';
    final server = await HttpServer.bind(lan, 0);
    final files = <String, File>{'/EP16.mp4': source16, '/EP17.mp4': source17};
    server.listen((request) async {
      final entry = <String, Object>{
        'method': request.method,
        'path': request.uri.path,
        'range': request.headers.value(HttpHeaders.rangeHeader) ?? '',
      };
      requests.add(entry);
      final file = files[request.uri.path];
      if (file == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final length = file.lengthSync();
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null && range.startsWith('bytes=')) {
        final spec = range.substring(6).split('-');
        final start = int.tryParse(spec.first) ?? 0;
        final end = spec.length > 1 && spec[1].isNotEmpty
            ? int.tryParse(spec[1]) ?? length - 1
            : length - 1;
        final safeEnd = end.clamp(start, length - 1);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$safeEnd/$length',
        );
        request.response.headers.contentLength = safeEnd - start + 1;
        await request.response.addStream(file.openRead(start, safeEnd + 1));
      } else {
        request.response.headers.contentLength = length;
        request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        await request.response.addStream(file.openRead());
      }
      await request.response.close();
    });

    await LocalRelay.instance.start(
      fileRoot: downloadRoot.path,
      driveTokens: () => const <String, String>{},
      rules: () => const <dynamic>[],
      purifyEnabled: () => false,
      cacheDir: () => downloadRoot.path,
      cacheEnabled: () => true,
      cacheLimitMb: () => 1024,
      guestDriveEnabled: () => false,
    );
    final store = await LocalStore.create();
    final manager = VideoDownloadManager(store)..loadIfNeeded();
    final base = 'http://$lan:${server.port}';
    final watch = Stopwatch()..start();
    manager.start(
      title: 'MISA-06-02 第16集',
      url: '$base/EP16.mp4',
      identity: _identity('S-E16'),
      resourceKind: DownloadResourceKind.offlineCopy,
    );
    manager.start(
      title: 'MISA-06-02 第17集',
      url: '$base/EP17.mp4',
      identity: _identity('S-E17'),
      resourceKind: DownloadResourceKind.offlineCopy,
    );
    for (final record in List<VideoDownloadRecord>.of(manager.records)) {
      await _waitDone(manager, record.id);
    }
    watch.stop();

    final rec16 = manager.records.firstWhere((r) => r.title.contains('第16集'));
    final rec17 = manager.records.firstWhere((r) => r.title.contains('第17集'));
    final file16 = File(rec16.filePath);
    final file17 = File(rec17.filePath);
    final report = <String, Object>{
      'startedAt': DateTime.now().toIso8601String(),
      'elapsedMs': watch.elapsedMilliseconds,
      'appDir': appDir,
      'downloadRoot': downloadRoot.path,
      'serverPort': server.port,
      'lan': lan,
      'ep16': {
        'status': rec16.status.name,
        'verification': rec16.verification.name,
        'path': rec16.filePath,
        'size': file16.existsSync() ? file16.lengthSync() : 0,
        'sourceSize': source16.lengthSync(),
        'sha256': file16.existsSync() ? _sha(file16) : '',
        'sourceSha256': _sha(source16),
        'matchesSource': file16.existsSync() && _sha(file16) == _sha(source16),
      },
      'ep17': {
        'status': rec17.status.name,
        'verification': rec17.verification.name,
        'path': rec17.filePath,
        'size': file17.existsSync() ? file17.lengthSync() : 0,
        'sourceSize': source17.lengthSync(),
        'sha256': file17.existsSync() ? _sha(file17) : '',
        'sourceSha256': _sha(source17),
        'matchesSource': file17.existsSync() && _sha(file17) == _sha(source17),
      },
      'requests': {
        'total': requests.length,
        'ep16': requests.where((r) => r['path'] == '/EP16.mp4').length,
        'ep17': requests.where((r) => r['path'] == '/EP17.mp4').length,
        'ranges': requests
            .where((r) => (r['range'] as String).isNotEmpty)
            .length,
        'sample': requests.take(12).toList(),
      },
    };
    final output =
        Platform.environment['MISA_HARNESS_OUTPUT'] ??
        'build/misa-harness/download';
    final out = File('$output/download-report.json');
    out.parent.createSync(recursive: true);
    out.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));

    expect(rec16.status, VideoDownloadStatus.completed);
    expect(rec17.status, VideoDownloadStatus.completed);
    expect(file16.existsSync(), isTrue);
    expect(file17.existsSync(), isTrue);
    expect(report['ep16'] as Map, containsPair('matchesSource', true));
    expect(report['ep17'] as Map, containsPair('matchesSource', true));

    await server.close(force: true);
    await LocalRelay.instance.stop();
    HttpOverrides.global = previousOverrides;
  });
}
