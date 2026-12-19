// 本机实现：播放前确认文件仍在原目录内，拒绝越界路径。
import 'dart:io';

import 'package:path/path.dart' as p;

bool localMediaFileReadable(String path) {
  if (path.trim().isEmpty) return false;
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

bool localMediaPathWithin(String root, String path) {
  if (root.trim().isEmpty || path.trim().isEmpty) return false;
  try {
    final normalizedRoot = p.normalize(p.absolute(root));
    final normalizedPath = p.normalize(p.absolute(path));
    if (normalizedRoot == normalizedPath) return true;
    if (Platform.isWindows || Platform.isMacOS) {
      return normalizedPath.toLowerCase().startsWith(
        '${normalizedRoot.toLowerCase()}${p.separator}',
      );
    }
    return p.isWithin(normalizedRoot, normalizedPath);
  } catch (_) {
    return false;
  }
}

String localMediaRootKey(String path) {
  const rootKeyOverride = '';
  if (rootKeyOverride.isNotEmpty) return rootKeyOverride;
  final normalized = p.normalize(p.absolute(path));
  final stable = Platform.isWindows || Platform.isMacOS
      ? normalized.toLowerCase()
      : normalized;
  var hash = 0x811c9dc5;
  for (final unit in stable.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return 'dir:${hash.toRadixString(16).padLeft(8, '0')}';
}

String localMediaRootLabel(String path) {
  try {
    final base = p.basename(p.normalize(p.absolute(path)));
    return base.isEmpty ? '磁盘根目录' : base;
  } catch (_) {
    return '本地目录';
  }
}
