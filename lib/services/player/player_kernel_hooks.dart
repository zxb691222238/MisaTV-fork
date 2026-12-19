// 内核桥接：生产路径直接调用 fvp 扩展；测试可用受控替身记录调用参数。
import 'dart:typed_data';

import 'package:fvp/fvp.dart';
import 'package:video_player/video_player.dart';

class PlayerKernelHooks {
  /// 仅测试使用：替代 controller.setExternalSubtitle(path)。
  static void Function(VideoPlayerController controller, String path)?
  debugSetExternalSubtitle;

  /// 仅测试使用：替代 controller.snapshot(...)，返回 RGBA 原始字节。
  static Future<Uint8List?> Function(
    VideoPlayerController controller, {
    int? width,
    int? height,
  })?
  debugSnapshot;

  /// 仅测试使用：替代 controller.setProperty(name, value)。
  static void Function(
    VideoPlayerController controller,
    String name,
    String value,
  )?
  debugSetProperty;

  static void setExternalSubtitle(
    VideoPlayerController controller,
    String path,
  ) {
    final hook = debugSetExternalSubtitle;
    if (hook != null) {
      hook(controller, path);
      return;
    }
    controller.setExternalSubtitle(path);
  }

  static void setSubtitleTracks(
    VideoPlayerController controller,
    List<int> tracks,
  ) {
    // 非 fvp 平台（官方内核、测试替身）没有轨道接口，忽略即可。
    try {
      controller.setSubtitleTracks(tracks);
    } catch (_) {}
  }

  static Future<Uint8List?> snapshot(
    VideoPlayerController controller, {
    int? width,
    int? height,
  }) {
    final hook = debugSnapshot;
    if (hook != null) return hook(controller, width: width, height: height);
    return controller.snapshot(width: width, height: height);
  }

  static void setProperty(
    VideoPlayerController controller,
    String name,
    String value,
  ) {
    final hook = debugSetProperty;
    if (hook != null) {
      hook(controller, name, value);
      return;
    }
    controller.setProperty(name, value);
  }
}
