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
  ///
  /// **实测官方服务器会把文件名截断到 250 个字符**（`MAX_FILENAME_LENGTH`），
  /// 所以这条通道只适合短地址；现在的分发走聊天分片（见
  /// [buildPartyMediaCommands]），这里保留只为兼容旧版本房主。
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

  /// 不带前缀的 base64url 载荷（走聊天分片通道时用）。
  String? encodePayload() {
    if (url.trim().isEmpty) return null;
    // base64url 去掉填充，省 2 个字符且仍可安全传输。
    return base64Url
        .encode(utf8.encode(jsonEncode(toJson())))
        .replaceAll('=', '');
  }

  /// 解出 [encodePayload] 的载荷；不是合法载荷返回 null。
  static PartyMedia? decodePayload(String payload) {
    if (payload.isEmpty) return null;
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

  /// 编码为可以放进 Set.file.name 的字符串；超长返回 null。
  String? encode() {
    final payload = encodePayload();
    if (payload == null) return null;
    final encoded = '$prefix$payload';
    if (encoded.length > maxEncodedLength) return null;
    return encoded;
  }

  /// 从 Set.file.name 里解出来；不是我们的载荷或解析失败返回 null。
  static PartyMedia? decode(String name) {
    if (!name.startsWith(prefix)) return null;
    return decodePayload(name.substring(prefix.length));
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

/// 单条聊天消息的长度上限。
///
/// **实测官方服务器会把聊天消息截断到 150 个字符**（`MAX_CHAT_MESSAGE_LENGTH`），
/// 所以地址必须切片发送，每条都不得超过这个长度。
const int kPartyChatMessageLimit = 150;

/// 分片控制消息在聊天里的前缀（完整消息形如 `@misa:m:1/4:<分片>`）。
const String kPartyMediaChunkCommand = 'm:';

/// 载荷总长度上限：超过就不再自动分发（避免刷屏，也让 UI 提示手动发送）。
const int kPartyMediaPayloadLimit = 8000;

/// 一片地址分片。
class PartyMediaChunk {
  const PartyMediaChunk(this.index, this.total, this.data);

  /// 从 1 开始的序号。
  final int index;

  /// 总片数。
  final int total;

  final String data;
}

/// 把播放地址切成控制消息（不含 `@misa:` 前缀，由服务层补上）。
///
/// 为什么不走 `Set.file.name`：官方服务器会把文件名截断到 250 个字符，
/// 稍长的直链就被截成半截，观众端解不出来 —— 表现就是「房主播放后观众
/// 一直进不了播放状态」。聊天通道单条上限 150，但可以分片，没有这个问题。
List<String> buildPartyMediaCommands(
  PartyMedia media, {
  int maxMessageLength = kPartyChatMessageLimit,
}) {
  final payload = media.encodePayload();
  if (payload == null || payload.length > kPartyMediaPayloadLimit) {
    return const [];
  }
  // 完整消息 = '@misa:' + 'm:' + 序号 + '/' + 总数 + ':' + 分片。
  const chatPrefix = '@misa:';
  const commandPrefix = kPartyMediaChunkCommand;
  var digits = 1;
  var chunkSize = 0;
  var total = 0;
  for (var round = 0; round < 4; round++) {
    chunkSize =
        maxMessageLength -
        chatPrefix.length -
        commandPrefix.length -
        digits * 2 -
        2; // '/' 与 ':'
    if (chunkSize <= 0) return const [];
    total = (payload.length + chunkSize - 1) ~/ chunkSize;
    final nextDigits = '$total'.length;
    if (nextDigits == digits) break;
    digits = nextDigits;
  }
  return [
    for (var i = 0; i < total; i++)
      () {
        final start = i * chunkSize;
        final end = start + chunkSize > payload.length
            ? payload.length
            : start + chunkSize;
        return '$commandPrefix${i + 1}/$total:${payload.substring(start, end)}';
      }(),
  ];
}

/// 解析一条控制消息；不是地址分片时返回 null。
PartyMediaChunk? parsePartyMediaCommand(String command) {
  if (!command.startsWith(kPartyMediaChunkCommand)) return null;
  final rest = command.substring(kPartyMediaChunkCommand.length);
  final sep = rest.indexOf(':');
  if (sep <= 0) return null;
  final head = rest.substring(0, sep);
  final slash = head.indexOf('/');
  if (slash <= 0) return null;
  final index = int.tryParse(head.substring(0, slash));
  final total = int.tryParse(head.substring(slash + 1));
  if (index == null || total == null) return null;
  if (index < 1 || total < 1 || index > total) return null;
  final data = rest.substring(sep + 1);
  if (data.isEmpty) return null;
  return PartyMediaChunk(index, total, data);
}

/// 分片重组：收齐后解出 [PartyMedia]。
class PartyMediaAssembler {
  int _total = 0;
  final Map<int, String> _chunks = <int, String>{};

  /// 收下一片；收齐时返回 true。
  bool add(PartyMediaChunk chunk) {
    if (chunk.total < 1 || chunk.index < 1 || chunk.index > chunk.total) {
      return false;
    }
    // 新一轮广播（总数变了，或从第 1 片重新开始）：丢掉上一轮残留。
    if (chunk.total != _total || (chunk.index == 1 && _chunks.isNotEmpty)) {
      _total = chunk.total;
      _chunks.clear();
    }
    _chunks[chunk.index] = chunk.data;
    return _chunks.length == _total;
  }

  /// 取出重组结果并清空；没收齐或解不出来返回 null。
  PartyMedia? take() {
    if (_total == 0 || _chunks.length != _total) return null;
    final buffer = StringBuffer();
    for (var i = 1; i <= _total; i++) {
      buffer.write(_chunks[i] ?? '');
    }
    reset();
    return PartyMedia.decodePayload(buffer.toString());
  }

  void reset() {
    _total = 0;
    _chunks.clear();
  }
}
