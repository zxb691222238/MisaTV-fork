// 订阅「链接 → 自定义名称」的跨端同步映射：只同步名字，不同步订阅内容。
//
// 另一端没有这条链接对应的订阅时**不会自动导入**（订阅正文、jar、凭据都不适合
// 跨端搬运），所以这里只有「按链接匹配 + 改名」这一层。冲突用 last-write-wins：
// 比较 `ConfigProfile.nameUpdatedAt`（用户显式命名的时间），与收藏 / 片头片尾
// 同一套口径。自动生成的名字（URL host、多仓条目名）没有时间戳，不参与同步。
import '../../core/net/url_utils.dart';
import '../../models/site_config.dart';

/// 远端同步包里允许携带的映射条数上限（防御被塞爆）。
const int kMaxProfileNameRecords = 500;

/// 一条「订阅链接 → 自定义名称」映射。
class ProfileNameRecord {
  const ProfileNameRecord({
    required this.url,
    required this.name,
    required this.updatedAt,
  });

  /// 归一化后的订阅地址（见 [normalizeProfileUrlKey]）。
  final String url;

  /// 用户自定义名称。
  final String name;

  /// 名称修改时间（毫秒时间戳）。
  final int updatedAt;

  Map<String, dynamic> toJson() => {
    'url': url,
    'name': name,
    'updatedAt': updatedAt,
  };

  factory ProfileNameRecord.fromJson(Map<String, dynamic> json) =>
      ProfileNameRecord(
        url: (json['url'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        updatedAt: _intOf(json['updatedAt']) ?? 0,
      );
}

/// 归一化订阅地址，作为映射键。
///
/// 规则刻意保守（宁可不匹配，也不要错配）：
/// - 中文 / Unicode 域名先转 punycode，与实际请求一致；
/// - scheme 与 host 转小写，去掉默认端口（`http:80` / `https:443`）与 fragment；
/// - **原样保留** userinfo、path（含大小写与百分号编码）、query（token 有意义）；
/// - 解析不出 `scheme://authority` 时返回 trim 后的原文，不猜；
/// - 不去尾部 `/`、不排序 query、**不**把 http 与 https 视为同一地址（协议不同
///   内容可能不同），也**不**用 `baseUrl`（那是镜像 / 重定向后的实际地址，跨端
///   不稳定）。
String normalizeProfileUrlKey(String raw) {
  final text = normalizeHostUrl(raw.trim());
  if (text.isEmpty) return '';
  final match = RegExp(
    r'^([A-Za-z][A-Za-z0-9+.\-]*://)([^/?#]*)([^#]*)(?:#.*)?$',
  ).firstMatch(text);
  if (match == null) return text;
  final scheme = match.group(1)!.toLowerCase();
  final authority = match.group(2)!;
  final rest = match.group(3)!;
  var userInfo = '';
  var hostPort = authority;
  final at = authority.lastIndexOf('@');
  if (at >= 0) {
    userInfo = authority.substring(0, at + 1);
    hostPort = authority.substring(at + 1);
  }
  if (hostPort.isEmpty) return text;

  var host = hostPort;
  var port = '';
  // IPv6 字面量（`[::1]:8080`）不做拆分，整体小写即可。
  if (!hostPort.startsWith('[')) {
    final colon = hostPort.lastIndexOf(':');
    if (colon >= 0 && int.tryParse(hostPort.substring(colon + 1)) != null) {
      host = hostPort.substring(0, colon);
      port = hostPort.substring(colon);
    }
  }
  host = host.toLowerCase();
  final schemeName = scheme.substring(0, scheme.length - 3);
  if ((schemeName == 'http' && port == ':80') ||
      (schemeName == 'https' && port == ':443')) {
    port = '';
  }
  return '$scheme$userInfo$host$port$rest';
}

/// 从本机档案派生要推送的映射。
///
/// 只收「有链接 + 用户显式命名过（`nameUpdatedAt != null`）+ 名称非空」的档案；
/// 本地导入的档案与自动生成的名字一律不推。同一个归一化地址出现多次时取时间新的。
Map<String, ProfileNameRecord> profileNameRecordsOf(
  Iterable<ConfigProfile> profiles,
) {
  final out = <String, ProfileNameRecord>{};
  for (final profile in profiles) {
    final url = profile.url.trim();
    final updatedAt = profile.nameUpdatedAt;
    if (url.isEmpty || updatedAt == null) continue;
    final name = profile.name.trim();
    if (name.isEmpty) continue;
    final key = normalizeProfileUrlKey(url);
    if (key.isEmpty) continue;
    final current = out[key];
    if (current == null || updatedAt > current.updatedAt) {
      out[key] = ProfileNameRecord(url: key, name: name, updatedAt: updatedAt);
    }
  }
  return out;
}

/// 把远端映射按 last-write-wins 套到本机档案上，**不创建任何新档案**。
///
/// - 未匹配到的远端条目直接丢弃（不导入、不落盘）；之后本机导入同链接订阅时，
///   下一次同步会自动采用名字。
/// - 采纳时同时写入 `nameUpdatedAt = record.updatedAt`，保证局域网「推回再 apply
///   一次」幂等、两端收敛。
/// - `renamed` 是名字真的变了的条数（用于上屏）；`touched` 含「仅时间戳被采纳」
///   的条数（用于决定是否落盘）。
({List<ConfigProfile> items, int renamed, int touched}) applyProfileNames(
  List<ConfigProfile> local,
  Map<String, ProfileNameRecord> incoming,
) {
  var renamed = 0;
  var touched = 0;
  final items = <ConfigProfile>[];
  for (final profile in local) {
    final url = profile.url.trim();
    final key = url.isEmpty ? '' : normalizeProfileUrlKey(url);
    final record = key.isEmpty ? null : incoming[key];
    if (record == null) {
      items.add(profile);
      continue;
    }
    if (record.updatedAt <= (profile.nameUpdatedAt ?? 0)) {
      items.add(profile);
      continue;
    }
    final next = profile.copyWith(
      name: record.name,
      nameUpdatedAt: record.updatedAt,
    );
    if (next.name != profile.name) renamed++;
    if (next.name != profile.name ||
        next.nameUpdatedAt != profile.nameUpdatedAt) {
      touched++;
    }
    items.add(next);
  }
  return (items: items, renamed: renamed, touched: touched);
}

int? _intOf(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
