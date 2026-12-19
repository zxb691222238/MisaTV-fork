// A 侧 03C 时间轴预览适配层：只负责创建/释放 B 模块的 TimelineSource 与测试可观测钩子。
// 生产不注入固定样本图、不启用未授权的额外联网；真实本地影片通过同名 VTT + 图块取图。
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

class TimelinePreviewHooks {
  /// 测试可开启统计采集（生产默认不保留统计列表，避免常驻内存）。
  static bool captureStats = false;
  static final List<TimelinePreviewStats> stats = [];

  /// 仅测试：在建立 source 前追加合成章节标记/章节图（报告中标明 synthetic）。
  static List<TimelineMark> Function()? debugChapterMarks;
  static List<TimelineChapterImage> Function()? debugChapterImages;

  /// 仅测试：合成服务端 Trickplay / cached loader（05 接真实媒体服务器后由生产提供）。
  static Object? debugTrickplay;
  static Object? debugCached;

  /// 仅测试：完全替换 source 工厂（用于慢源/计数/切集旧图丢弃断言）。
  static TimelineSource Function({
    required Object sessionKey,
    required Duration duration,
    String? localVideoPath,
  })?
  debugSourceFactory;

  /// 仅测试：强制低内存档位。
  static bool forceLowMemory = false;

  /// 仅测试：观测 A 传给 B 层的会话键、目标、标记与低内存参数。
  static void Function({
    required Object sessionKey,
    required Duration duration,
    required Duration? target,
    required List<TimelineMark> marks,
    required bool lowMemory,
  })?
  debugOnBuild;

  static void onStats(TimelinePreviewStats stats) {
    if (!captureStats) return;
    TimelinePreviewHooks.stats.add(stats);
    if (TimelinePreviewHooks.stats.length > 200) {
      TimelinePreviewHooks.stats.removeAt(0);
    }
  }

  static TimelinePreviewStats? get latestStats =>
      stats.isEmpty ? null : stats.last;

  static List<TimelineMark> chapterMarks() =>
      debugChapterMarks?.call() ?? const <TimelineMark>[];

  static TimelineSource createSourceFor({
    required Object sessionKey,
    required Duration duration,
    String? localVideoPath,
  }) {
    final factory = debugSourceFactory;
    if (factory != null) {
      return factory(
        sessionKey: sessionKey,
        duration: duration,
        localVideoPath: localVideoPath,
      );
    }
    final chapterImages = debugChapterImages?.call();
    return createTimelineSource(
      localVideoPath: localVideoPath,
      trickplay: debugTrickplay,
      chapter: (chapterImages == null || chapterImages.isEmpty)
          ? null
          : createChapterLoader(chapterImages),
      cached: debugCached,
      // 未获授权不启用额外按需联网；05 接真实媒体服务器后再注入。
      onDemand: null,
    );
  }

  static void reset() {
    captureStats = false;
    stats.clear();
    debugChapterMarks = null;
    debugChapterImages = null;
    debugTrickplay = null;
    debugCached = null;
    debugSourceFactory = null;
    forceLowMemory = false;
    debugOnBuild = null;
  }
}
