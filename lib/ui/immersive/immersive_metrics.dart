import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 沉浸观影模式的响应式尺寸。
///
/// 这套 UI 原本按电视 / 桌面宽屏设计：左右各 56 留白、150 宽竖版海报卡片、
/// 单行排 6 个导航 tab、Hero 描述框固定 760 宽。手机竖屏下这些数值会
/// 横向溢出，或把内容挤成一条窄柱。
///
/// 统一从这里取值：宽屏完全保持原样，窄屏（宽度 < 720）与矮屏
/// （高度 < 560，通常是手机横屏）收紧留白、缩小卡片、顶栏改成紧凑样式。
/// 所有页面共用同一套数值，便于以后统一调整。
class ImmersiveMetrics {
  ImmersiveMetrics._(this.size, this.padding);

  factory ImmersiveMetrics.of(BuildContext context) {
    final media = MediaQuery.of(context);
    return ImmersiveMetrics._(media.size, media.padding);
  }

  final Size size;
  final EdgeInsets padding;

  double get topPadding => padding.top;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 手机 / 窄屏（含竖屏平板）。
  bool get compact => size.width < 720;

  /// 矮屏：手机横屏（高度很小且横向更宽），TV 版的两行顶栏和固定底栏放不下。
  ///
  /// 只在安卓生效：桌面窗口再矮也保持原来的 TV 布局，避免影响 Windows。
  bool get short => _isAndroid && size.height < 560 && size.width > size.height;

  /// 顶栏使用紧凑样式（图标 + 小字）：竖屏手机、横屏手机以及 1080p
  /// 以下的窄大屏窗口都用这一套，避免品牌区与六个 Tab 挤在一起。
  bool get chromeCompact => compact || short || size.width < 1120;

  /// 刘海 / 挖孔在横屏时位于左右两侧，统一折算进左右留白。
  double get _sideSafe => math.max(padding.left, padding.right);

  /// 常规左右留白：宽屏 56，手机纵屏 14，手机横屏 24。
  double get gutter => (compact ? 14.0 : (short ? 24.0 : 56.0)) + _sideSafe;

  /// 外壳顶栏左右留白（桌面原本就是 28，不能跟着内容区放大）。
  double get chromeGutter =>
      (compact ? 14.0 : (short ? 20.0 : 28.0)) + _sideSafe;

  /// 分类页等更宽松的留白。
  double get wideGutter => (compact ? 14.0 : (short ? 24.0 : 64.0)) + _sideSafe;

  /// 外壳顶栏总高度。TV / 桌面宽屏保留更清晰的常驻导航；
  /// 安卓紧凑栏只保留一行 Tab。
  double get topBarHeight => compact
      ? topPadding + (_isAndroid ? 58.0 : 44.0 + 48.0)
      : (short ? topPadding + 64.0 : 78.0);

  /// 内容页顶部为顶栏预留的空间。
  double get contentTop => compact || short ? topBarHeight + 8.0 : 98.0;

  /// Hero 文字区左右 / 底部留白。
  double get heroInset => compact ? 14.0 : (short ? 32.0 : 64.0);
  double get heroBottom => compact ? 20.0 : (short ? 26.0 : 48.0);

  /// Hero 不再独占整屏：宽屏首屏同时露出下面第一排推荐，
  /// 用户按「下」即可从主推进入内容，符合电视 / 大屏影院的内容货架习惯。
  /// 竖屏手机仍保持半屏，避免把搜索和分类入口压出首屏。
  double get heroHeight {
    if (compact && !short) return size.height * 0.48;
    return (size.height * (short ? 0.76 : 0.68)).clamp(360.0, 720.0);
  }

  /// 竖版海报货架：宽屏略放大，聚焦时仍有完整轮廓和呼吸空间。
  double get shelfHeight => compact ? 240.0 : (short ? 210.0 : 320.0);
  double get shelfCardWidth => compact ? 112.0 : (short ? 124.0 : 168.0);

  /// 继续观看使用 16:9 横卡，强调剧集画面和进度，不再挤在小海报里。
  double get landscapeCardWidth => compact ? 224.0 : (short ? 248.0 : 296.0);
  double get landscapeShelfHeight =>
      landscapeCardWidth * 9 / 16 + (compact ? 78.0 : 86.0);

  /// 网格里的竖版海报卡片：宽度上限与整格高度（含片名）。
  double get posterMaxExtent => compact ? 110.0 : (short ? 128.0 : 190.0);
  double get cardExtent => compact ? 270.0 : (short ? 250.0 : 380.0);
  double get categoryCardExtent => compact ? 280.0 : (short ? 260.0 : 390.0);

  /// 直播频道卡片宽度：手机占满一行，宽屏保持 232。
  double get liveTileWidth =>
      compact ? size.width - gutter * 2 : (short ? 200.0 : 232.0);

  /// Hero 标题字号。
  double get heroTitleSize => compact ? 30.0 : (short ? 40.0 : 58.0);

  /// 详情页标题字号（null 表示沿用主题默认）。
  double? get detailTitleSize => compact ? 28.0 : (short ? 32.0 : null);
}
