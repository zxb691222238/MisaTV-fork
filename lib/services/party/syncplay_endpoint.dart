/// Syncplay 公共服务器端点。
///
/// 一起看不再走局域网自建协议，改为接入 Syncplay 协议
/// （https://syncplay.pl/about/protocol/）：房主与观众连同一个公共服务器、
/// 进同一个房间，就能跨网同步播放进度。
///
/// 为什么不自建服务器：
///   · 作者不承担服务器成本与可用性责任；
///   · 用户不需要任何穿透配置，也不用装额外软件；
///   · 代价是依赖社区免费服务器的可用性（没有 SLA）。
///
/// 为什么不做「房主把直链发过去」：网盘直链绑定房主的登录会话与 Cookie，
/// 观众端没有中继补头能力，传过去也播不了。UI 上必须如实告知。
library;

/// 新建与重置设置时选用的官方端点。
const String defaultSyncPlayEndpoint = 'syncplay.pl:8996';

/// 必须走 STARTTLS 的官方公共端点。
const Set<String> officialSyncPlayEndpoints = {
  'syncplay.pl:8995',
  defaultSyncPlayEndpoint,
  'syncplay.pl:8997',
  'syncplay.pl:8998',
  'syncplay.pl:8999',
};

class SyncPlayEndpoint {
  const SyncPlayEndpoint({required this.host, required this.port});

  final String host;
  final int port;

  /// 是否为官方端点：只有官方端点强制 STARTTLS，自建服务器由用户自行决定。
  bool get isOfficial => officialSyncPlayEndpoints.contains('$host:$port');

  String get label => '$host:$port';
}

/// 解析 `host:port`（支持 `[::1]:8996` 形式的 IPv6）。非法输入返回 null。
SyncPlayEndpoint? parseSyncPlayEndpoint(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;

  String host;
  String portText;
  if (text.startsWith('[')) {
    final close = text.indexOf(']');
    if (close == -1) return null;
    host = text.substring(0, close + 1);
    final rest = text.substring(close + 1);
    if (!rest.startsWith(':')) return null;
    portText = rest.substring(1);
  } else {
    final colon = text.lastIndexOf(':');
    if (colon == -1) return null;
    host = text.substring(0, colon);
    portText = text.substring(colon + 1);
  }

  host = host.trim();
  portText = portText.trim();
  if (host.isEmpty || portText.isEmpty) return null;
  final port = int.tryParse(portText);
  if (port == null || port <= 0 || port > 65535) return null;
  return SyncPlayEndpoint(host: host, port: port);
}
