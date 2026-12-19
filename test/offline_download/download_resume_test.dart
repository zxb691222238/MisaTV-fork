import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/services/download/download_resume.dart';

void main() {
  group('ContentRange 解析', () {
    test('解析 206 区间与 416 总长', () {
      final range = ContentRange.parse('bytes 100-199/1000')!;
      expect(range.start, 100);
      expect(range.end, 199);
      expect(range.total, 1000);
      expect(range.length, 100);
      final unsatisfied = ContentRange.parse('bytes */1000')!;
      expect(unsatisfied.total, 1000);
      expect(unsatisfied.length, 0);
      // 206 响应总长为 `*` 时无法确认完整性，按非法区间处理。
      expect(ContentRange.parse('bytes 0-99/*'), isNull);
    });

    test('非法区间返回 null', () {
      expect(ContentRange.parse(null), isNull);
      expect(ContentRange.parse(''), isNull);
      expect(ContentRange.parse('items 0-10/20'), isNull);
      expect(ContentRange.parse('bytes 10-5/20'), isNull);
      expect(ContentRange.parse('bytes 0-20/20'), isNull);
      expect(ContentRange.parse('bytes 0-10/0'), isNull);
    });
  });

  group('206 续传决策', () {
    test('起点、区间、总长与版本一致时追加', () {
      final d = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/1000',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: 'v1',
        storedLastModified: 'Mon, 01 Jan 2026 00:00:00 GMT',
        responseEtag: 'v1',
        responseLastModified: 'Mon, 01 Jan 2026 00:00:00 GMT',
        rangeRequested: true,
      );
      expect(d.action, ResumeAction.append);
      expect(d.appendFrom, 100);
      expect(d.expectedTotal, 1000);
      expect(d.etag, 'v1');
      expect(d.isFailure, isFalse);
    });

    test('起点错位 / 重复区间 → 安全重下', () {
      final d = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 50-149/1000',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(d.action, ResumeAction.restartFresh);
      expect(d.failureCode, DownloadFailureCode.rangeMismatch);
      expect(d.reason, 'rangeStartMismatch');
    });

    test('区间长度与 Content-Length 不一致 → 安全重下', () {
      final d = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/1000',
        contentLength: 50,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(d.action, ResumeAction.restartFresh);
      expect(d.reason, 'rangeLengthMismatch');
    });

    test('总长变化或 ETag 变化 → 版本变化安全重下', () {
      final totalChanged = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/2000',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(totalChanged.action, ResumeAction.restartFresh);
      expect(totalChanged.failureCode, DownloadFailureCode.versionChanged);
      expect(totalChanged.reason, 'totalChanged');

      final etagChanged = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/1000',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: 'v1',
        storedLastModified: '',
        responseEtag: 'v2',
        rangeRequested: true,
      );
      expect(etagChanged.action, ResumeAction.restartFresh);
      expect(etagChanged.failureCode, DownloadFailureCode.versionChanged);
      expect(etagChanged.reason, 'etagChanged');

      final etagMissing = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/1000',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: 'v1',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(etagMissing.action, ResumeAction.restartFresh);
      expect(etagMissing.reason, 'etagMissingOnResume');

      final modifiedChanged = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/1000',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: 't1',
        responseLastModified: 't2',
        rangeRequested: true,
      );
      expect(modifiedChanged.action, ResumeAction.restartFresh);
      expect(modifiedChanged.reason, 'lastModifiedChanged');
    });

    test('206 区间头非法或总长不超出本地 → 安全重下', () {
      final invalid = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-199/*',
        contentLength: 100,
        localBytes: 100,
        storedTotal: 0,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(invalid.action, ResumeAction.restartFresh);
      expect(invalid.reason, 'rangeHeaderInvalid');

      final notBeyond = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 100-99/100',
        contentLength: 0,
        localBytes: 100,
        storedTotal: 0,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(notBeyond.action, ResumeAction.restartFresh);

      final localZeroNonZeroStart = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 10-19/100',
        contentLength: 10,
        localBytes: 0,
        storedTotal: 0,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: false,
      );
      expect(localZeroNonZeroStart.action, ResumeAction.restartFresh);
      expect(localZeroNonZeroStart.reason, 'rangeStartNotZero');

      final fresh206 = decideDownloadResponse(
        statusCode: 206,
        contentRangeHeader: 'bytes 0-99/100',
        contentLength: 100,
        localBytes: 0,
        storedTotal: 0,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: false,
      );
      expect(fresh206.action, ResumeAction.writeFromZero);
      expect(fresh206.expectedTotal, 100);
    });
  });

  group('200 忽略 Range / 416', () {
    test('服务器忽略 Range 返回 200 时从 0 重写，绝不拼接', () {
      final d = decideDownloadResponse(
        statusCode: 200,
        contentLength: 1000,
        localBytes: 400,
        storedTotal: 1000,
        storedEtag: 'v1',
        storedLastModified: '',
        responseEtag: 'v1',
        rangeRequested: true,
      );
      expect(d.action, ResumeAction.writeFromZero);
      expect(d.failureCode, DownloadFailureCode.rangeMismatch);
      expect(d.reason, 'rangeIgnored');
      expect(d.expectedTotal, 1000);
    });

    test('全新 200 采用响应总长与校验器', () {
      final d = decideDownloadResponse(
        statusCode: 200,
        contentLength: 1000,
        localBytes: 0,
        storedTotal: 0,
        storedEtag: '',
        storedLastModified: '',
        responseEtag: 'v9',
        responseLastModified: 'lm',
        rangeRequested: false,
      );
      expect(d.action, ResumeAction.writeFromZero);
      expect(d.expectedTotal, 1000);
      expect(d.etag, 'v9');
      expect(d.lastModified, 'lm');
    });

    test('416 本地确实完整才可完成，否则安全重下', () {
      final complete = decideDownloadResponse(
        statusCode: 416,
        contentRangeHeader: 'bytes */1000',
        contentLength: 0,
        localBytes: 1000,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(complete.action, ResumeAction.completeAlready);
      expect(complete.expectedTotal, 1000);

      final incomplete = decideDownloadResponse(
        statusCode: 416,
        contentRangeHeader: 'bytes */1000',
        contentLength: 0,
        localBytes: 500,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(incomplete.action, ResumeAction.restartFresh);
      expect(incomplete.failureCode, DownloadFailureCode.http416Incomplete);

      final noRange = decideDownloadResponse(
        statusCode: 416,
        contentLength: 0,
        localBytes: 1000,
        storedTotal: 1000,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: true,
      );
      expect(noRange.action, ResumeAction.restartFresh);
    });
  });

  group('HTTP 状态与最终长度', () {
    test('状态码映射', () {
      expect(classifyHttpStatus(401), DownloadFailureCode.needsLogin);
      expect(classifyHttpStatus(403), DownloadFailureCode.needsLogin);
      expect(classifyHttpStatus(404), DownloadFailureCode.sourceUnavailable);
      expect(classifyHttpStatus(410), DownloadFailureCode.sourceUnavailable);
      expect(classifyHttpStatus(500), DownloadFailureCode.http);
      final failed = decideDownloadResponse(
        statusCode: 403,
        contentLength: 0,
        localBytes: 0,
        storedTotal: 0,
        storedEtag: '',
        storedLastModified: '',
        rangeRequested: false,
      );
      expect(failed.action, ResumeAction.fail);
      expect(failed.failureCode, DownloadFailureCode.needsLogin);
    });

    test('截短 / 超长 / 未知长度 / 版本变化都不算成功', () {
      expect(checkFinalLength(received: 100, total: 100).ok, isTrue);
      expect(
        checkFinalLength(received: 99, total: 100).failureCode,
        DownloadFailureCode.incomplete,
      );
      expect(
        checkFinalLength(received: 101, total: 100).failureCode,
        DownloadFailureCode.overlong,
      );
      expect(
        checkFinalLength(received: 100, total: 0).failureCode,
        DownloadFailureCode.unknownLength,
      );
      expect(
        checkFinalLength(
          received: 100,
          total: 100,
          expectedTotal: 200,
        ).failureCode,
        DownloadFailureCode.versionChanged,
      );
    });

    test('磁盘错误分类识别 ENOSPC', () {
      expect(
        classifyDiskError(const OSError('No space left on device', 28)),
        DownloadFailureCode.diskFull,
      );
      expect(
        classifyDiskError('FileSystemException: errno = 28'),
        DownloadFailureCode.diskFull,
      );
      expect(classifyDiskError('磁盘空间不足'), DownloadFailureCode.diskFull);
      expect(
        classifyDiskError(const FormatException('bad')),
        DownloadFailureCode.other,
      );
      expect(
        classifyDiskError('connection reset'),
        DownloadFailureCode.network,
      );
    });

    test('sha256Hex 与摘要稳定', () {
      expect(
        sha256Hex([1, 2, 3]),
        '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
      );
      expect(sha256HexOfText('abc'), sha256Hex([97, 98, 99]));
    });
  });
}
