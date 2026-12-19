import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart' as pc;

import '../../core/errors/app_error.dart';
import '../../core/logging/app_log.dart';
import '../../models/video_download.dart';
import '../../models/video_download_record.dart';
import '../relay/local_relay.dart';
import 'download_resume.dart';
import 'hls_playlist.dart';

/// 下载目录：复用「边播边缓存」的磁盘路径，放在它下面的 `downloads/`。
///
/// 缓存池按 LRU 清理，下载文件放在子目录里并由缓存清理逻辑跳过，
/// 因此「清空播放缓存」不会误删已下载的视频。
String videoDownloadDir() {
  final root = LocalRelay.instance.streamCacheDir.trim();
  if (root.isEmpty) return '';
  return p.join(root, 'downloads');
}

/// 直链下载可用的扩展名（取自 URL 路径）；识别不了时用 [fallback]。
String videoDownloadExtension(String url, [String fallback = 'mp4']) {
  try {
    final segments = Uri.parse(url).pathSegments;
    if (segments.isNotEmpty) {
      final ext = p
          .extension(segments.last)
          .replaceFirst('.', '')
          .toLowerCase();
      if (RegExp(r'^(mp4|m4v|mkv|mov|webm|flv|ts|avi|wmv|rmvb)$')
          .hasMatch(ext)) {
        return ext;
      }
    }
  } catch (_) {}
  return fallback;
}

/// 给直链下载分配一个不会覆盖已有文件的路径（同名追加 `(2)`）。
///
/// 已存在的 `.part` 也算占用：那条半截文件属于上一次失败的任务，
/// 新任务继续写同一个文件会把两段内容拼坏。
String allocateDownloadPath(String dir, String title, String url) {
  final root = dir.trim();
  if (root.isEmpty) return '';
  final name = sanitizeDownloadFileName(title);
  final ext = videoDownloadExtension(url);
  var candidate = p.join(root, '$name.$ext');
  var index = 2;
  while (File(candidate).existsSync() || File('$candidate.part').existsSync()) {
    candidate = p.join(root, '$name ($index).$ext');
    index++;
  }
  return candidate;
}

/// 根据缓存条目的 Content-Type 选择离线副本扩展名（不固定写死 `.mp4`）。
String downloadExtensionForContentType(
  String contentType, [
  String fallback = 'mp4',
]) {
  final value = contentType.toLowerCase().split(';').first.trim();
  if (value.contains('matroska')) return 'mkv';
  if (value.contains('quicktime')) return 'mov';
  if (value.contains('webm')) return 'webm';
  if (value.contains('x-msvideo') || value.contains('avi')) return 'avi';
  if (value.contains('x-flv')) return 'flv';
  if (value.contains('mpegurl') || value.contains('mp2t')) return fallback;
  if (value.contains('mp4') || value.contains('m4v')) return 'mp4';
  return fallback;
}

/// 按指定扩展名分配不覆盖已有文件的路径。
String allocateDownloadPathForExtension(
  String dir,
  String title,
  String extension,
) {
  final root = dir.trim();
  if (root.isEmpty) return '';
  final ext = extension.replaceFirst('.', '').trim().isEmpty
      ? 'mp4'
      : extension.replaceFirst('.', '').trim().toLowerCase();
  final name = sanitizeDownloadFileName(title);
  var candidate = p.join(root, '$name.$ext');
  var index = 2;
  while (File(candidate).existsSync() || File('$candidate.part').existsSync()) {
    candidate = p.join(root, '$name ($index).$ext');
    index++;
  }
  return candidate;
}

