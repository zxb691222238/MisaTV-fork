/// HTTP 断点续传 / 完整性判断（纯 Dart，可用本机 HTTP 夹具验证）。
///
/// 关键约束：
/// - 206 必须核对起点、区间、总长与资源版本，无法证明连续就安全重下；
/// - 服务器忽略 Range 返回 200 时绝不能把新响应拼在旧 `.part` 后面；
/// - 416 只有确认本地长度确实等于总长才可完成，否则安全重下；
/// - 截短、超长、无进展、长度未知都不能误报成功。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../models/video_download.dart';

/// 续传恢复所需的持久化进度（来自下载记录；重启/重试时传给任务）。
class DownloadResumeState {
  const DownloadResumeState({
    this.localBytes = 0,
    this.expectedTotal = 0,
    this.etag = '',
    this.lastModified = '',
    this.hlsFingerprint = '',
    this.hlsCompletedSegments = 0,
    this.hlsCompletedBytes = 0,
  });

  /// 直链：本地 `.part` 已确认可续传的字节数。
  final int localBytes;
  final int expectedTotal;
  final String etag;
  final String lastModified;

  /// HLS：上次写入的清单指纹、已完成分片数与已落盘字节（含 init 段）。
  final String hlsFingerprint;
  final int hlsCompletedSegments;
  final int hlsCompletedBytes;

  static const DownloadResumeState empty = DownloadResumeState();
}

/// 解析 `Content-Range: bytes a-b/total` 或 416 的 `bytes * /total`。
class ContentRange {
  const ContentRange({
    required this.start,
    required this.end,
    required this.total,
  });

  final int start;
  final int end;

  /// 总长；`*` 时为 0（未知）。
  final int total;

  int get length => start >= 0 && end >= start ? end - start + 1 : 0;

  static ContentRange? parse(String? raw) {
    if (raw == null) return null;
    final text = raw.trim();
    final match = RegExp(
      r'^bytes\s+(?:(\d+)-(\d+)|\*)/(\d+|\*)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (match == null) return null;
    final start = match.group(1) == null ? -1 : int.tryParse(match.group(1)!);
    final end = match.group(2) == null ? -1 : int.tryParse(match.group(2)!);
    final totalRaw = match.group(3)!;
    final total = totalRaw == '*' ? 0 : int.tryParse(totalRaw);
    if (start == null || end == null || total == null) return null;
    if (start >= 0 && (end < start || total <= 0 || end >= total)) return null;
    return ContentRange(start: start, end: end, total: total);
  }
}

enum ResumeAction {
  /// 使用当前响应体从 0 写入（全新下载，或服务器忽略 Range 返回 200）。
  writeFromZero,

  /// 使用当前 206 响应体追加到 `.part` 末尾。
  append,

  /// 当前响应不能安全使用：丢弃响应体，重新发起不带 Range 的请求。
  restartFresh,

  /// 416 且本地长度确实等于总长：可以进入校验/发布。
  completeAlready,

  /// 失败，保留 `.part` 供稍后重试。
  fail,
}

class ResumeDecision {
  const ResumeDecision({
    required this.action,
    this.failureCode = DownloadFailureCode.none,
    this.reason = '',
    this.appendFrom = 0,
    this.expectedTotal = 0,
    this.etag = '',
    this.lastModified = '',
  });

  final ResumeAction action;

  /// 结构性原因（用于日志/测试）；`fail` 时同时是失败码。
  final DownloadFailureCode failureCode;
  final String reason;
  final int appendFrom;
  final int expectedTotal;
  final String etag;
  final String lastModified;

  bool get isFailure => action == ResumeAction.fail;
}

/// 根据本地已有字节与响应头决定下一步动作。
///
/// [contentLength] 为响应体长度，未知时传 -1 或 0。
ResumeDecision decideDownloadResponse({
  required int statusCode,
  String? contentRangeHeader,
  required int contentLength,
  required int localBytes,
  required int storedTotal,
  required String storedEtag,
  required String storedLastModified,
  String responseEtag = '',
  String responseLastModified = '',
  required bool rangeRequested,
}) {
  String pick(String response, String stored) =>
      response.trim().isNotEmpty ? response.trim() : stored.trim();
  final etag = pick(responseEtag, storedEtag);
  final lastModified = pick(responseLastModified, storedLastModified);

  if (statusCode == 416) {
    final range = ContentRange.parse(contentRangeHeader);
    final total = range?.total ?? 0;
    if (localBytes > 0 &&
        total > 0 &&
        localBytes == total &&
        (storedTotal == 0 || storedTotal == total)) {
      return ResumeDecision(
        action: ResumeAction.completeAlready,
        reason: 'http416Complete',
        expectedTotal: total,
        etag: etag,
        lastModified: lastModified,
      );
    }
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.http416Incomplete,
      reason: 'http416Incomplete',
      etag: etag,
      lastModified: lastModified,
    );
  }

  if (statusCode == 200) {
    final total = contentLength > 0 ? contentLength : 0;
    if (rangeRequested && localBytes > 0) {
      // 服务器忽略 Range：不能拼接，直接用这份从 0 开始的响应体重写。
      return ResumeDecision(
        action: ResumeAction.writeFromZero,
        failureCode: DownloadFailureCode.rangeMismatch,
        reason: 'rangeIgnored',
        expectedTotal: total,
        etag: pick(responseEtag, ''),
        lastModified: pick(responseLastModified, ''),
      );
    }
    return ResumeDecision(
      action: ResumeAction.writeFromZero,
      reason: localBytes > 0 ? 'freshOverwrite' : 'fresh',
      expectedTotal: total,
      etag: pick(responseEtag, ''),
      lastModified: pick(responseLastModified, ''),
    );
  }

