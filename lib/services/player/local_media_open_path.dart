// 本地媒体打开路径：file URI / Windows 盘符路径统一还原成真实文件路径。
//
// fvp 的 Windows 实现只在 DataSourceType.file 时解码百分号编码；直接以
// networkUrl 打开 `file:///...%E4%B8%AD...` 会把编码串交给内核，中文字符
// 路径报 `invalid or unsupported media`。这里在构造控制器前区分本地文件。
import 'dart:io';

String? localMediaFilePath(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text);
  if (uri != null && uri.scheme == 'file') {
    try {
      return uri.toFilePath(windows: Platform.isWindows);
    } catch (_) {
      // 兼容手工拼接的 file:// 路径：去掉 scheme，还原盘符前缀并解码。
      var path = text.substring('file://'.length);
      if (path.startsWith('/') && RegExp(r'^/[A-Za-z]:').hasMatch(path)) {
        path = path.substring(1);
      }
      try {
        return Uri.decodeFull(path);
      } catch (_) {
        return null;
      }
    }
  }
  if (Platform.isWindows && RegExp(r'^[A-Za-z]:[\\/]').hasMatch(text)) {
    return text;
  }
  if (!text.contains('://') &&
      (text.startsWith('/') || text.startsWith(r'\\'))) {
    return text;
  }
  return null;
}
