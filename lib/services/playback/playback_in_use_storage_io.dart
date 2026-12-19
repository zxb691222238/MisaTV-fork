import 'dart:convert';
import 'dart:io';

/// 本窗口登记文件的有效期；播放器每 5 秒保存进度时会 touch。
const int _kEntryTtlMs = 120000;
const int _kFileTtlMs = 3600000;

Directory? _dir() {
  try {
    final dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'misatv_playback_in_use',
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  } catch (_) {
    return null;
  }
}

File? _fileFor(String owner) {
  final dir = _dir();
  if (dir == null) return null;
  return File('${dir.path}${Platform.pathSeparator}$owner.json');
}

void writePlaybackInUsePaths(String owner, Set<String> paths) {
  final file = _fileFor(owner);
  if (file == null) return;
  try {
    file.writeAsStringSync(
      jsonEncode({
        'owner': owner,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'paths': paths.where((p) => p.trim().isNotEmpty).toList(),
      }),
      flush: true,
    );
  } catch (_) {}
}

void clearAllPlaybackInUsePaths() {
  final dir = _dir();
  if (dir == null) return;
  try {
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.json')) {
        entity.deleteSync();
      }
    }
  } catch (_) {}
}

Set<String> readPlaybackInUsePaths() {
  final dir = _dir();
  if (dir == null) return const <String>{};
  final now = DateTime.now().millisecondsSinceEpoch;
  final out = <String>{};
  try {
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final stat = entity.statSync();
        if (now - stat.modified.millisecondsSinceEpoch > _kFileTtlMs) {
          entity.deleteSync();
          continue;
        }
        final raw = jsonDecode(entity.readAsStringSync());
        if (raw is! Map) continue;
        final updated = (raw['updatedAt'] as num?)?.toInt() ?? 0;
        if (now - updated > _kEntryTtlMs) continue;
        final list = raw['paths'];
        if (list is! List) continue;
        for (final item in list) {
          final value = item.toString().trim();
          if (value.isNotEmpty) out.add(value);
        }
      } catch (_) {}
    }
  } catch (_) {}
  return out;
}
