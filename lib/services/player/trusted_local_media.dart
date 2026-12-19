// 时间轴本地预览只接受可信本地媒体：
// 1) 已存在的本地视频文件（file:// 或绝对路径）；
// 2) 应用当前本地中继（回环地址 + 当前端口）的 /media?path=... 地址。
// 普通网络地址、任意 http 地址、UNC 路径与不存在的文件一律拒绝。
import 'dart:io';

import 'package:path/path.dart' as p;

const Set<String> kLocalPreviewVideoExtensions = {
  'mp4',
  'mkv',
  'webm',
  'mov',
  'm4v',
  'avi',
  'ts',
  'm2ts',
  'flv',
  'wmv',
  'mpg',
  'mpeg',
  'ogv',
};

bool _isLoopbackHost(String host) {
  final h = host.toLowerCase();
  return h == '127.0.0.1' || h == 'localhost' || h == '::1' || h == '[::1]';
}

bool _hasMediaExtension(String path) {
  final ext = p.extension(path).toLowerCase();
  if (ext.isEmpty || ext == '.') return false;
  return kLocalPreviewVideoExtensions.contains(ext.substring(1));
}

/// 解析可信本地媒体路径；不可信或文件不存在时返回 null。
///
/// [relayPort] 必须是当前应用本地中继实际监听的端口；未启动（0）时拒绝
/// 任何 http(s) 形式，避免把普通网络地址误当成本地文件。
String? trustedLocalVideoPath(String raw, {required int relayPort}) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  String? path;
  // Windows 盘符会被 Uri 解析成 scheme，必须先按本地路径识别。
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(text)) {
    path = text;
  } else {
    final uri = Uri.tryParse(text);
    if (uri == null) return null;
    if (uri.scheme == 'file') {
      try {
        path = uri.toFilePath();
      } catch (_) {
        return null;
      }
    } else if (uri.scheme == 'http' || uri.scheme == 'https') {
      if (relayPort <= 0) return null;
      if (!_isLoopbackHost(uri.host)) return null;
      if (uri.port != relayPort) return null;
      if (!uri.path.endsWith('/media')) return null;
      final localPath = uri.queryParameters['path'];
      if (localPath == null || localPath.trim().isEmpty) return null;
      path = localPath;
    } else if (uri.scheme.isNotEmpty) {
      return null;
    } else {
      path = text;
    }
  }
  if (path.isEmpty) return null;
  if (path.startsWith(r'\\')) return null;
  // 只接受绝对路径，避免相对路径随手读工作目录。
  final isAbsolute =
      RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) || path.startsWith('/');
  if (!isAbsolute) return null;
  if (!_hasMediaExtension(path)) return null;
  try {
    final file = File(path);
    if (!file.existsSync()) return null;
    return file.path;
  } catch (_) {
    return null;
  }
}
