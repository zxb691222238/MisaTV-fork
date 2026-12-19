// 05C 真实目录扫描源：根状态探测、部分失败、NFO/字幕/海报与链接边界。
// ignore_for_file: prefer_initializing_formals
//
// 关键约定：
// - probe 在列出文件前区分“可读”“目录不存在”“权限被撤销”“未授权”；
// - 不跟随符号链接/目录联接，所有结果必须位于选定根目录内；
// - 某个子目录读取失败不会吞掉其他目录；扫描结束时以
//   MediaScanSourceException(partialFailure) 告知索引器“保留上一索引”；
// - 只读取 NFO/字幕/海报路径，不修改任何原片或附件。

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'media_library_index.dart';

class LocalDirectoryScanSource implements MediaScanSource {
  LocalDirectoryScanSource(
    this.rootPath, {
    String? rootKey,
    bool Function()? authorized,
  }) : _rootKey = rootKey,
       _authorized = authorized;

  @override
  final String rootPath;

  final String? _rootKey;
  final bool Function()? _authorized;

  static const Set<String> _videoExt = {
    '.mp4',
    '.mkv',
    '.avi',
    '.mov',
    '.webm',
    '.flv',
    '.ts',
    '.m2ts',
    '.m4v',
    '.wmv',
    '.rmvb',
    '.mpg',
    '.mpeg',
  };

  static const Set<String> _skipDirNames = {
    '@eadir',
    '#recycle',
    r'$recycle.bin',
    'system volume information',
    '.trash',
    '.trashes',
    '.git',
    '.svn',
  };

  @override
  String get rootKey {
    final override = _rootKey;
    if (override != null && override.trim().isNotEmpty) return override.trim();
    final normalized = p.normalize(p.absolute(rootPath));
    final stable = Platform.isWindows || Platform.isMacOS
        ? normalized.toLowerCase()
        : normalized;
    return 'dir:${_stable(stable)}';
  }

  @override
  String get rootLabel {
    final base = p.basename(p.normalize(p.absolute(rootPath)));
    return base.isEmpty ? '磁盘根目录' : base;
  }

  @override
  Future<MediaRootProbe> probe() async {
    if (!(_authorized?.call() ?? true)) {
      return const MediaRootProbe(MediaRootState.notAuthorized, '当前档案无权访问该目录');
    }
    final root = Directory(rootPath);
    if (!await root.exists()) {
      return const MediaRootProbe(MediaRootState.unreachable, '目录不存在或硬盘已离线');
    }
    try {
      // 真正打开一次目录流，才能区分“空目录”和“没有读取权限”。
      await root.list(followLinks: false).take(1).toList();
      return const MediaRootProbe.ok();
    } on FileSystemException catch (error) {
      return MediaRootProbe(_stateOf(error), _describe(error));
    } catch (_) {
      return const MediaRootProbe(MediaRootState.unreachable, '目录暂时不可读');
    }
  }

