import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/services/download/download_resume.dart';
import 'package:kniephos/services/download/hls_playlist.dart';
import 'package:kniephos/services/download/video_download_io.dart';
import 'package:path/path.dart' as p;

typedef _Handler = Future<void> Function(HttpRequest req);

Future<void> _serve(
  HttpServer server,
  _Handler handler, {
  List<String>? requests,
}) {
  server.listen((req) async {
    requests?.add(req.uri.path);
    try {
      await handler(req);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  });
  return Future<void>.value();
}

Future<VideoDownloadProgress> _waitTerminal(
  VideoDownloadTask task, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (task.progress.value.active && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return task.progress.value;
}

final Uint8List _data = Uint8List.fromList(
  List<int>.generate(100, (i) => (i * 7 + 3) % 251),
);

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('misa_dl_io_');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  group('直链断点续传与校验（本机 HTTP 夹具）', () {
    test('全新下载完成后校验通过并发布', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        req.response.contentLength = _data.length;
        req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
        req.response.add(_data);
        await req.response.close();
      }, requests: requests);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'video.mp4');
      final task = VideoDownloadTask.start(
        url: '$base/video.mp4',
        fileName: 'video',
        outputDir: dir.path,
        targetPath: target,
      );
      final progress = await _waitTerminal(task);
      expect(progress.done, isTrue);
      expect(progress.error, isEmpty);
      expect(progress.verified, isTrue);
      expect(progress.sha256, sha256Hex(_data));
      expect(progress.failureCode, DownloadFailureCode.none);
      expect(await File(target).readAsBytes(), _data);
      expect(await File('$target.part').exists(), isFalse);
      expect(requests, ['/video.mp4']);
      task.dispose();
    });

    test('206 核对起点/区间/总长/版本后追加，最终摘要一致', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final ranges = <String?>[];
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        final start = range == null
            ? 0
            : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
        req.response.headers.set(
          HttpHeaders.lastModifiedHeader,
          'Mon, 01 Jan 2026 00:00:00 GMT',
        );
        if (start == 0 && range == null) {
          req.response.statusCode = 200;
          req.response.contentLength = _data.length;
          req.response.add(_data);
        } else {
          req.response.statusCode = 206;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${_data.length - 1}/${_data.length}',
          );
          req.response.contentLength = _data.length - start;
          req.response.add(_data.sublist(start));
        }
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'resume.mp4');
      await File('$target.part').writeAsBytes(_data.sublist(0, 40));
      final task = VideoDownloadTask.start(
        url: '$base/resume.mp4',
        fileName: 'resume',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          localBytes: 40,
          expectedTotal: _data.length,
          etag: '"v1"',
          lastModified: 'Mon, 01 Jan 2026 00:00:00 GMT',
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(progress.sha256, sha256Hex(_data));
      expect(await File(target).readAsBytes(), _data);
      expect(ranges, ['bytes=40-']);
      expect(await File('$target.part').exists(), isFalse);
      task.dispose();
    });

    test('服务器忽略 Range 返回 200 时从 0 重写，绝不拼接', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final ranges = <String?>[];
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        ranges.add(req.headers.value(HttpHeaders.rangeHeader));
        req.response.statusCode = 200;
        req.response.contentLength = _data.length;
        req.response.add(_data);
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'ignored.mp4');
      await File('$target.part').writeAsBytes(List<int>.filled(40, 250));
      final task = VideoDownloadTask.start(
        url: '$base/ignored.mp4',
        fileName: 'ignored',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          localBytes: 40,
          expectedTotal: _data.length,
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(await File(target).readAsBytes(), _data);
      expect(await File(target).length(), _data.length);
      expect(ranges, ['bytes=40-']);
      task.dispose();
    });

    test('416 本地确实完整才可完成', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        req.response.statusCode = 416;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */${_data.length}',
        );
        await req.response.close();
      }, requests: requests);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'complete416.mp4');
      await File('$target.part').writeAsBytes(_data);
      final task = VideoDownloadTask.start(
        url: '$base/complete416.mp4',
        fileName: 'complete416',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          localBytes: _data.length,
          expectedTotal: _data.length,
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(progress.sha256, sha256Hex(_data));
      expect(await File(target).readAsBytes(), _data);
      expect(requests, ['/complete416.mp4']);
      task.dispose();
    });

    test('416 本地不完整时安全重下（不误报完成）', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final ranges = <String?>[];
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        if (range != null) {
          req.response.statusCode = 416;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */${_data.length}',
          );
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.contentLength = _data.length;
        req.response.add(_data);
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'incomplete416.mp4');
      await File('$target.part').writeAsBytes(_data.sublist(0, 30));
      final task = VideoDownloadTask.start(
        url: '$base/incomplete416.mp4',
        fileName: 'incomplete416',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          localBytes: 30,
          expectedTotal: _data.length,
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(await File(target).readAsBytes(), _data);
      expect(ranges, ['bytes=30-', null]);
      task.dispose();
    });

    test('版本变化（ETag 变化）时安全重下新内容', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final newData = Uint8List.fromList(
        List<int>.generate(100, (i) => (i * 3 + 11) % 251),
      );
      final ranges = <String?>[];
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        req.response.headers.set(HttpHeaders.etagHeader, '"v2"');
        if (range != null) {
          final start = int.parse(
            RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
          );
          req.response.statusCode = 206;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${newData.length - 1}/${newData.length}',
          );
          req.response.contentLength = newData.length - start;
          req.response.add(newData.sublist(start));
        } else {
          req.response.statusCode = 200;
          req.response.contentLength = newData.length;
          req.response.add(newData);
        }
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'version.mp4');
      await File('$target.part').writeAsBytes(_data.sublist(0, 40));
      final task = VideoDownloadTask.start(
        url: '$base/version.mp4',
        fileName: 'version',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          localBytes: 40,
          expectedTotal: 100,
          etag: '"v1"',
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(progress.sha256, sha256Hex(newData));
      expect(await File(target).readAsBytes(), newData);
      expect(ranges, ['bytes=40-', null]);
      task.dispose();
    });

    test('206 响应体超出区间（超长）不会产出错误成品', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        req.response.statusCode = 206;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 40-99/100',
        );
        // 不设置 Content-Length（chunked），故意多发 10 字节。
        req.response.add(_data.sublist(40));
        req.response.add(List<int>.filled(10, 9));
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'overlong.mp4');
      await File('$target.part').writeAsBytes(_data.sublist(0, 40));
      final task = VideoDownloadTask.start(
        url: '$base/overlong.mp4',
        fileName: 'overlong',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(localBytes: 40, expectedTotal: 100),
      );
      final progress = await _waitTerminal(task);
      expect(progress.done, isFalse);
      expect(progress.error, isNotEmpty);
      expect(progress.failureCode, DownloadFailureCode.overlong);
      expect(await File(target).exists(), isFalse);
      expect(await File('$target.part').exists(), isFalse);
      task.dispose();
    });

    test('无进展（206 空响应体）不会误报成功，保留已完成部分', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        req.response.statusCode = 206;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 40-99/100',
        );
        req.response.add(const <int>[]);
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'no_progress.mp4');
      await File('$target.part').writeAsBytes(_data.sublist(0, 40));
      final task = VideoDownloadTask.start(
        url: '$base/no_progress.mp4',
        fileName: 'no_progress',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(localBytes: 40, expectedTotal: 100),
      );
      final progress = await _waitTerminal(task);
      expect(progress.done, isFalse);
      expect(progress.failureCode, DownloadFailureCode.noProgress);
      expect(await File(target).exists(), isFalse);
      expect((await File('$target.part').readAsBytes()), _data.sublist(0, 40));
      task.dispose();
    });

    test('断流不产出成品；保留部分后可在同一任务目标上续传完成', () async {
      final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => raw.close());
      var flaky = true;
      raw.listen((socket) async {
        final buffer = <int>[];
        try {
          await for (final chunk in socket) {
            buffer.addAll(chunk);
            final text = String.fromCharCodes(buffer);
            if (!text.contains('\r\n\r\n')) continue;
            final rangeMatch = RegExp(
              r'range://s*bytes=(//d+)-',
              caseSensitive: false,
            ).firstMatch(text);
            final start = rangeMatch == null
                ? null
                : int.parse(rangeMatch.group(1)!);
            if (flaky) {
              if (start != null) {
                socket.destroy();
                return;
              }
              socket.add(
                'HTTP/1.1 200 OK\r\nContent-Length: ${_data.length}\r\n'
                        'ETag: "v1"\r\nConnection: close\r\n\r\n'
                    .codeUnits,
              );
              socket.add(_data.sublist(0, 40));
              await socket.flush();
              socket.destroy();
              return;
            }
            if (start != null) {
              final body = _data.sublist(start);
              socket.add(
                'HTTP/1.1 206 Partial Content\r\n'
                        'Content-Range: bytes $start-${_data.length - 1}/${_data.length}\r\n'
                        'Content-Length: ${body.length}\r\nETag: "v1"\r\n'
                        'Connection: close\r\n\r\n'
                    .codeUnits,
              );
              socket.add(body);
            } else {
              socket.add(
                'HTTP/1.1 200 OK\r\nContent-Length: ${_data.length}\r\n'
                        'ETag: "v1"\r\nConnection: close\r\n\r\n'
                    .codeUnits,
              );
              socket.add(_data);
            }
            await socket.flush();
            await socket.close();
            return;
          }
        } catch (_) {
          try {
            socket.destroy();
          } catch (_) {}
        }
      });
      final base = 'http://127.0.0.1:${raw.port}';
      final target = p.join(dir.path, 'flaky.mp4');
      final first = VideoDownloadTask.start(
        url: '$base/flaky.mp4',
        fileName: 'flaky',
        outputDir: dir.path,
        targetPath: target,
      );
      final failed = await _waitTerminal(first);
      expect(failed.done, isFalse);
      expect(failed.error, isNotEmpty);
      expect(await File(target).exists(), isFalse);
      final part = File('$target.part');
      expect(await part.exists(), isTrue);
      final partialLength = await part.length();
      expect(partialLength, greaterThan(0));
      expect(partialLength, lessThanOrEqualTo(40));
      first.dispose();

      flaky = false;
      final second = VideoDownloadTask.start(
        url: '$base/flaky.mp4',
        fileName: 'flaky',
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          localBytes: partialLength,
          expectedTotal: _data.length,
        ),
      );
      final recovered = await _waitTerminal(second);
      expect(recovered.error, isEmpty);
      expect(recovered.done, isTrue);
      expect(recovered.verified, isTrue);
      expect(recovered.sha256, sha256Hex(_data));
      expect(await File(target).readAsBytes(), _data);
      second.dispose();
    });

    test('摘要校验不符时删除临时文件且不产出成品', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        req.response.contentLength = _data.length;
        req.response.add(_data);
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'badsha.mp4');
      final task = VideoDownloadTask.start(
        url: '$base/badsha.mp4',
        fileName: 'badsha',
        outputDir: dir.path,
        targetPath: target,
        expectedSha256: '0' * 64,
      );
      final progress = await _waitTerminal(task);
      expect(progress.done, isFalse);
      expect(progress.failureCode, DownloadFailureCode.verificationFailed);
      expect(await File(target).exists(), isFalse);
      expect(await File('$target.part').exists(), isFalse);
      task.dispose();
    });

    test('HTTP 401/404 给出结构化失败原因，不产出成品', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await _serve(server, (req) async {
        req.response.statusCode = req.uri.path.contains('401') ? 401 : 404;
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final login = VideoDownloadTask.start(
        url: '$base/401.mp4',
        fileName: '401',
        outputDir: dir.path,
        targetPath: p.join(dir.path, '401.mp4'),
      );
      final loginProgress = await _waitTerminal(login);
      expect(loginProgress.failureCode, DownloadFailureCode.needsLogin);
      expect(loginProgress.done, isFalse);
      login.dispose();

      final missing = VideoDownloadTask.start(
        url: '$base/404.mp4',
        fileName: '404',
        outputDir: dir.path,
        targetPath: p.join(dir.path, '404.mp4'),
      );
      final missingProgress = await _waitTerminal(missing);
      expect(
        missingProgress.failureCode,
        DownloadFailureCode.sourceUnavailable,
      );
      expect(await File(p.join(dir.path, '404.mp4')).exists(), isFalse);
      missing.dispose();
    });
  });

  group('HLS 断点续传与源变更防护', () {
    final seg0 = Uint8List.fromList(List<int>.generate(48, (i) => i + 1));
    final seg1 = Uint8List.fromList(List<int>.generate(32, (i) => 200 - i));
    final merged = Uint8List.fromList([...seg0, ...seg1]);
    const mediaPlaylist =
        '#EXTM3U\n#EXTINF:4,\nseg0.ts\n#EXTINF:4,\nseg1.ts\n#EXT-X-ENDLIST\n';

    String fingerprintFor(String base) => hlsPlaylistFingerprint(
      parseHlsMediaPlaylist(mediaPlaylist, '$base/vod.m3u8'),
    );

    Future<void> serveHls(
      HttpServer server, {
      required List<String> requests,
      String playlist = mediaPlaylist,
      bool Function()? failSeg1,
      bool live = false,
      String? master,
    }) async {
      await _serve(server, (req) async {
        final path = req.uri.path;
        if (path == '/master.m3u8') {
          req.response.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          req.response.write(
            master ??
                '#EXTM3U\n'
                    '#EXT-X-STREAM-INF:BANDWIDTH=500000\nlow.m3u8\n'
                    '#EXT-X-STREAM-INF:BANDWIDTH=2000000\nvod.m3u8\n',
          );
        } else if (path.endsWith('.m3u8')) {
          req.response.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          final text = live
              ? '#EXTM3U\n#EXTINF:4,\nseg0.ts\n#EXTINF:4,\nseg1.ts\n'
              : playlist;
          req.response.write(text);
        } else if (path == '/seg0.ts') {
          req.response.contentLength = seg0.length;
          req.response.add(seg0);
        } else if (path == '/seg1.ts') {
          if (failSeg1?.call() == true) {
            req.response.statusCode = 404;
          } else {
            req.response.contentLength = seg1.length;
            req.response.add(seg1);
          }
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      }, requests: requests);
    }

    test('点播清单下载合并校验通过', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await serveHls(server, requests: requests);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'hls.ts');
      final task = VideoDownloadTask.start(
        url: '$base/vod.m3u8',
        fileName: 'hls',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(progress.sha256, sha256Hex(merged));
      expect(progress.completedSegments, 2);
      expect(progress.totalSegments, 2);
      expect(await File(target).readAsBytes(), merged);
      expect(requests, ['/vod.m3u8', '/seg0.ts', '/seg1.ts']);
      task.dispose();
    });

    test('清单指纹一致时从已完成分片继续，不重下已完成分片', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await serveHls(server, requests: requests);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'resume_hls.ts');
      await File('$target.part').writeAsBytes(seg0);
      final task = VideoDownloadTask.start(
        url: '$base/vod.m3u8',
        fileName: 'resume_hls',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          hlsFingerprint: fingerprintFor(base),
          hlsCompletedSegments: 1,
          hlsCompletedBytes: seg0.length,
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.sha256, sha256Hex(merged));
      expect(await File(target).readAsBytes(), merged);
      expect(requests, ['/vod.m3u8', '/seg1.ts']);
      task.dispose();
    });

    test('清单变化（指纹不一致）时整段重下，不混拼旧分片', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await serveHls(server, requests: requests);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'changed_hls.ts');
      await File('$target.part').writeAsBytes(List<int>.filled(48, 9));
      final task = VideoDownloadTask.start(
        url: '$base/vod.m3u8',
        fileName: 'changed_hls',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
        resume: const DownloadResumeState(
          hlsFingerprint: 'old-fingerprint',
          hlsCompletedSegments: 1,
          hlsCompletedBytes: 48,
        ),
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(progress.verified, isTrue);
      expect(progress.hlsFingerprint, fingerprintFor(base));
      expect(await File(target).readAsBytes(), merged);
      expect(requests, ['/vod.m3u8', '/seg0.ts', '/seg1.ts']);
      task.dispose();
    });

    test('丢片失败后保留已落盘分片，修复源后可续传完成', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      var failSeg1 = true;
      addTearDown(() => server.close(force: true));
      await serveHls(server, requests: requests, failSeg1: () => failSeg1);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'lost_seg.ts');
      final first = VideoDownloadTask.start(
        url: '$base/vod.m3u8',
        fileName: 'lost_seg',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
      );
      final failed = await _waitTerminal(first);
      expect(failed.done, isFalse);
      expect(failed.failureCode, DownloadFailureCode.sourceUnavailable);
      expect(await File(target).exists(), isFalse);
      final part = File('$target.part');
      expect(await part.exists(), isTrue);
      expect(await part.readAsBytes(), seg0);
      first.dispose();

      failSeg1 = false;
      final retry = VideoDownloadTask.start(
        url: '$base/vod.m3u8',
        fileName: 'lost_seg',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
        resume: DownloadResumeState(
          hlsFingerprint: fingerprintFor(base),
          hlsCompletedSegments: 1,
          hlsCompletedBytes: seg0.length,
        ),
      );
      final recovered = await _waitTerminal(retry);
      expect(recovered.error, isEmpty);
      expect(recovered.done, isTrue);
      expect(recovered.sha256, sha256Hex(merged));
      expect(await File(target).readAsBytes(), merged);
      expect(requests.where((r) => r == '/seg0.ts'), hasLength(1));
      expect(requests.where((r) => r == '/seg1.ts'), hasLength(2));
      retry.dispose();
    });

    test('直播清单拒绝下载并说明原因', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await serveHls(server, requests: requests, live: true);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'live.ts');
      final task = VideoDownloadTask.start(
        url: '$base/live.m3u8',
        fileName: 'live',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
      );
      final progress = await _waitTerminal(task);
      expect(progress.done, isFalse);
      expect(progress.failureCode, DownloadFailureCode.unsupportedLive);
      expect(await File(target).exists(), isFalse);
      expect(requests, ['/live.m3u8']);
      task.dispose();
    });

    test('主清单按最高码率选档并下载', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      addTearDown(() => server.close(force: true));
      await serveHls(server, requests: requests);
      final base = 'http://127.0.0.1:${server.port}';
      final target = p.join(dir.path, 'master.ts');
      final task = VideoDownloadTask.start(
        url: '$base/master.m3u8',
        fileName: 'master',
        hls: true,
        outputDir: dir.path,
        targetPath: target,
      );
      final progress = await _waitTerminal(task);
      expect(progress.error, isEmpty);
      expect(progress.done, isTrue);
      expect(await File(target).readAsBytes(), merged);
      expect(requests, ['/master.m3u8', '/vod.m3u8', '/seg0.ts', '/seg1.ts']);
      task.dispose();
    });
  });
}
