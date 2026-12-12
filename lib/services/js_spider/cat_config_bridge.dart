import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 猫源配置桥：读写猫源 bundle 自己的 `default.db.json`，与 App 的网盘凭据互通。
///
/// 对齐 FongMi/TV 的模型：配置页写入的位置与播放链路读取的位置必须**同源**。
/// 猫源 `/website` 配置页把网盘登录态写进 `<support>/nodecat/data_<id>/default.db.json`
/// 的 `<provider>.cookie`，猫源自己的播放链路读同一份；但 App 的网盘面板写的是
/// `driveAccounts`（再由 `SpiderEnv.sync` 落到 jar 系蜘蛛的文件通道）。两边互不读取，
/// 于是「猫源配的接不到 jar 源 / 软件面板配的猫源看不到」。
///
/// 这里只搬**纯 cookie 型**网盘（夸克 / UC / 百度 / 115）——它们在两边都是裸 cookie
/// 串，格式一一对应。迅雷 / 光鸭是 token 型，两边结构不同，桥接会写坏，故不处理。
class CatConfigBridge {
  CatConfigBridge._();

  /// 猫源 `default.db.json` 顶层键 → App `driveAccounts` 键。
  static const _catToApp = <String, String>{
    'quark': 'quark',
    'uc': 'uc',
    'baidu': 'baidu',
    '115': '115',
  };

  /// App `driveAccounts` 键 → 猫源 `default.db.json` 顶层键。
  static const _appToCat = <String, String>{
    'quark': 'quark',
    'uc': 'uc',
    'baidu': 'baidu',
    '115': '115',
  };

  /// App 侧可桥接的 provider 列表。
  static Iterable<String> get providers => _appToCat.keys;

  static Future<File?> _dbFile(String catId) async {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(catId)) return null;
    final support = await getApplicationSupportDirectory();
    return File(
      p.join(support.path, 'nodecat', 'data_$catId', 'default.db.json'),
    );
  }

  /// 读猫源已配置的 cookie（键为 App 的 provider 名）。
  ///
  /// 文件不存在 / 内容损坏 / 没有可用 cookie 时返回空表，调用方据此判断「没有可导入」。
  static Future<Map<String, String>> readCookies(String catId) async {
    final file = await _dbFile(catId);
    if (file == null || !file.existsSync()) return const {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const {};
      final out = <String, String>{};
      _catToApp.forEach((catKey, appKey) {
        final entry = decoded[catKey];
        String cookie = '';
        if (entry is Map) {
          cookie = (entry['cookie'] ?? '').toString();
        } else if (entry is String) {
          cookie = entry;
        }
        final trimmed = cookie.trim();
        if (trimmed.isNotEmpty) out[appKey] = trimmed;
      });
      return out;
    } catch (_) {
      return const {};
    }
  }

  /// 把 App 的 cookie 写进猫源 `default.db.json`，保留其余字段（`qr` 会话等）。
  ///
  /// [cookies] 键为 App 的 provider 名；值为空表示「解绑」，会清掉对应 cookie 键
  /// （对象里还有其它字段时保留对象，只删 cookie）。返回是否真的改动了文件。
  static Future<bool> writeCookies(
    String catId,
    Map<String, String> cookies,
  ) async {
    final file = await _dbFile(catId);
    if (file == null) return false;
    try {
      final root = <String, dynamic>{};
      if (file.existsSync()) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) root.addAll(Map<String, dynamic>.from(decoded));
        } catch (_) {
          // 损坏就按空表重建：只写我们负责的 provider 键，其余字段会丢，
          // 但总比让猫源读到一个半截 JSON 直接崩要好。
        }
      }
      var changed = false;
      _appToCat.forEach((appKey, catKey) {
        final cookie = (cookies[appKey] ?? '').trim();
        final existing = root[catKey];
        final obj = existing is Map
            ? Map<String, dynamic>.from(existing)
            : <String, dynamic>{};
        final current = (obj['cookie'] ?? '').toString();
        if (current == cookie) return;
        if (cookie.isEmpty) {
          obj.remove('cookie');
        } else {
          obj['cookie'] = cookie;
        }
        changed = true;
        if (obj.isEmpty) {
          root.remove(catKey);
        } else {
          root[catKey] = obj;
        }
      });
      if (!changed) return false;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(root), flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