  @override
  Stream<MediaFileCandidate> list() async* {
    final root = Directory(rootPath);
    if (!await root.exists()) {
      throw const MediaScanSourceException(
        MediaRootState.unreachable,
        '目录不存在或硬盘已离线',
      );
    }
    final pending = <Directory>[root];
    String partialMessage = '';
    while (pending.isNotEmpty) {
      final dir = pending.removeLast();
      List<FileSystemEntity> entities;
      try {
        entities = await dir.list(followLinks: false).toList();
      } on FileSystemException catch (error) {
        final state = _stateOf(error);
        if (state == MediaRootState.permissionRevoked &&
            dir.path == root.path) {
          throw MediaScanSourceException(state, _describe(error));
        }
        if (partialMessage.isEmpty) {
          partialMessage = '${p.basename(dir.path)}：${_describe(error)}';
        }
        continue;
      } catch (error) {
        if (partialMessage.isEmpty) partialMessage = '$error';
        continue;
      }
      for (final entity in entities) {
        if (entity is Link) continue;
        if (entity is Directory) {
          final name = p.basename(entity.path).toLowerCase();
          if (_skipDirNames.contains(name)) continue;
          if (!_isInsideRoot(root.path, entity.path)) continue;
          pending.add(entity);
          continue;
        }
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final ext = p.extension(name).toLowerCase();
        if (!_videoExt.contains(ext)) continue;
        if (!_isInsideRoot(root.path, entity.path)) continue;
        final relative = p.relative(entity.path, from: root.path);
        if (relative.startsWith('..') || p.isAbsolute(relative)) continue;
        try {
          final stat = await entity.stat();
          final base = p.withoutExtension(entity.path);
          final nfo = _readNfo('$base.nfo');
          yield MediaFileCandidate(
            rootKey: rootKey,
            relativePath: relative.replaceAll('\\', '/'),
            name: name,
            size: stat.size,
            modifiedMs: stat.modified.millisecondsSinceEpoch,
            subtitlePath:
                _firstExisting([
                  '$base.srt',
                  '$base.vtt',
                  '$base.ass',
                  '$base.ssa',
                ]) ??
                '',
            nfoPath: nfo.path,
            posterPath:
                _firstExisting([
                  '$base.jpg',
                  '$base.png',
                  '$base.webp',
                  p.join(p.dirname(entity.path), 'poster.jpg'),
                  p.join(p.dirname(entity.path), 'folder.jpg'),
                ]) ??
                '',
            nfoTitle: nfo.title,
            nfoYear: nfo.year,
            nfoSeason: nfo.season,
            nfoEpisode: nfo.episode,
          );
        } catch (_) {
          // 单个文件 stat/读取失败不影响其余文件；至少记录为部分失败。
          if (partialMessage.isEmpty) partialMessage = '有文件无法读取：$name';
        }
      }
    }
    if (partialMessage.isNotEmpty) {
      throw MediaScanSourceException(
        MediaRootState.partialFailure,
        '部分目录/文件读取失败：$partialMessage',
      );
    }
  }

  static bool _isInsideRoot(String root, String path) {
    final normalizedRoot = p.normalize(p.absolute(root));
    final normalizedPath = p.normalize(p.absolute(path));
    if (Platform.isWindows || Platform.isMacOS) {
      return normalizedPath.toLowerCase().startsWith(
        '${normalizedRoot.toLowerCase()}${p.separator}',
      );
    }
    return p.isWithin(normalizedRoot, normalizedPath);
  }

  static MediaRootState _stateOf(FileSystemException error) {
    final code = error.osError?.errorCode;
    final message = '${error.message} ${error.osError?.message ?? ''}'
        .toLowerCase();
    if (code == 5 ||
        code == 13 ||
        message.contains('denied') ||
        message.contains('permission') ||
        message.contains('权限')) {
      return MediaRootState.permissionRevoked;
    }
    return MediaRootState.unreachable;
  }

  static String _describe(FileSystemException error) {
    final code = error.osError?.errorCode;
    // 只保留系统错误描述，不把异常里的绝对路径带到界面、报告或日志。
    final message = error.osError?.message ?? '目录不可读';
    return code == null ? message : '$message（$code）';
  }

  static String? _firstExisting(List<String> paths) {
    for (final path in paths) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  static _NfoInfo _readNfo(String path) {
    final file = File(path);
    if (!file.existsSync()) return const _NfoInfo();
    try {
      if (file.lengthSync() > 256 * 1024) return _NfoInfo(path: path);
      final text = file.readAsStringSync();
      String tag(String name) {
        final match = RegExp(
          '<$name[^>]*>([^<]*)</$name>',
          caseSensitive: false,
        ).firstMatch(text);
        return match?.group(1)?.trim() ?? '';
      }

      return _NfoInfo(
        path: path,
        title: tag('title'),
        year: int.tryParse(tag('year')) ?? 0,
        season: int.tryParse(tag('season')) ?? 0,
        episode: int.tryParse(tag('episode')) ?? 0,
      );
    } catch (_) {
      return _NfoInfo(path: path);
    }
  }

  static String _stable(String value) {
    var hash = 0x811c9dc5;
    for (final code in value.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

class _NfoInfo {
  const _NfoInfo({
    this.path = '',
    this.title = '',
    this.year = 0,
    this.season = 0,
    this.episode = 0,
  });

  final String path;
  final String title;
  final int year;
  final int season;
  final int episode;
}
