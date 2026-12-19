// MISA-05-02 A4 / MISA-06-01 A3：正在播放的本地资源路径。
//
// 主窗口下载删除守卫通过这里拒绝删除正在播放的文件。同进程用引用计数；
// 独立播放器窗口是另一个引擎/进程，额外写一个临时 owner 文件供主窗读取，
// 避免「子窗在播、主窗却看不到占用」。
import 'playback_in_use_storage.dart';

abstract final class PlaybackInUseRegistry {
  static final Map<String, int> _counts = <String, int>{};
  static final String _owner =
      'w${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(Object())}';

  static void _persist() {
    try {
      writePlaybackInUsePaths(_owner, _counts.keys.toSet());
    } catch (_) {}
  }

  static void add(String? path) {
    final value = (path ?? '').trim();
    if (value.isEmpty) return;
    _counts[value] = (_counts[value] ?? 0) + 1;
    _persist();
  }

  static void remove(String? path) {
    final value = (path ?? '').trim();
    if (value.isEmpty) return;
    final next = (_counts[value] ?? 0) - 1;
    if (next <= 0) {
      _counts.remove(value);
    } else {
      _counts[value] = next;
    }
    _persist();
  }

  /// 播放器保存进度时顺手续期；异常退出后最多 2 分钟自动失效。
  static void touch() {
    if (_counts.isEmpty) return;
    _persist();
  }

  static Set<String> get paths {
    final out = <String>{..._counts.keys};
    try {
      out.addAll(readPlaybackInUsePaths());
    } catch (_) {}
    return Set<String>.unmodifiable(out);
  }

  static void clearForTest() {
    _counts.clear();
    try {
      clearAllPlaybackInUsePaths();
    } catch (_) {}
  }
}
