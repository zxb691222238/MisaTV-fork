// 网盘「免登录（游客态）」取链的公共件。
//
// 与 [quark_native] / [uc_native] 的账号链路并列：那两个必须带已登录 Cookie，
// 这里**全程不带任何 Cookie**，同样只读分享、不转存、不写用户网盘。
//
// 契约来自网盘解析前端的「免登录」开关（noLoginMode=true）：
//   夸克：token / detail 走 drive-pc.quark.cn（游客 UA）→ 直链走
//         drive.quark.cn 的 share/sharepage/rich_text/preview（h5 入口）。
//   UC  ：token / detail 走 pc-api.uc.cn（UC 客户端 UA）→ 直链走
//         file/download?fr=wechat（微信端入口，字段名 fids_token）。
//
// ★ 播放请求头与账号链路完全不同：游客直链**不能带 Cookie**（夸克连 Referer
//   都不能带），否则 CDN 直接 403。中继侧靠 `ng=1` 标记跳过账号 Cookie 注入。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'drive_descriptor.dart';

/// 夸克游客 UA：普通桌面浏览器（免登录接口认这个，不能用客户端 UA）。
const guestBrowserUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

/// UC 免登录 UA：UC 网盘客户端（换成普通浏览器 UA 会被判非法请求）。
const guestClientUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) uc-cloud-drive/2.5.20 Chrome/100.0.4896.160 '
    'Electron/18.3.5.4-b478491100 Safari/537.36 Channel/pckk_other_ch';

/// 一次游客请求（便于单测注入假传输层）。
class GuestRequest {
  const GuestRequest({
    required this.uri,
    this.method = 'GET',
    this.headers = const <String, String>{},
    this.body,
  });

  final Uri uri;
  final String method;
  final Map<String, String> headers;
  final String? body;
}

/// 一次游客响应：只保留解析 JSON 需要的部分。
class GuestResponse {
  const GuestResponse({
    required this.status,
    required this.text,
    this.contentType = '',
  });

  final int status;
  final String text;
  final String contentType;

  /// 宽容 JSON：非对象 / 解析失败一律返回空表（绝不抛）。
  Map<String, dynamic> get json {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {
      // 非 JSON（多半是挑战页 / 错误页）：调用方看 status / contentType。
    }
    return const <String, dynamic>{};
  }

  /// 网盘接口的业务码（0 = 成功）。
  int? get code => guestInt(json['code']);

  /// 业务成功：HTTP 200 且 code == 0。
  bool get ok => status == 200 && code == 0;

  /// 接口返回的可读错误（message 优先，其次 code）。
  String get errorText {
    final message = guestStr(json['message']);
    if (message.isNotEmpty) return message;
    final value = code;
    return value == null ? 'HTTP $status' : 'code=$value';
  }

  bool get looksLikeHtml =>
      contentType.toLowerCase().contains('text/html') ||
      text.trimLeft().startsWith('<');
}

/// 传输层：默认走 dart:io，单测可换成假实现。
typedef GuestTransport = Future<GuestResponse> Function(GuestRequest request);

/// 默认传输层：短连接 + 超时，响应体按 UTF-8 宽容解码。
Future<GuestResponse> defaultGuestTransport(GuestRequest request) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..autoUncompress = false;
  try {
    final req = await client
        .openUrl(request.method, request.uri)
        .timeout(const Duration(seconds: 12));
    for (final entry in request.headers.entries) {
      req.headers.set(entry.key, entry.value);
    }
    if (request.body != null) req.write(request.body);
    final res = await req.close().timeout(const Duration(seconds: 20));
    final text = await res
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(const Duration(seconds: 20));
    return GuestResponse(
      status: res.statusCode,
      text: text,
      contentType: res.headers.contentType?.mimeType ?? '',
    );
  } finally {
    client.close(force: true);
  }
}

