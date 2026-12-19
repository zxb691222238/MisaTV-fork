// 01C-3 真实文件持久化（仅独立进程/隔离目录测试与工具使用；不进入 Web 构建主链）。
import 'dart:convert';
import 'dart:io';

import 'member_runtime.dart';

class FileViewerKv implements ViewerDurableKv {
  FileViewerKv(this.dir, {this.fileName = 'viewer-runtime-kv.json'});

  final Directory dir;
  final String fileName;
  bool _loaded = false;
  Map<String, String> _values = {};

  File get _file => File('${dir.path}${Platform.pathSeparator}$fileName');

  void _ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    _values = _readDisk();
  }

  Map<String, String> _readDisk() {
    final out = <String, String>{};
    try {
      if (_file.existsSync()) {
        final raw = _file.readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is String) out[k.toString()] = v;
          });
        }
      }
    } catch (_) {
      // 损坏文件按空处理；真实迁移数据走 MigrationDrill 的恢复模式。
      out.clear();
    }
    return out;
  }

  void _flush(Map<String, String> values) {
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final tmp = File('${_file.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(values), flush: true);
    try {
      if (_file.existsSync()) _file.deleteSync();
    } catch (_) {}
    tmp.renameSync(_file.path);
  }

  @override
  String? read(String key) {
    _ensureLoaded();
    return _values[key];
  }

  @override
  List<String> keys() {
    _ensureLoaded();
    return _values.keys.toList();
  }

  @override
  Future<bool> write(String key, String value) async {
    _ensureLoaded();
    // 与磁盘最新快照合并后再写：两个运行实例各写独立键时不会用旧快照
    // 覆盖对方刚写入的键。
    final latest = _readDisk();
    latest[key] = value;
    _values = latest;
    try {
      _flush(latest);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> delete(String key) async {
    _ensureLoaded();
    final latest = _readDisk();
    latest.remove(key);
    _values = latest;
    try {
      _flush(latest);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> reload() async {
    _loaded = false;
    _ensureLoaded();
  }
}
