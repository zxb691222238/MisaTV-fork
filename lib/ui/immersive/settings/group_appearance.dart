import 'package:material_ui/material_ui.dart';

import '../../../core/platform/player_window.dart';
import '../../../core/platform/window_service.dart';
import '../../../state/app_state.dart';
import '../immersive_settings_widgets.dart';

/// 「外观」分类：主题、主题色、底部横条、沉浸观影相关开关。
///
/// 与桌面设置页的差别只在交互：桌面用分段按钮 / 色点 / ChoiceChip（鼠标点），
/// 这里统一成「OK 打开可聚焦列表」或「OK 直接翻转」。
TvGroup appearanceGroup(AppState app) => TvGroup(
  title: '外观',
  icon: Icons.palette_outlined,
  items: [
    TvChoiceItem<ThemeMode>(
      icon: Icons.brightness_auto_rounded,
      title: '主题模式',
      hint: '跟随系统 / 浅色 / 深色',
      read: () => app.themeMode,
      write: app.setThemeMode,
      options: const [
        (label: '跟随系统', value: ThemeMode.system),
        (label: '浅色', value: ThemeMode.light),
        (label: '深色', value: ThemeMode.dark),
      ],
    ),
    TvChoiceItem<int>(
      icon: Icons.color_lens_outlined,
      title: '主题色',
      hint: '强调色，影响焦点描边与选中态',
      read: () => app.accentIndex,
      write: app.setAccentIndex,
      options: const [
        (label: '抹茶绿', value: 0),
        (label: '雾蓝', value: 1),
        (label: '暖橙', value: 2),
        (label: '薰衣草', value: 3),
        (label: '莓红', value: 4),
      ],
    ),
    TvChoiceItem<bool>(
      icon: Icons.dock_outlined,
      title: '底部横条',
      hint: '常驻固定在底部；自动隐藏时只在鼠标靠近窗口底部时滑出',
      read: () => app.navBarAutoHide,
      write: app.setNavBarAutoHide,
      options: const [
        (label: '常驻', value: false),
        (label: '自动隐藏', value: true),
      ],
    ),
    TvChoiceItem<int>(
      icon: Icons.format_size_rounded,
      title: '横条大小',
      read: () => app.navBarSize,
      write: app.setNavBarSize,
      options: const [
        (label: '紧凑', value: 0),
        (label: '标准', value: 1),
        (label: '较大', value: 2),
        (label: '超大', value: 3),
      ],
    ),
    TvChoiceItem<double>(
      icon: Icons.text_fields_rounded,
      title: '沉浸模式字号',
      hint: '只影响沉浸观影的首页、搜索、直播、历史、收藏与详情页，播放器不变',
      read: () => app.playerSettings.immersiveFontScale,
      write: (value) => app.setPlayerSettings(
        app.playerSettings.copyWith(immersiveFontScale: value),
      ),
      options: const [
        (label: '标准', value: 1.0),
        (label: '大', value: 1.1),
        (label: '特大', value: 1.2),
      ],
    ),
    TvSwitchItem(
      icon: Icons.theaters_outlined,
      title: '沉浸观影模式',
      hint: '大屏 TV 布局：首页海报轮播、横图卡片、沉浸式详情页；播放器保持不变',
      read: () => app.playerSettings.immersiveMode,
      write: (value) async {
        // 先显式还原窗口，再切回普通布局；只依赖外壳 dispose 时退出全屏，
        // Windows 上会偶发残留全屏。
        if (!value) await exitImmersiveFullscreen();
        await app.setPlayerSettings(
          app.playerSettings.copyWith(immersiveMode: value),
        );
      },
    ),
    TvSwitchItem(
      icon: Icons.format_quote_rounded,
      title: '首页台词轮换',
      hint: '首页顶部每 30 秒轮换一句影视台词，点击可按片名搜索',
      read: () => app.showMovieQuotes,
      write: app.setShowMovieQuotes,
    ),
    if (supportsStandalonePlayerWindow)
      TvSwitchItem(
        icon: Icons.open_in_new_rounded,
        title: '内置播放器独立窗口',
        hint: '在主界面之外打开独立播放器窗口，主界面保持可见',
        read: () => app.playerSettings.popOutPlayer,
        write: (value) => app.setPlayerSettings(
          app.playerSettings.copyWith(popOutPlayer: value),
        ),
      ),
  ],
);
