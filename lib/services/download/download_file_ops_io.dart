/// 下载模块的本地文件操作（IO 实现；Web 走 download_file_ops_web.dart）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 单个路径的文件系统信息（用于删除前的归属/越界/链接检查）。
class DownloadFsInfo {
  const DownloadFsInfo({
    required this.path,
    required this.exists,
    required this.isDirectory,
    required this.isLink,
    required this.realPath,
    required this.size,
    this.modifiedMs = 0,
  });

  final String path;
  final bool exists;
  final bool isDirectory;

  /// 本身是符号链接或目录联接（或解析后真实路径与规范路径不一致）。
  final bool isLink;

  /// 解析链接后的真实路径；路径不存在时为空。
  final String realPath;
  final int size;

  /// 文件修改时间（毫秒）；用于确认文件未被替换。
  final int modifiedMs;
}

Future<DownloadFsInfo> inspectDownloadPath(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    return const DownloadFsInfo(
      path: '',
      exists: false,
      isDirectory: false,
      isLink: false,
      realPath: '',
      size: 0,
    );
  }
  final normalized = p.normalize(p.absolute(trimmed));
  try {
    final type = await FileSystemEntity.type(normalized, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return DownloadFsInfo(
        path: normalized,
        exists: false,
        isDirectory: false,
        isLink: false,
        realPath: '',
        size: 0,
      );
    }
    final isLink = type == FileSystemEntityType.link;
    var realPath = normalized;
    try {
      realPath = await File(normalized).resolveSymbolicLinks();
    } catch (_) {
      try {
        realPath = await Directory(normalized).resolveSymbolicLinks();
      } catch (_) {
        realPath = normalized;
      }
    }
    final stat = await FileStat.stat(normalized);
    final isDir = type == FileSystemEntityType.directory;
    return DownloadFsInfo(
      path: normalized,
      exists: true,
      isDirectory: isDir,
      // 目录联接在 Windows 上可能表现为普通目录，但解析后的真实路径会不同。
      isLink: isLink || !_samePath(normalized, realPath),
      realPath: realPath,
      size: isDir ? 0 : stat.size,
      modifiedMs: stat.modified.millisecondsSinceEpoch,
    );
  } catch (_) {
    return DownloadFsInfo(
      path: normalized,
      exists: false,
      isDirectory: false,
      isLink: false,
      realPath: '',
      size: 0,
    );
  }
}

bool _samePath(String a, String b) {
  final na = p.normalize(p.absolute(a));
  final nb = p.normalize(p.absolute(b));
  if (Platform.isWindows) {
    return na.toLowerCase() == nb.toLowerCase();
  }
  return na == nb;
}

Future<bool> downloadFileExists(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return false;
  try {
    return await File(trimmed).exists();
  } catch (_) {
    return false;
  }
}

Future<int> downloadFileLength(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return 0;
  try {
    final file = File(trimmed);
    if (!await file.exists()) return 0;
    return await file.length();
  } catch (_) {
    return 0;
  }
}

Future<String> sha256OfFile(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

/// 删除普通文件（不跟随链接删除目标；只删链接本身或文件本身）。
Future<bool> deleteFileIfExists(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return false;
  try {
    final type = await FileSystemEntity.type(trimmed, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (type == FileSystemEntityType.directory) return false;
    if (type == FileSystemEntityType.link) {
      await Link(trimmed).delete();
      return true;
    }
    await File(trimmed).delete();
    return true;
  } catch (_) {
    return false;
  }
}

/// 原子重命名（同目录内先删旧目标再改名）。
Future<bool> renameFileAtomically(String from, String to) async {
  try {
    final target = File(to);
    if (await target.exists()) {
      await target.delete();
    }
    await File(from).rename(to);
    return true;
  } catch (_) {
    return false;
  }
}

/// 复制文件（用于缓存转离线时保留原条目直到校验通过）。
Future<bool> copyFileVerified(String from, String to) async {
  IOSink? sink;
  try {
    final source = File(from);
    if (!await source.exists()) return false;
    final target = File(to);
    await target.parent.create(recursive: true);
    sink = target.openWrite();
    await sink.addStream(source.openRead());
    await sink.flush();
    await sink.close();
    sink = null;
    return true;
  } catch (_) {
    try {
      await sink?.close();
    } catch (_) {}
    return false;
  }
}

/// 默认不猜测剩余空间（返回 null = 未知）；宿主可注入真实查询。
Future<int?> freeDiskBytes(String dir) async => null;

/// 读取文件字节（测试与校验辅助）。
Future<Uint8List> readDownloadBytes(String path) async {
  return File(path).readAsBytes();
}

/// 读取 UTF-8 文本（保护路径清单等小文件）；失败返回空串。
Future<String> readDownloadText(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return '';
    return await file.readAsString();
  } catch (_) {
    return '';
  }
}

/// 原子写入 UTF-8 文本（先写 `.tmp` 再改名）；失败返回 false。
Future<bool> writeDownloadText(String path, String content) async {
  try {
    final target = File(path);
    final parent = target.parent;
    if (!await parent.exists()) await parent.create(recursive: true);
    final tmp = File('$path.tmp');
    await tmp.writeAsString(content, flush: true);
    if (await target.exists()) {
      try {
        await target.delete();
      } catch (_) {}
    }
    await tmp.rename(path);
    return true;
  } catch (_) {
    return false;
  }
}
