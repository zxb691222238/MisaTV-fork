import 'dart:convert';

import '../../models/site_config.dart';
import '../../models/sync_settings.dart';
import '../webdav/dav_service.dart';
import 'profile_name_sync.dart';

/// 独立于自动同步包，只有用户主动选择时才传输订阅地址。
class SubscriptionLinks {
  SubscriptionLinks(this.dav, this.serverId, String syncPath)
    : path = '${SyncSettings.normalizeRemotePath(syncPath)}.subscriptions.json';

  final DavService dav;
  final String serverId;
  final String path;

  static bool _allowed(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !url.contains(RegExp(r'[\s\\]'));
  }

  static Map<String, String> local(Iterable<ConfigProfile> profiles) => {
    for (final p in profiles)
      if (_allowed(p.url.trim())) normalizeProfileUrlKey(p.url): p.name,
  };

  Future<Map<String, String>> read() async {
    final raw = await dav.getText(serverId, path);
    if (raw == null) return {};
    final data = jsonDecode(raw);
    if (data is! Map || data['version'] != 1 || data['links'] is! Map) {
      throw const FormatException('无法识别远端订阅列表');
    }
    final links = data['links'] as Map;
    if (links.length > kMaxProfileNameRecords) {
      throw const FormatException('远端订阅数量超过上限');
    }
    final result = <String, String>{};
    for (final entry in links.entries) {
      final url = entry.key as String;
      if (!_allowed(url) || entry.value is! String) {
        throw const FormatException('远端订阅地址或名称无效');
      }
      result[normalizeProfileUrlKey(url)] = entry.value as String;
    }
    return result;
  }

  Future<void> upload(Map<String, String> selected) async {
    if (selected.isEmpty) return;
    if (!selected.keys.every(_allowed)) throw const FormatException('订阅地址无效');
    final links = await read();
    links.addAll(selected);
    if (links.length > kMaxProfileNameRecords) {
      throw const FormatException('订阅数量超过上限');
    }
    await dav.putText(
      serverId,
      path,
      jsonEncode({'version': 1, 'links': links}),
    );
  }
}
