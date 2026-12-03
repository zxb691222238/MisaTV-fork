import 'dart:convert';

/// 一起看里随房间分发的「本集可播地址」。
///
/// 为什么需要它：房间只同步进度时，没有任何订阅的观众没法跟房主看同一部片，
/// 功能等于废掉。房主已经取到了可播地址，把它一起发出去，观众就能直接播。
///
/// 传输通道：Syncplay 协议**没有 URL 字段**（Chat 有长度上限，State/Set 都
/// 没有承载任意数据的空间）。唯一会被服务器原样转发给房间所有人的自由字符串
/// 是 Set.file.name，所以把它编码进去。这不是协议的本意，是有意借道：
///   · 长度不可控 —— 超过 [maxEncodedLength] 就放弃自动分发，改走手动粘贴；
///   · 观众端的 Syncplay 客户端会看到一串乱码文件名，可接受（我们两端都自己控制）。
///
/// 能播与不能播（这是产品事实，UI 必须如实说）：
///   · 公开直链 / 部分需 Referer 的源：**能**，观众直连源站 CDN；
///   · 网盘（夸克 / UC / 百度 / 115）：**不能**，直链绑定房主登录态，
///     且这类地址通常几十分钟就失效，传过去也拉不到。
class PartyMedia {
  const PartyMedia({
    required this.url,
    this.headers = const {},
    this.title = '',
    this.episodeName = '',
    this.flag = '',
    this.positionMs = 0,
  });

  /// 房主已经取到手、可被第三方直接请求的播放地址。
  ///
  /// **必须是原始直链**，不能是本机中继地址（127.0.0.1:9978/play?...）：
  /// 那个地址只在房主机器上有效。取链时用 preparePlay 但不 forceRelay。
  final String url;

  /// 播放所需的请求头（Referer / UA 一类）。**绝不包含 Cookie**：
  /// 网盘凭据属于房主账号，发给陌生人等于泄露登录态。
  final Map<String, String> headers;

  final String title;
  final String episodeName;
  final String flag;

  /// 房主发出去时的进度，观众起播直接对齐。
  final int positionMs;

  /// 编码后的前缀，用来与真正的文件名区分。
  static const String prefix = 'MISAURL1:';

  /// Set.file.name 能塞的实用上限。协议没有明确规定，服务端可能拒绝过长的
  /// 字段，留足余量；超了就回落手动粘贴而不是赌。
  static const int maxEncodedLength = 900;

  Map<String, dynamic> toJson() => {
    'u': url,
    if (headers.isNotEmpty) 'h': headers,
    if (title.isNotEmpty) 't': title,
    if (episodeName.isNotEmpty) 'e': episodeName,
    if (flag.isNotEmpty) 'f': flag,
    if (positionMs > 0) 'p': positionMs,
  };

  factory PartyMedia.fromJson(Map<String, dynamic> json) {
    final rawHeaders = json['h'];
    return PartyMedia(
      url: (json['u'] ?? '').toString(),
      headers: rawHeaders is Map
          ? {
              for (final entry in rawHeaders.entries)
                entry.key.toString(): entry.value.toString(),
            }
          : const {},
      title: (json['t'] ?? '').toString(),
      episodeName: (json['e'] ?? '').toString(),
      flag: (json['f'] ?? '').toString(),
      positionMs: (json['p'] as num?)?.toInt() ?? 0,
    );
  }

  /// 编码为可以放进 Set.file.name 的字符串；超长返回 null。
  String? encode() {
    if (url.trim().isEmpty) return null;
    // base64url 去掉填充，省 2 个字符且仍可安全传输。
    final payload = base64Url
        .encode(utf8.encode(jsonEncode(toJson())))
        .replaceAll('=', '');
    final encoded = '$prefix$payload';
    if (encoded.length > maxEncodedLength) return null;
    return encoded;
  }

  /// 从 Set.file.name 里解出来；不是我们的载荷或解析失败返回 null。
  static PartyMedia? decode(String name) {
    if (!name.startsWith(prefix)) return null;
    final payload = name.substring(prefix.length);
    try {
      // 还原 base64 填充：长度对 4 取模补 '='。
      final padded = payload.padRight((payload.length + 3) ~/ 4 * 4, '=');
      final json = jsonDecode(utf8.decode(base64Url.decode(padded)));
      if (json is! Map) return null;
      final media = PartyMedia.fromJson(Map<String, dynamic>.from(json));
      return media.url.trim().isEmpty ? null : media;
    } catch (_) {
      return null;
    }
  }

  /// 去掉 Cookie 一类不该外发的头。
  ///
  /// 现有流转（FlowPayload）只在局域网内传，这里是发到公网房间，
  /// 必须更严：宁可观众播不了，也不能把房主的登录凭据发出去。
  static Map<String, String> sanitizeHeaders(Map<String, String> raw) {
    const blocked = {
      'cookie',
      'authorization',
      'proxy-authorization',
      'set-cookie',
    };
    return {
      for (final entry in raw.entries)
        if (!blocked.contains(entry.key.toLowerCase())) entry.key: entry.value,
    };
  }
}