  if (statusCode != 206) {
    return ResumeDecision(
      action: ResumeAction.fail,
      failureCode: classifyHttpStatus(statusCode),
      reason: 'http$statusCode',
    );
  }

  // ---- 206 ----
  final range = ContentRange.parse(contentRangeHeader);
  if (range == null || range.total <= 0) {
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.rangeMismatch,
      reason: 'rangeHeaderInvalid',
    );
  }
  if (contentLength > 0 && range.length != contentLength) {
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.rangeMismatch,
      reason: 'rangeLengthMismatch',
    );
  }
  if (range.end >= range.total) {
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.rangeMismatch,
      reason: 'rangeEndBeyondTotal',
    );
  }
  if (storedTotal > 0 && range.total != storedTotal) {
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.versionChanged,
      reason: 'totalChanged',
    );
  }
  if (storedEtag.isNotEmpty) {
    if (responseEtag.trim().isEmpty) {
      return ResumeDecision(
        action: ResumeAction.restartFresh,
        failureCode: DownloadFailureCode.versionChanged,
        reason: 'etagMissingOnResume',
      );
    }
    if (responseEtag.trim() != storedEtag.trim()) {
      return ResumeDecision(
        action: ResumeAction.restartFresh,
        failureCode: DownloadFailureCode.versionChanged,
        reason: 'etagChanged',
      );
    }
  }
  if (storedLastModified.isNotEmpty) {
    if (responseLastModified.trim().isEmpty) {
      return ResumeDecision(
        action: ResumeAction.restartFresh,
        failureCode: DownloadFailureCode.versionChanged,
        reason: 'lastModifiedMissingOnResume',
      );
    }
    if (responseLastModified.trim() != storedLastModified.trim()) {
      return ResumeDecision(
        action: ResumeAction.restartFresh,
        failureCode: DownloadFailureCode.versionChanged,
        reason: 'lastModifiedChanged',
      );
    }
  }

  if (localBytes == 0) {
    if (range.start != 0) {
      return ResumeDecision(
        action: ResumeAction.restartFresh,
        failureCode: DownloadFailureCode.rangeMismatch,
        reason: 'rangeStartNotZero',
      );
    }
    return ResumeDecision(
      action: ResumeAction.writeFromZero,
      reason: 'fresh206',
      expectedTotal: range.total,
      etag: etag,
      lastModified: lastModified,
    );
  }

  if (range.start != localBytes) {
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.rangeMismatch,
      reason: 'rangeStartMismatch',
      expectedTotal: range.total,
      etag: etag,
      lastModified: lastModified,
    );
  }
  if (range.total <= localBytes) {
    return ResumeDecision(
      action: ResumeAction.restartFresh,
      failureCode: DownloadFailureCode.rangeMismatch,
      reason: 'rangeTotalNotBeyondLocal',
      expectedTotal: range.total,
      etag: etag,
      lastModified: lastModified,
    );
  }
  return ResumeDecision(
    action: ResumeAction.append,
    reason: 'append',
    appendFrom: localBytes,
    expectedTotal: range.total,
    etag: etag,
    lastModified: lastModified,
  );
}

/// 把 HTTP 状态码映射为失败码（401/403 视为需要登录/授权，404/410 来源不可用）。
DownloadFailureCode classifyHttpStatus(int statusCode) {
  if (statusCode == 401 || statusCode == 403) {
    return DownloadFailureCode.needsLogin;
  }
  if (statusCode == 404 || statusCode == 410) {
    return DownloadFailureCode.sourceUnavailable;
  }
  if (statusCode == 416) return DownloadFailureCode.http416Incomplete;
  return DownloadFailureCode.http;
}

/// 把磁盘写入异常分类：ENOSPC（errno 28）识别为磁盘空间不足。
DownloadFailureCode classifyDiskError(Object error) {
  final text = error.toString().toLowerCase();
  if (text.contains('errno = 28') ||
      text.contains('errno=28') ||
      text.contains('no space left') ||
      text.contains('not enough space') ||
      text.contains('磁盘空间不足') ||
      text.contains('enospc')) {
    return DownloadFailureCode.diskFull;
  }
  if (error is FormatException) return DownloadFailureCode.other;
  return DownloadFailureCode.network;
}

/// 单段响应结束后的最终长度核对。
class DownloadFinalCheck {
  const DownloadFinalCheck({required this.ok, this.failureCode});

  final bool ok;
  final DownloadFailureCode? failureCode;
}

/// 核对已收字节与总长；未知长度不能当作成功。
DownloadFinalCheck checkFinalLength({
  required int received,
  required int total,
  int expectedTotal = 0,
}) {
  if (total <= 0) {
    return const DownloadFinalCheck(
      ok: false,
      failureCode: DownloadFailureCode.unknownLength,
    );
  }
  if (expectedTotal > 0 && total != expectedTotal) {
    return const DownloadFinalCheck(
      ok: false,
      failureCode: DownloadFailureCode.versionChanged,
    );
  }
  if (received > total) {
    return const DownloadFinalCheck(
      ok: false,
      failureCode: DownloadFailureCode.overlong,
    );
  }
  if (received < total) {
    return const DownloadFinalCheck(
      ok: false,
      failureCode: DownloadFailureCode.incomplete,
    );
  }
  return const DownloadFinalCheck(ok: true);
}

/// 内容 SHA-256（小写十六进制）。
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// 字符串 UTF-8 的 SHA-256。
String sha256HexOfText(String text) =>
    sha256.convert(utf8.encode(text)).toString();

/// 空字节摘要（便于测试引用）。
final Uint8List emptyBytes = Uint8List(0);