/// 全局串行锁：分享会话（stoken / 目录遍历）是共享状态机，并发会互相污染。
class GuestChain {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() task) {
    final next = _tail.then((_) => task());
    _tail = next.then<void>((_) {}, onError: (Object e, StackTrace s) {});
    return next;
  }
}

/// 分享目录里的一个文件。
class GuestShareFile {
  const GuestShareFile({
    required this.fid,
    required this.token,
    required this.name,
    required this.size,
  });

  final String fid;

  /// `share_fid_token`：取直链时必须与 fid 成对出现。
  final String token;
  final String name;
  final int size;
}

/// 从整棵分享树里挑出目标文件（与账号链路同一套护栏）。
///
/// ① 有 fid 必须精确命中；② fid 未命中按集名唯一匹配；③ 都没有时仅整树唯一
/// 文件才自动选中。匹配不到返回 null —— 绝不猜 fid。
GuestShareFile? pickGuestShareFile(
  List<GuestShareFile> all, {
  String preferFid = '',
  String preferName = '',
}) {
  if (all.isEmpty) return null;
  if (preferFid.isNotEmpty) {
    for (final file in all) {
      if (file.fid == preferFid) return file;
    }
  }
  if (preferName.isNotEmpty) {
    final exact = all.where((f) => f.name == preferName).toList();
    if (exact.length == 1) return exact.first;
    final loose = all
        .where(
          (f) => f.name.contains(preferName) || preferName.contains(f.name),
        )
        .toList();
    if (loose.length == 1) return loose.first;
  }
  if (all.length == 1) return all.first;
  return null;
}

/// 用 Range 探针确认游客直链真的能下（返回 null = 可用，否则是原因）。
///
/// 只读第一个数据块就断开：CDN 忽略 Range 回 200 时，drain 会把整个大文件
/// 拖完（几个 GB），探针本身反而成了下载。
Future<String?> validateGuestMediaUrl(
  String url,
  Map<String, String> headers, {
  int expectedSize = 0,
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
    return '地址无效';
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..autoUncompress = false;
  try {
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 12));
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final response = await request.close().timeout(const Duration(seconds: 20));
    final status = response.statusCode;
    final type = response.headers.contentType?.mimeType ?? '';
    final length = response.contentLength;
    await response.take(1).drain<void>().catchError((Object _) {});
    if (status != 200 && status != 206) return 'HTTP $status';
    if (type.contains('json') || type.contains('text/html')) {
      return '返回了 $type 而不是媒体流';
    }
    if (expectedSize > 0 &&
        status == 200 &&
        length > 0 &&
        length != expectedSize) {
      return '大小不符（$length ≠ $expectedSize）';
    }
    return null;
  } catch (e) {
    return guestBriefError(e);
  } finally {
    client.close(force: true);
  }
}

/// 递归收集响应里所有 http(s) 字符串（转码预览接口的地址藏在多层结构里）。
Iterable<String> guestIterUrls(Object? node) sync* {
  if (node is Map) {
    for (final value in node.values) {
      yield* guestIterUrls(value);
    }
  } else if (node is List) {
    for (final value in node) {
      yield* guestIterUrls(value);
    }
  } else if (node is String && node.startsWith('http')) {
    yield node;
  }
}

String guestStr(Object? value) {
  if (value == null) return '';
  if (value is String) return value.trim();
  return value.toString().trim();
}

int? guestInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

Object? guestDig(Object? node, List<Object> path) {
  var current = node;
  for (final key in path) {
    if (current is Map) {
      current = current[key];
    } else if (current is List && key is int) {
      if (key < 0 || key >= current.length) return null;
      current = current[key];
    } else {
      return null;
    }
  }
  return current;
}

String guestClip(String text, int max) =>
    text.length <= max ? text : '${text.substring(0, max)}…';

String guestBriefError(Object error) {
  final text = error is StateError ? error.message : error.toString();
  return guestClip(text.replaceAll('\n', ' ').trim(), 120);
}

/// 统一失败出口。
NativeDriveLink guestFailed(String reason) => NativeDriveLink.failed(reason);
