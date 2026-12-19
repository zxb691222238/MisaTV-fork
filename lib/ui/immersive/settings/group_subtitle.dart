import 'package:material_ui/material_ui.dart';

import '../../../services/danmaku/danmaku_settings.dart';
import '../../../state/app_state.dart';
import '../immersive_settings_widgets.dart';

/// 「字幕与弹幕」分类。
///
/// 桌面版把弹幕样式塞进一个滑杆弹窗，遥控器上根本拖不动；这里拆成五条步进行，
/// 左右键就能调。弹幕接口按条目拆成开关，不用进二级列表。
TvGroup subtitleDanmakuGroup(AppState app) => TvGroup(
  title: '字幕与弹幕',
  icon: Icons.subtitles_outlined,
  items: [
    TvTextItem(
      icon: Icons.subtitles_outlined,
      title: 'assrt 字幕 token',
      hint: '未配置时 SubtitleCat 免 token 仍可在线搜字幕',
      read: () => app.assrtToken,
      write: app.setAssrtToken,
      obscure: true,
    ),
    TvTextItem(
      icon: Icons.link_rounded,
      title: '自定义字幕 API',
      hint: '支持返回 JSON 列表或字幕文件的 URL 模板，多个用换行分隔',
      read: () => app.customSubtitleApis,
      write: app.setCustomSubtitleApis,
    ),
    TvSwitchItem(
      icon: Icons.chat_bubble_outline_rounded,
      title: '默认开启弹幕',
      hint: '优先使用已启用接口；未命中会自动扩大搜索',
      read: () => app.danmakuSettings.enabled,
      write: (v) =>
          app.setDanmakuSettings(app.danmakuSettings.copyWith(enabled: v)),
    ),
    TvStepItem(
      icon: Icons.format_size_rounded,
      title: '弹幕字号',
      read: () => app.danmakuSettings.fontSize,
      write: (v) => app.setDanmakuSettings(
        app.danmakuSettings.copyWith(fontSize: v.toDouble()),
      ),
      min: 10,
      max: 40,
      step: 1,
      fmt: (v) => v.toStringAsFixed(0),
    ),
    TvStepItem(
      icon: Icons.crop_16_9_rounded,
      title: '弹幕屏占',
      hint: '弹幕最多占画面高度的比例',
      read: () => app.danmakuSettings.regionRatio * 100,
      write: (v) => app.setDanmakuSettings(
        app.danmakuSettings.copyWith(regionRatio: v.toDouble() / 100),
      ),
      min: 10,
      max: 100,
      step: 5,
      fmt: (v) => '${v.toStringAsFixed(0)}%',
    ),
    TvStepItem(
      icon: Icons.opacity_rounded,
      title: '弹幕透明度',
      read: () => app.danmakuSettings.opacity * 100,
      write: (v) => app.setDanmakuSettings(
        app.danmakuSettings.copyWith(opacity: v.toDouble() / 100),
      ),
      min: 10,
      max: 100,
      step: 5,
      fmt: (v) => '${v.toStringAsFixed(0)}%',
    ),
    TvStepItem(
      icon: Icons.speed_rounded,
      title: '弹幕速度',
      read: () => app.danmakuSettings.speed,
      write: (v) => app.setDanmakuSettings(
        app.danmakuSettings.copyWith(speed: v.toDouble()),
      ),
      min: 1,
      max: 10,
      step: 1,
      fmt: (v) => v.toStringAsFixed(0),
    ),
    TvStepItem(
      icon: Icons.schedule_rounded,
      title: '弹幕偏移',
      hint: '正值让弹幕晚出现，负值让它早出现',
      read: () => app.danmakuSettings.offset,
      write: (v) => app.setDanmakuSettings(
        app.danmakuSettings.copyWith(offset: v.toDouble()),
      ),
      min: -10,
      max: 10,
      step: 0.5,
      fmt: (v) => '${v.toStringAsFixed(1)} 秒',
    ),
    TvTextItem(
      icon: Icons.block_rounded,
      title: '弹幕屏蔽词',
      hint: '多个词用换行 / 逗号分隔；`/正则/` 会被当成正则',
      read: () => app.danmakuSettings.blockWords.join('\n'),
      write: (v) => app.setDanmakuSettings(
        app.danmakuSettings.copyWith(blockWords: normalizeDanmakuBlockWords(v)),
      ),
    ),
    for (var i = 0; i < app.danmakuSettings.endpoints.length; i++)
      TvSwitchItem(
        icon: Icons.travel_explore_rounded,
        title: '弹幕接口 · ${app.danmakuSettings.endpoints[i].name}',
        hint: app.danmakuSettings.endpoints[i].url,
        read: () => app.danmakuSettings.endpoints[i].enabled,
        write: (v) {
          final next = [...app.danmakuSettings.endpoints];
          next[i] = next[i].copyWith(enabled: v);
          app.setDanmakuSettings(app.danmakuSettings.copyWith(endpoints: next));
        },
      ),
  ],
);
