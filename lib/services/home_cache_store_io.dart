// 首页内容缓存的落盘实现（桌面 / 移动端）。
//
// 目录：`<applicationSupport>/home_cache/<key>.json`。
// 所有读写都吞异常：缓存只是加速手段，坏了也不能影响正常加载。

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'home_cache.dart';

Future<Directory> _homeCacheDirectory() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory(p.join(support.path, 'home_cache'));
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

/// 读缓存文本；文件不存在或读失败返回 null。
Future<String?> homeCacheRead(String key) async {
  try {
    final dir = await _homeCacheDirectory();
    final file = File(p.join(dir.path, '$key.json'));
    if (!file.existsSync()) return null;
    return await file.readAsString();
  } catch (_) {
    return null;
  }
}

/// 写缓存文本；超大文件直接放弃，写完顺手清理一次旧文件。
Future<void> homeCacheWrite(String key, String text) async {
  // 用字符数近似体积：超限的源内容异常，放不下就不缓存。
  if (text.length > kHomeCacheMaxBytes) return;
  try {
    final dir = await _homeCacheDirectory();
    final target = File(p.join(dir.path, '$key.json'));
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    if (target.existsSync()) await target.delete();
    await tmp.rename(target.path);
  } catch (_) {
    // 缓存写失败不影响正常加载
  }
  await homeCachePrune();
}

/// 清理：超龄的删掉，剩下只保留最新的 [kHomeCacheMaxEntries] 个。
Future<void> homeCachePrune() async {
  try {
    final dir = await _homeCacheDirectory();
    final files = <({String path, int modifiedMs})>[];
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      if (!entity.path.toLowerCase().endsWith('.json')) continue;
      files.add((
        path: entity.path,
        modifiedMs: entity.lastModifiedSync().millisecondsSinceEpoch,
      ));
    }
    final targets = selectHomeCachePruneTargets(
      files,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    for (final path in targets) {
      try {
        File(path).deleteSync();
      } catch (_) {
        // 单个文件删不掉不影响其它清理
      }
    }
  } catch (_) {
    // 目录不可用时静默跳过
  }
}
