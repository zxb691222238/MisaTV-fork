import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_variant.dart';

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
  ///
  /// **TV 版豁免**：很多安卓电视 / 盒子把 1080p 按 2 倍密度上报（逻辑 960×540），
  /// 高度刚好低于 560，照手机矮屏处理会退化成顶栏 + 紧凑布局。电视没有遥控器
  /// 以外的操作方式，一律按大屏走侧边栏。
  bool get short =>
      !kMisaTv && _isAndroid && size.height < 560 && size.width > size.height;

  /// TV 版在窄而矮的横屏窗口（如 851×393，宽度不足 900 无法使用侧栏）时，
  /// 仍保持顶栏导航，但 Hero 需要按实际可用高度收紧，否则主操作会落到首屏外。
  /// 960×540 等可用侧栏的 TV 布局不受影响；普通 Windows 窄窗口也不受影响。
  bool get _tvNarrowShort =>
      kMisaTv && !useRail && size.height < 560 && size.width > size.height;

  /// Hero 是否使用矮屏尺寸。
  bool get _shortHero => short || _tvNarrowShort;

  /// 顶栏使用紧凑样式（图标 + 小字）：竖屏手机、横屏手机以及 1080p
  /// 以下的窄大屏窗口都用这一套，避免品牌区与六个 Tab 挤在一起。
  bool get chromeCompact => compact || short || size.width < 1120;

  /// 大屏改用左侧导航栏：够宽且不是矮屏时，导航从顶部挪到左侧，
  /// 内容区因此获得整幅高度，Hero 与货架不再被顶栏压住。
  ///
  /// 窄屏 / 矮屏（手机）继续用顶部紧凑栏，桌面窄窗口同理。
  bool get useRail => !compact && !short && size.width >= 900;

  /// 左侧导航栏收起 / 展开宽度。
  ///
  /// 宽度不跟字号缩放：导航栏一变宽内容区就整体重排，大屏上会很明显。
  double get railCollapsedWidth => 76.0;
  double get railExpandedWidth => 232.0;

  double railWidth(bool expanded) =>
      expanded ? railExpandedWidth : railCollapsedWidth;

  /// 导航栏左侧的刘海 / 挖孔安全区。
  double get railSafeLeft => padding.left;

  /// 内容区左侧为导航栏预留的宽度。
  ///
  /// 始终按**收起态**预留：展开时导航栏覆盖在内容之上（带遮罩），
  /// 内容区不跟着重排，避免展开 / 收起时整页跳动。
  double get contentLeft => useRail ? railCollapsedWidth + railSafeLeft : 0.0;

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
  ///
  /// 左侧导航栏模式下没有顶栏，只留一点呼吸空间；顶部栏模式沿用原值。
  double get contentTop => useRail
      ? topPadding + 28.0
      : (compact || short ? topBarHeight + 8.0 : 98.0);

  /// Hero 文字区左右 / 底部留白。
  double get heroInset => compact ? 14.0 : (_shortHero ? 32.0 : 64.0);
  double get heroBottom => compact ? 20.0 : (_shortHero ? 26.0 : 48.0);

  /// Hero 不再独占整屏：宽屏首屏同时露出下面第一排推荐，
  /// 用户按「下」即可从主推进入内容，符合电视 / 大屏影院的内容货架习惯。
  /// 竖屏手机仍保持半屏，避免把搜索和分类入口压出首屏。
  double get heroHeight {
    if (compact && !short) return size.height * 0.48;
    // 矮屏（手机横屏 / TV 窄横屏）：Hero 不能超过可视区。原来统一 clamp 到 420，
    // 只有三四百像素高时，Hero 底部的主按钮会被裁到屏幕外。
    if (_shortHero) return (size.height - contentTop).clamp(180.0, 420.0);
    return (size.height * 0.76).clamp(420.0, 820.0);
  }

  /// Hero 标题整体缩放。
  ///
  /// 字号是按大屏海报定的（60–104），两三字的片名在手机横屏上就能占掉半屏，
  /// 把下面的简介和按钮挤出可视区。`DesignedTitle` 的字号、字距、装饰线都跟着
  /// 这个比例走；大屏保持 1（完全不变）。
  double get heroTitleScale => compact ? 0.46 : (_shortHero ? 0.52 : 1.0);

  /// 竖版海报货架：宽屏略放大，聚焦时仍有完整轮廓和呼吸空间。
  /// 高度含焦点放大与货架上下留白。
  double get shelfHeight => compact ? 240.0 : (short ? 210.0 : 344.0);
  double get shelfCardWidth => compact ? 112.0 : (short ? 124.0 : 168.0);

  /// 继续观看使用 16:9 横卡，强调剧集画面和进度，不再挤在小海报里。
  double get landscapeCardWidth => compact ? 224.0 : (short ? 248.0 : 296.0);
  double get landscapeShelfHeight =>
      landscapeCardWidth * 9 / 16 + (compact ? 78.0 : 104.0);

  /// 网格里的竖版海报卡片：宽度上限与整格高度（含片名）。
  double get posterMaxExtent => compact ? 110.0 : (short ? 128.0 : 210.0);
  double get cardExtent => compact ? 270.0 : (short ? 250.0 : 400.0);
  double get categoryCardExtent => compact ? 280.0 : (short ? 260.0 : 410.0);

  /// 直播频道卡片宽度：手机占满一行，宽屏保持 232。
  double get liveTileWidth =>
      compact ? size.width - gutter * 2 : (short ? 200.0 : 232.0);

  /// Hero 标题字号。
  double get heroTitleSize => compact ? 30.0 : (_shortHero ? 40.0 : 58.0);

  /// 详情页标题字号（null 表示沿用主题默认）。
  double? get detailTitleSize => compact ? 28.0 : (_shortHero ? 32.0 : null);
}
