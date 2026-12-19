import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/window_service.dart';
import '../../../models/user_data.dart';
import '../../../services/player/audio_loudness_processor.dart';
import '../../../services/relay/local_relay.dart';
import '../../../state/app_state.dart';
import '../immersive_settings_widgets.dart';

/// 「界面与首页」分类：分类浏览方式、每行封面数、直播页布局、窗口尺寸。
TvGroup interfaceGroup(AppState app) => TvGroup(
  title: '界面与首页',
  icon: Icons.dashboard_customize_outlined,
  items: [
    TvChoiceItem<int>(
      icon: Icons.view_carousel_outlined,
      title: '分类浏览方式',
      hint: '换页：底部上一页 / 下一页；瀑布：滑到底自动加载下一页',
      read: () => app.homeBrowseMode,
      write: app.setHomeBrowseMode,
      options: const [(label: '换页', value: 0), (label: '瀑布', value: 1)],
    ),
    TvChoiceItem<int>(
      icon: Icons.grid_view_outlined,
      title: '首页每行封面',
      hint: '自动 = 随窗口宽度排列',
      read: () => app.homeColumns,
      write: app.setHomeColumns,
      options: const [
        (label: '自动', value: 0),
        (label: '4 个', value: 4),
        (label: '5 个', value: 5),
        (label: '6 个', value: 6),
        (label: '7 个', value: 7),
        (label: '8 个', value: 8),
      ],
    ),
    TvChoiceItem<int>(
      icon: Icons.live_tv_outlined,
      title: '直播页布局',
      hint: '网格：一行多个频道；平铺：一行一个频道，长标题最多两行',
      read: () => app.liveLayoutMode,
      write: app.setLiveLayoutMode,
      options: const [(label: '网格', value: 0), (label: '平铺', value: 1)],
    ),
    if (supportsAppWindowSize) ...[
      TvInfoItem(
        icon: Icons.aspect_ratio_rounded,
        title: '窗口尺寸',
        hint: '启动时使用的窗口大小',
        value: () => app.rememberedWindowSize == null
            ? '未记忆（自动）'
            : '${app.rememberedWindowSize!.width.round()} × '
                  '${app.rememberedWindowSize!.height.round()}',
      ),
      TvActionItem(
        icon: Icons.save_outlined,
        title: '记住当前窗口尺寸',
        run: (context) async {
          final size = await currentAppWindowSize();
          if (size == null) return;
          await app.setRememberedWindowSize(size);
          if (!context.mounted) return;
          _snack(
            context,
            '已记住窗口尺寸 ${size.width.round()} × ${size.height.round()}',
          );
        },
      ),
      TvActionItem(
        icon: Icons.restart_alt_rounded,
        title: '恢复默认窗口尺寸',
        enabled: () => app.rememberedWindowSize != null,
        run: (context) => app.setRememberedWindowSize(null),
      ),
    ],
  ],
);

/// 「播放行为」分类：连播、横屏、换线、进度、历史条数、m3u8 去广告。
TvGroup playbackGroup(AppState app) => TvGroup(
  title: '播放行为',
  icon: Icons.play_circle_outline_rounded,
  items: [
    TvSwitchItem(
      icon: Icons.skip_next_rounded,
      title: '自动连播下一集',
      hint: '当前集播放结束后自动切换',
      read: () => app.playerSettings.autoPlayNext,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(autoPlayNext: v)),
    ),
    TvSwitchItem(
      icon: Icons.screen_rotation_rounded,
      title: '播放时自动横屏',
      hint: '移动端进入播放器自动横屏并隐藏系统栏',
      read: () => app.playerSettings.autoLandscape,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(autoLandscape: v)),
    ),
    TvSwitchItem(
      icon: Icons.swap_horiz_rounded,
      title: '自动换线路',
      hint: '当前线路播放失败时自动尝试下一条；本源都失败后再搜其他源的相同片名',
      read: () => app.playerSettings.autoSwitchLine,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(autoSwitchLine: v)),
    ),
    TvSwitchItem(
      icon: Icons.history_rounded,
      title: '记住播放进度',
      hint: '退出播放器时保存进度，下次继续',
      read: () => app.playerSettings.rememberProgress,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(rememberProgress: v),
      ),
    ),
    TvChoiceItem<int>(
      icon: Icons.timeline_rounded,
      title: '历史保留条数',
      hint: '超出后按更新时间淘汰最旧记录',
      read: () => app.playerSettings.historyLimit,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(historyLimit: v)),
      options: const [
        (label: '30 条', value: 30),
        (label: '50 条', value: 50),
        (label: '100 条', value: 100),
        (label: '200 条', value: 200),
        (label: '300 条', value: 300),
        (label: '500 条', value: 500),
      ],
    ),
    TvSwitchItem(
      icon: Icons.pause_circle_outline_rounded,
      title: '双击画面暂停或继续',
      hint: '适用于内置点播播放器，关闭时双击切换全屏',
      read: () => app.playerSettings.doubleTapPlayback,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(doubleTapPlayback: v),
      ),
    ),
    TvChoiceItem<double>(
      icon: Icons.fast_forward_rounded,
      title: '长按快进倍率',
      hint: '按住画面临时加速，松开恢复原倍速；关闭后长按不变速，遥控器方向键长按连续跳转不受影响',
      read: () => app.playerSettings.holdToSpeedRate,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(holdToSpeedRate: v),
      ),
      options: [
        for (final rate in kHoldToSpeedRateChoices)
          (label: holdToSpeedRateLabel(rate), value: rate),
      ],
    ),
    // 只有 Windows fvp/libmdk 能通过 audio.avfilter 做真实响度归一与限幅；
    // 其它平台不展示开关，避免无效设置。
    if (AudioLoudnessProcessor.supported)
      TvSwitchItem(
        icon: Icons.graphic_eq_rounded,
        title: '音量标准化与峰值保护',
        hint:
            '仅内置播放器：统一到 ${AudioLoudnessProcessor.targetLabel}，默认关闭；'
            '关闭后立即恢复原始输出，不影响手调音量与静音',
        read: () => app.playerSettings.audioNormalize,
        write: (v) => app.setPlayerSettings(
          app.playerSettings.copyWith(audioNormalize: v),
        ),
      ),
    TvSwitchItem(
      icon: Icons.mouse_outlined,
      title: '鼠标移动唤出控制栏',
      hint: '移动鼠标就显示顶栏 / 底栏，静止几秒后自动收起；关闭后需要单击画面才唤出',
      read: () => app.playerSettings.chromeOnMouseMove,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(chromeOnMouseMove: v),
      ),
    ),
    TvSwitchItem(
      icon: Icons.cleaning_services_outlined,
      title: 'm3u8 去广告',
      hint: '点播清单播放前清洗广告分段（启发式，默认关）',
      read: () => app.playerSettings.m3u8Purify,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(m3u8Purify: v)),
    ),
    // 解码内核只在 Android 有实际作用：桌面端固定走 FFmpeg/libmdk，
    // 没有 ExoPlayer 可回落。
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
      TvSwitchItem(
        icon: Icons.memory_rounded,
        title: 'FFmpeg 解码内核',
        hint: '安卓端用 FFmpeg/libmdk 解码，兼容更多编码与封装；关闭回落系统 ExoPlayer',
        read: () => app.playerSettings.useFfmpeg,
        write: (v) =>
            app.setPlayerSettings(app.playerSettings.copyWith(useFfmpeg: v)),
      ),
  ],
);