/// 删除一个下载文件以及它的 `.part` 临时文件。
Future<void> deleteDownloadFile(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return;
  for (final item in [trimmed, '$trimmed.part']) {
    try {
      final file = File(item);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

/// 扫描下载目录：用来展示「记录已清除、文件还在」的条目。
Future<List<LocalDownloadFile>> scanVideoDownloadFiles() async {
  final root = videoDownloadDir();
  if (root.isEmpty) return const [];
  final directory = Directory(root);
  if (!await directory.exists()) return const [];
  final files = <LocalDownloadFile>[];
  try {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      try {
        final stat = await entity.stat();
        files.add(
          LocalDownloadFile(
            path: entity.path,
            size: stat.size,
            modified: stat.modified,
            partial: name.endsWith('.part'),
          ),
        );
      } catch (_) {}
    }
  } catch (_) {}
  files.sort((a, b) => b.modified.compareTo(a.modified));
  return files;
}

class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}

class _DownloadFailure implements Exception {
  const _DownloadFailure(this.code, [this.message]);

  final DownloadFailureCode code;
  final String? message;

  String get text =>
      (message == null || message!.isEmpty) ? code.message : message!;
}

/// 单次视频下载（HLS 分片合并 / 直链文件）。
///
/// 走本地中继的 `/play` 地址下载：Referer / UA / Cookie / 网盘凭据都由中继注入，
/// 与播放器实际取流是同一条路径 —— 这也是「复用边下边播链路」的含义。
class VideoDownloadTask {
  VideoDownloadTask._(
    this._url,
    this._sourceUrl,
    this._headers,
    this._fileName,
    this._outputDir,
    this._hls,
    this._targetPath,
    this._resume,
    this._expectedSha256,
    this._idleTimeout,
  );

  static VideoDownloadTask start({
    required String url,
    Map<String, String> headers = const {},
    required String fileName,
    String? sourceUrl,
    bool? hls,
    String? outputDir,
    String? targetPath,
    DownloadResumeState resume = DownloadResumeState.empty,
    String expectedSha256 = '',
    Duration idleTimeout = const Duration(seconds: 20),
  }) {
    final task = VideoDownloadTask._(
      url,
      sourceUrl ?? url,
      Map<String, String>.from(headers),
      sanitizeDownloadFileName(fileName),
      outputDir,
      hls,
      targetPath,
      resume,
      expectedSha256.trim().toLowerCase(),
      idleTimeout,
    );
    unawaited(task._run());
    return task;
  }

  final ValueNotifier<VideoDownloadProgress> progress = ValueNotifier(
    const VideoDownloadProgress(),
  );

  final String _url;
  final String _sourceUrl;
  final Map<String, String> _headers;
  final String _fileName;
  final String? _outputDir;
  final bool? _hls;

  /// 固定目标路径（直链与 HLS 都使用；重启续传同一目标）。
  final String? _targetPath;
  final DownloadResumeState _resume;
  final String _expectedSha256;
  final Duration _idleTimeout;

  /// 实际写入目录（开始下载后才有值）。
  String directory = '';

  bool _cancelled = false;
  bool _paused = false;
  bool _disposed = false;
  HttpClient? _client;
  IOSink? _sink;

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
  }

  /// 暂停：停止读流并保留已完成的部分（直链下次用 Range 续传，HLS 从已完成分片继续）。
  void pause() {
    _cancelled = true;
    _paused = true;
    _client?.close(force: true);
  }

  void dispose() {
    _disposed = true;
    progress.dispose();
  }

  Future<void> _run() async {
    try {
      final dir = (_outputDir ?? videoDownloadDir()).trim();
      if (dir.isEmpty) {
        throw const _DownloadFailure(
          DownloadFailureCode.storageUnsafe,
          '还没有可用的下载目录（边播缓存未启用）',
        );
      }
      final target = Directory(dir);
      await target.create(recursive: true);
      directory = target.path;
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      _client = client;
      final isHls = _hls ?? looksLikeHlsUrl(_sourceUrl);
      if (isHls) {
        await _runHls(client, target);
      } else {
        await _runDirect(client, target);
      }
      if (_cancelled) {
        if (_paused) {
          _emit(progress.value.copyWith(paused: true, stage: '已暂停'));
        } else {
          _emit(progress.value.copyWith(cancelled: true, stage: '已取消'));
        }
      } else {
        _emit(progress.value.copyWith(done: true, stage: '已完成'));
        AppLog.i('download', '视频下载完成：${progress.value.path}');
      }
    } catch (e) {
      if (e is _DownloadCancelled || _cancelled) {
        if (_paused) {
          _emit(progress.value.copyWith(paused: true, stage: '已暂停'));
        } else {
          _emit(progress.value.copyWith(cancelled: true, stage: '已取消'));
        }
      } else {
        final failure = _classify(e);
        _emit(
          progress.value.copyWith(
            error: failure.text,
            failureCode: failure.code,
            stage: '下载失败',
          ),
        );
        AppLog.w(
          'download',
          '视频下载失败 code=${failure.code.wire} ${failure.text}',
          e,
        );
      }
      await _closeSink();
    } finally {
      _client?.close(force: true);
      _client = null;
    }
  }

  _DownloadFailure _classify(Object error) {
    if (error is _DownloadFailure) return error;
    if (error is FileSystemException) {
      final code = classifyDiskError(error);
      return _DownloadFailure(code, code.message);
    }
    if (error is SocketException ||
        error is HttpException ||
        error is TimeoutException ||
        error is HandshakeException) {
      return const _DownloadFailure(
        DownloadFailureCode.network,
        '网络连接中断，可稍后重试续传',
      );
    }
    if (error is StateError) {
      return _DownloadFailure(DownloadFailureCode.other, error.message);
    }
    return _DownloadFailure(
      DownloadFailureCode.other,
      describeAppError(error).message,
    );
  }

  void _emit(VideoDownloadProgress next) {
    if (_disposed) return;
    progress.value = next;
  }

  Future<void> _closeSink() async {
    final sink = _sink;
    _sink = null;
    try {
      await sink?.close();
    } catch (_) {}
  }

  // ---- 直链文件 ----

  Future<void> _runDirect(HttpClient client, Directory dir) async {
    final ext = videoDownloadExtension(_sourceUrl);
    final target = _targetPath != null && _targetPath.isNotEmpty
        ? File(_targetPath)
        : _uniqueFile(dir, ext);
    final tmp = File('${target.path}.part');
    var localBytes = 0;
    try {
      if (await tmp.exists()) localBytes = await tmp.length();
    } catch (_) {
      localBytes = 0;
    }
    var storedEtag = '';
    var storedLastModified = '';
    var storedTotal = 0;
    if (localBytes > 0) {
      if (_resume.expectedTotal > 0 && localBytes > _resume.expectedTotal) {
        // 本地比记录的还长：不可信，安全重下。
        await _truncate(tmp);
        localBytes = 0;
      } else {
        storedEtag = _resume.etag;
        storedLastModified = _resume.lastModified;
        storedTotal = _resume.expectedTotal;
      }
    }
    var total = storedTotal;
    var restarts = 0;
    var lastEmit = 0;
    var rounds = 0;
    _emit(
      VideoDownloadProgress(
        receivedBytes: localBytes,
        totalBytes: total,
        stage: '下载中…',
        targetPath: target.path,
        etag: storedEtag,
        lastModified: storedLastModified,
      ),
    );
    while (true) {
      if (_cancelled) throw const _DownloadCancelled();
      if (++rounds > 2000) {
        throw const _DownloadFailure(
          DownloadFailureCode.noProgress,
          '下载分段过多或服务器响应异常，已保留已完成部分',
        );
      }
      final rangeRequested = localBytes > 0;
      final res = await _get(
        client,
        _url,
        range: rangeRequested ? 'bytes=$localBytes-' : null,
        accept416: true,
      );
      final bytesBeforePump = localBytes;
      final decision = decideDownloadResponse(
        statusCode: res.statusCode,
        contentRangeHeader: res.headers.value(HttpHeaders.contentRangeHeader),
        contentLength: res.contentLength,
        localBytes: localBytes,
        storedTotal: storedTotal,
        storedEtag: storedEtag,
        storedLastModified: storedLastModified,
        responseEtag: res.headers.value(HttpHeaders.etagHeader) ?? '',
        responseLastModified:
            res.headers.value(HttpHeaders.lastModifiedHeader) ?? '',
        rangeRequested: rangeRequested,
      );
      switch (decision.action) {
        case ResumeAction.fail:
          await _drain(res);
          throw _DownloadFailure(decision.failureCode, decision.reason);
        case ResumeAction.restartFresh:
          await _drain(res);
          restarts++;
          if (restarts > 3) {
            throw _DownloadFailure(
              decision.failureCode == DownloadFailureCode.none
                  ? DownloadFailureCode.other
                  : decision.failureCode,
              '多次尝试后仍无法确认续传一致性，已停止；可稍后重试',
            );
          }
          await _truncate(tmp);
          localBytes = 0;
          storedEtag = '';
          storedLastModified = '';
          storedTotal = 0;
          total = 0;
          _emit(
            progress.value.copyWith(
              receivedBytes: 0,
              totalBytes: 0,
              etag: '',
              lastModified: '',
              stage: '源文件已变化，正在重新下载…',
            ),
          );
          continue;
        case ResumeAction.completeAlready:
          await _drain(res);
          final check = checkFinalLength(
            received: localBytes,
            total: decision.expectedTotal,
          );
          if (!check.ok) {
            await _truncate(tmp);
            localBytes = 0;
            storedEtag = '';
            storedLastModified = '';
            storedTotal = 0;
            total = 0;
            continue;
          }
          total = decision.expectedTotal;
          await _finishDirect(tmp, target, localBytes, total);
          return;
        case ResumeAction.writeFromZero:
          storedEtag = decision.etag;
          storedLastModified = decision.lastModified;
          storedTotal = decision.expectedTotal;
          total = decision.expectedTotal;
          localBytes = 0;
          _emit(
            progress.value.copyWith(
              receivedBytes: 0,
              totalBytes: total,
              etag: storedEtag,
              lastModified: storedLastModified,
              targetPath: target.path,
              stage: '下载中…',
            ),
          );
          final result = await _pumpDirectBody(
            res,
            tmp,
            startAt: 0,
            total: total,
            mode: FileMode.write,
            targetPath: target.path,
            etag: storedEtag,
            lastModified: storedLastModified,
            lastEmit: lastEmit,
          );
          localBytes = result.received;
          lastEmit = result.lastEmit;
          break;
        case ResumeAction.append:
          storedEtag = decision.etag;
          storedLastModified = decision.lastModified;
          storedTotal = decision.expectedTotal;
          total = decision.expectedTotal;
          final result = await _pumpDirectBody(
            res,
            tmp,
            startAt: localBytes,
            total: total,
            mode: FileMode.append,
            targetPath: target.path,
            etag: storedEtag,
            lastModified: storedLastModified,
            lastEmit: lastEmit,
          );
          localBytes = result.received;
          lastEmit = result.lastEmit;
          break;
      }
      if (_cancelled) throw const _DownloadCancelled();
      if (total <= 0) {
        throw const _DownloadFailure(
          DownloadFailureCode.unknownLength,
          '服务器未提供文件长度，无法确认完整性，未标记完成',
        );
      }
      if (localBytes > total) {
        await _truncate(tmp);
        throw const _DownloadFailure(
          DownloadFailureCode.overlong,
          '响应超出声明长度，已丢弃损坏部分',
        );
      }
      if (localBytes == total) {
        await _finishDirect(tmp, target, localBytes, total);
        return;
      }
      // 还没收完（例如中继按 32MB 分段）：继续请求剩余部分。
      // 本轮一个字节都没收到就说明没有进展，不能无限循环空转。
      if (localBytes <= bytesBeforePump) {
        throw const _DownloadFailure(
          DownloadFailureCode.noProgress,
          '下载没有进展，已保留已完成部分，可稍后重试',
        );
      }
    }
  }

  Future<_PumpResult> _pumpDirectBody(
    HttpClientResponse res,
    File tmp, {
    required FileMode mode,
    required int startAt,
    required int total,
    required String targetPath,
    required String etag,
    required String lastModified,
    required int lastEmit,
  }) async {
    final sink = tmp.openWrite(mode: mode);
    _sink = sink;
    var received = startAt;
    var emitAt = lastEmit;
    try {
      await for (final chunk in res.timeout(_idleTimeout)) {
        if (_cancelled) {
          await _closeSink();
          if (!_paused) await _delete(tmp);
          throw const _DownloadCancelled();
        }
        if (total > 0 && received + chunk.length > total) {
          await _closeSink();
          await _delete(tmp);
          throw const _DownloadFailure(
            DownloadFailureCode.overlong,
            '响应超出声明长度，已丢弃损坏部分',
          );
        }
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - emitAt >= 120) {
          emitAt = now;
          _emit(
            progress.value.copyWith(
              receivedBytes: received,
              totalBytes: total > 0 ? total : 0,
              stage: '下载中…',
              targetPath: targetPath,
              etag: etag,
              lastModified: lastModified,
            ),
          );
        }
      }
      await sink.flush();
      await sink.close();
      _sink = null;
    } on _DownloadCancelled {
      rethrow;
    } on _DownloadFailure {
      rethrow;
    } catch (e) {
      await _closeSink();
      if (_cancelled) {
        if (!_paused) await _delete(tmp);
        throw const _DownloadCancelled();
      }
      final failure = _classify(e);
      throw _DownloadFailure(failure.code, failure.text);
    }
    if (_cancelled) {
      if (!_paused) await _delete(tmp);
      throw const _DownloadCancelled();
    }
    _emit(
      progress.value.copyWith(
        receivedBytes: received,
        totalBytes: total > 0 ? total : 0,
        stage: '下载中…',
        targetPath: targetPath,
        etag: etag,
        lastModified: lastModified,
      ),
    );
    return _PumpResult(received: received, lastEmit: emitAt);
  }

  Future<void> _finishDirect(
    File tmp,
    File target,
    int received,
    int total,
  ) async {
    final check = checkFinalLength(received: received, total: total);
    if (!check.ok) {
      throw _DownloadFailure(
        check.failureCode ?? DownloadFailureCode.incomplete,
        (check.failureCode ?? DownloadFailureCode.incomplete).message,
      );
    }
    final length = await tmp.length();
    if (length != received || length != total) {
      throw const _DownloadFailure(
        DownloadFailureCode.incomplete,
        '本地文件长度与预期不一致，可重试续传',
      );
    }
    final digest = await _fileSha256(tmp);
    if (_expectedSha256.isNotEmpty && digest != _expectedSha256) {
      await _delete(tmp);
      throw const _DownloadFailure(
        DownloadFailureCode.verificationFailed,
        '文件完整性校验失败，请重新下载',
      );
    }
    final path = await _commit(tmp, target);
    _emit(
      progress.value.copyWith(
        receivedBytes: received,
        totalBytes: total,
        path: path,
        targetPath: path,
        verified: true,
        sha256: digest,
        failureCode: DownloadFailureCode.none,
        error: '',
        stage: '已完成',
      ),
    );
  }

  // ---- HLS ----

  Future<void> _runHls(HttpClient client, Directory dir) async {
    var mediaUrl = _url;
    var text = await _fetchText(client, mediaUrl);
    if (isHlsMasterPlaylist(text)) {
      final variant = pickHlsVariant(text, mediaUrl);
      if (variant == null) {
        throw const _DownloadFailure(
          DownloadFailureCode.unsupportedFormat,
          'HLS 主清单里没有可用码率',
        );
      }
      mediaUrl = variant;
      text = await _fetchText(client, mediaUrl);
    }
    if (_cancelled) throw const _DownloadCancelled();
    if (isHlsLivePlaylist(text)) {
      throw const _DownloadFailure(
        DownloadFailureCode.unsupportedLive,
        '直播或未结束的 HLS 清单不支持下载',
      );
    }
    final playlist = parseHlsMediaPlaylist(text, mediaUrl);
    if (playlist.segments.isEmpty) {
      throw const _DownloadFailure(
        DownloadFailureCode.unsupportedFormat,
        'HLS 清单里没有分片',
      );
    }
    final fingerprint = hlsPlaylistFingerprint(playlist);
    final ext = playlist.initUri == null ? 'ts' : 'mp4';
    final target = _targetPath != null && _targetPath.isNotEmpty
        ? File(_targetPath)
        : _uniqueFile(dir, ext);
    final tmp = File('${target.path}.part');
    final total = playlist.segments.length;

    var completed = 0;
    var received = 0;
    var samePlaylist = true;
    if (_resume.hlsFingerprint.isNotEmpty &&
        _resume.hlsFingerprint != fingerprint) {
      samePlaylist = false;
    }
    if (samePlaylist && _resume.hlsCompletedSegments > 0) {
      var actual = 0;
      try {
        if (await tmp.exists()) actual = await tmp.length();
      } catch (_) {
        actual = 0;
      }
      if (actual >= _resume.hlsCompletedBytes &&
          _resume.hlsCompletedSegments <= total) {
        completed = _resume.hlsCompletedSegments;
        received = _resume.hlsCompletedBytes;
        if (actual > received) {
          final raf = await tmp.open(mode: FileMode.append);
          await raf.truncate(received);
          await raf.close();
        }
      }
    }
    if (completed == 0) {
      // 无法证明旧分片属于同一清单：安全重下。
      if (await tmp.exists()) await _delete(tmp);
      received = 0;
    }
    _emit(
      VideoDownloadProgress(
        receivedBytes: received,
        totalSegments: total,
        completedSegments: completed,
        stage: '下载分片 $completed/$total',
        targetPath: target.path,
        hlsFingerprint: fingerprint,
      ),
    );
    final keys = <String, Uint8List>{};
    final sink = completed > 0
        ? tmp.openWrite(mode: FileMode.append)
        : tmp.openWrite(mode: FileMode.write);
    _sink = sink;
    var lastPersistedBytes = received;
    try {
      final initUri = playlist.initUri;
      if (completed == 0 && initUri != null && initUri.isNotEmpty) {
        final init = await _fetchBytes(client, initUri);
        sink.add(init);
        received += init.length;
        await sink.flush();
        lastPersistedBytes = received;
      }
      for (var index = completed; index < total; index++) {
        if (_cancelled) throw const _DownloadCancelled();
        final segment = playlist.segments[index];
        final data = await _fetchSegment(client, segment, keys);
        sink.add(data);
        received += data.length;
        await sink.flush();
        lastPersistedBytes = received;
        completed = index + 1;
        _emit(
          progress.value.copyWith(
            receivedBytes: received,
            totalBytes: 0,
            completedSegments: completed,
            totalSegments: total,
            stage: '下载分片 $completed/$total',
            targetPath: target.path,
            hlsFingerprint: fingerprint,
            failureCode: DownloadFailureCode.none,
            error: '',
          ),
        );
      }
      await sink.close();
      _sink = null;
    } on _DownloadCancelled {
      await _closeSink();
      if (!_paused) await _delete(tmp);
      rethrow;
    } on _DownloadFailure {
      await _closeSink();
      await _truncateTo(tmp, lastPersistedBytes);
      rethrow;
    } catch (e) {
      await _closeSink();
      if (_cancelled) {
        if (!_paused) await _delete(tmp);
        throw const _DownloadCancelled();
      }
      await _truncateTo(tmp, lastPersistedBytes);
      final failure = _classify(e);
      throw _DownloadFailure(failure.code, failure.text);
    }
    if (_cancelled) {
      if (!_paused) await _delete(tmp);
      throw const _DownloadCancelled();
    }
    final length = await tmp.length();
    if (length != received) {
      await _truncateTo(tmp, lastPersistedBytes);
      throw const _DownloadFailure(
        DownloadFailureCode.incomplete,
        'HLS 合并文件长度异常，可重试续传',
      );
    }
    final digest = await _fileSha256(tmp);
    if (_expectedSha256.isNotEmpty && digest != _expectedSha256) {
      await _delete(tmp);
      throw const _DownloadFailure(
        DownloadFailureCode.verificationFailed,
        '文件完整性校验失败，请重新下载',
      );
    }
    final path = await _commit(tmp, target);
    _emit(
      progress.value.copyWith(
        receivedBytes: received,
        totalBytes: received,
        completedSegments: total,
        totalSegments: total,
        path: path,
        targetPath: path,
        verified: true,
        sha256: digest,
        hlsFingerprint: fingerprint,
        failureCode: DownloadFailureCode.none,
        error: '',
        stage: '已完成',
      ),
    );
  }

  Future<Uint8List> _fetchSegment(
    HttpClient client,
    HlsSegment segment,
    Map<String, Uint8List> keys,
  ) async {
    var data = await _fetchBytes(
      client,
      segment.url,
      range: segment.range?.value,
    );
    final keyUri = segment.keyUri;
    if (keyUri != null && keyUri.isNotEmpty) {
      final key = keys[keyUri] ?? await _fetchBytes(client, keyUri);
      keys[keyUri] = key;
      data = _decryptAes128(data, key, _ivFor(segment.ivHex, segment.sequence));
    }
    return data;
  }

  // ---- HTTP ----

  Future<HttpClientResponse> _get(
    HttpClient client,
    String url, {
    String? range,
    bool accept416 = false,
  }) async {
    final uri = Uri.parse(url);
    final req = await client.getUrl(uri);
    for (final entry in _headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    if (range != null && range.isNotEmpty) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
    final res = await req.close();
    final ok =
        res.statusCode == 200 ||
        res.statusCode == 206 ||
        (accept416 && res.statusCode == 416);
    if (!ok) {
      await res.drain<void>();
      final code = classifyHttpStatus(res.statusCode);
      throw _DownloadFailure(
        code,
        '请求失败（HTTP ${res.statusCode}）：${code.message}',
      );
    }
    return res;
  }

  Future<void> _drain(HttpClientResponse res) async {
    try {
      await res.drain<void>();
    } catch (_) {}
  }

  Future<String> _fetchText(HttpClient client, String url) async {
    const maxBytes = 8 * 1024 * 1024;
    final res = await _get(client, url);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(_idleTimeout)) {
      if (_cancelled) throw const _DownloadCancelled();
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw const _DownloadFailure(
          DownloadFailureCode.unsupportedFormat,
          'HLS 清单过大',
        );
      }
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  Future<Uint8List> _fetchBytes(
    HttpClient client,
    String url, {
    String? range,
  }) async {
    final res = await _get(client, url, range: range);
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in res.timeout(_idleTimeout)) {
        if (_cancelled) throw const _DownloadCancelled();
        builder.add(chunk);
      }
    } on TimeoutException {
      throw const _DownloadFailure(
        DownloadFailureCode.network,
        '下载分片超时，可稍后重试续传',
      );
    }
    return builder.takeBytes();
  }

  // ---- 解密 / 文件 ----

  Uint8List _decryptAes128(Uint8List data, Uint8List key, Uint8List iv) {
    if (key.length != 16) {
      throw const _DownloadFailure(
        DownloadFailureCode.unsupportedEncryption,
        'HLS 密钥长度不是 16 字节',
      );
    }
    if (data.isEmpty) return data;
    if (data.length % 16 != 0) {
      throw const _DownloadFailure(
        DownloadFailureCode.unsupportedEncryption,
        'HLS 分片长度不是 16 的倍数',
      );
    }
    final cipher = pc.CBCBlockCipher(pc.AESEngine())
      ..init(false, pc.ParametersWithIV(pc.KeyParameter(key), iv));
    final out = Uint8List(data.length);
    for (var offset = 0; offset < data.length; offset += 16) {
      cipher.processBlock(data, offset, out, offset);
    }
    // PKCS7 去填充（HLS AES-128 规范要求）。
    final pad = out.last;
    if (pad >= 1 && pad <= 16 && out.length >= pad) {
      var valid = true;
      for (var i = out.length - pad; i < out.length; i++) {
        if (out[i] != pad) {
          valid = false;
          break;
        }
      }
      if (valid) return Uint8List.sublistView(out, 0, out.length - pad);
    }
    return out;
  }

  Uint8List _ivFor(String? hex, int sequence) {
    if (hex != null) {
      final clean = hex.replaceFirst(RegExp(r'^0x', caseSensitive: false), '');
      if (clean.length == 32) {
        final bytes = <int>[];
        for (var i = 0; i < 32; i += 2) {
          final byte = int.tryParse(clean.substring(i, i + 2), radix: 16);
          if (byte == null) break;
          bytes.add(byte);
        }
        if (bytes.length == 16) return Uint8List.fromList(bytes);
      }
    }
    final iv = Uint8List(16);
    var value = sequence;
    for (var i = 15; i >= 0 && value > 0; i--) {
      iv[i] = value & 0xff;
      value >>= 8;
    }
    return iv;
  }

  File _uniqueFile(Directory dir, String ext) {
    var candidate = File(p.join(dir.path, '$_fileName.$ext'));
    var index = 2;
    while (candidate.existsSync() ||
        File('${candidate.path}.part').existsSync()) {
      candidate = File(p.join(dir.path, '$_fileName ($index).$ext'));
      index++;
    }
    return candidate;
  }

  Future<String> _commit(File tmp, File target) async {
    if (await target.exists()) {
      try {
        await target.delete();
      } catch (_) {}
    }
    await tmp.rename(target.path);
    return target.path;
  }

  Future<void> _delete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _truncate(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _truncateTo(File file, int length) async {
    try {
      if (!await file.exists()) return;
      final raf = await file.open(mode: FileMode.append);
      await raf.truncate(length);
      await raf.close();
    } catch (_) {}
  }

  Future<String> _fileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }
}

class _PumpResult {
  const _PumpResult({required this.received, required this.lastEmit});

  final int received;
  final int lastEmit;
}
