// Web：浏览器无法直接扫描本机目录，全部按“未授权”处理。
// ignore_for_file: prefer_initializing_formals
import 'media_library_index.dart';

class LocalDirectoryScanSource implements MediaScanSource {
  LocalDirectoryScanSource(
    this.rootPath, {
    String? rootKey,
    bool Function()? authorized,
  }) : _rootKey = rootKey;

  @override
  final String rootPath;

  final String? _rootKey;

  @override
  String get rootKey {
    final override = _rootKey;
    if (override != null && override.trim().isNotEmpty) return override.trim();
    var hash = 0x811c9dc5;
    for (final unit in rootPath.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 'dir:${hash.toRadixString(16).padLeft(8, '0')}';
  }

  @override
  String get rootLabel => '浏览器目录';

  @override
  Future<MediaRootProbe> probe() async =>
      const MediaRootProbe(MediaRootState.notAuthorized, '浏览器端不支持扫描本机目录');

  @override
  Stream<MediaFileCandidate> list() => const Stream<MediaFileCandidate>.empty();
}