/// 「缓冲与缓存」分类：预缓冲 / 最大缓冲改成左右键步进，缓存上限用列表选择。
TvGroup bufferGroup(AppState app) => TvGroup(
  title: '缓冲与缓存',
  icon: Icons.speed_rounded,
  items: [
    TvStepItem(
      icon: Icons.play_circle_outline_rounded,
      title: '起播预缓冲',
      hint: '只对内置 fvp 内核生效：越大起播越稳，代价是更多内存与流量',
      read: () => app.playerSettings.bufferMinSec,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(bufferMinSec: v.toDouble()),
      ),
      min: 0.2,
      max: 10,
      step: 0.2,
      fmt: (v) => '${v.toStringAsFixed(1)} 秒',
    ),
    TvStepItem(
      icon: Icons.download_outlined,
      title: '最大缓冲',
      hint: '越大越抗卡顿，代价是更多内存与流量',
      read: () => app.playerSettings.bufferMaxSec,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(bufferMaxSec: v.toDouble()),
      ),
      min: 2,
      max: 60,
      step: 1,
      fmt: (v) => '${v.toStringAsFixed(0)} 秒',
    ),
    TvSwitchItem(
      icon: Icons.sd_storage_outlined,
      title: '边播边缓存',
      hint: '把已下行的分片存到本地：重看、拖回看过的位置直接读盘，不再回源',
      read: () => app.playerSettings.streamCache,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(streamCache: v)),
    ),
    TvChoiceItem<int>(
      icon: Icons.storage_rounded,
      title: '缓存容量上限',
      hint: '超出后按最久未使用淘汰',
      read: () => app.playerSettings.streamCacheMb,
      write: (v) =>
          app.setPlayerSettings(app.playerSettings.copyWith(streamCacheMb: v)),
      options: const [
        (label: '256 MB', value: 256),
        (label: '512 MB', value: 512),
        (label: '1 GB', value: 1024),
        (label: '2 GB', value: 2048),
        (label: '4 GB', value: 4096),
        (label: '8 GB', value: 8192),
      ],
    ),
    TvActionItem(
      icon: Icons.delete_sweep_outlined,
      title: '清空播放缓存',
      hint: '只清理边播缓存目录，不影响收藏 / 历史 / 订阅',
      destructive: true,
      run: (context) async {
        final bytes = await LocalRelay.instance.streamCacheBytes();
        if (!context.mounted) return;
        final size = bytes >= 1024 * 1024 * 1024
            ? '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB'
            : '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
        final ok = await showImmersiveConfirm(
          context,
          title: '清空播放缓存',
          message: '当前占用约 $size。清空后已缓存的分片会重新从网络拉取。',
          confirmLabel: '清空',
          destructive: true,
        );
        if (!ok) return;
        await LocalRelay.instance.clearStreamCache();
        if (context.mounted) _snack(context, '播放缓存已清空');
      },
    ),
  ],
);

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
