// 03B / MISA-06-02 A2：Windows fvp（libmdk）真实音量标准化与峰值保护。
//
// 依据（已核对 fvp 0.39.1 自带 mdk-sdk 头文件与变更记录）：
//   · libmdk `Player.setProperty("audio.avfilter", graph)` 支持 FFmpeg
//     avfilter 音频滤镜图：轨道 i → `[ai{i}]`，输出 `[ao]`；
//   · 内置 ffmpeg 提供 loudnorm / alimiter，因此可以在真实播放输出链上
//     做响度归一与真峰值限幅，而不是只改设置值或固定增益。
//
// 目标：-16 LUFS、真峰值 -1.5 dBTP、LRA 11。实测该 mdk/ffmpeg 构建不包含
// alimiter 滤镜（单独使用会直接没有音频帧），而 loudnorm 自身带真峰值限幅，
// 因此只使用 loudnorm，TP 参数即峰值保护；默认关闭，用户显式开启后对当前
// 与后续打开的内核生效；关闭时写空滤镜图恢复原始输出。
import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

import 'player_kernel_hooks.dart';

abstract final class AudioLoudnessProcessor {
  /// libmdk 音频滤镜图（单输入单输出）。
  static const String filterGraph = '[ai0]loudnorm=I=-16:TP=-1.5:LRA=11[ao]';

  static const String targetLabel = '-16 LUFS · -1.5 dBTP';

  /// 只有 Windows 桌面 fvp/libmdk 路径实际支持音频滤镜图。
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// 把开关状态写进当前播放内核；不支持的内核静默跳过（UI 也不会展示开关）。
  ///
  /// 返回 true 只表示属性已成功下发给内核，不代表已经听到处理后的声音；
  /// 内核未接管或滤镜不可用时返回 false，调用方不得提示成功。
  static bool apply(VideoPlayerController controller, {required bool enabled}) {
    if (!supported) return false;
    try {
      PlayerKernelHooks.setProperty(
        controller,
        'audio.avfilter',
        enabled ? filterGraph : '',
      );
      return true;
    } catch (_) {
      // 内核未接管 / 滤镜不可用时保持原始输出，不伪装成功。
      return false;
    }
  }

  static bool disable(VideoPlayerController controller) =>
      apply(controller, enabled: false);
}
