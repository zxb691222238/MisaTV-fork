import 'package:material_ui/material_ui.dart';

/// 沉浸观影 / TV 版的设计令牌（未缩放基准值）。
///
/// 大屏观影 UI 的视觉层级集中在这里：颜色、字号阶梯、圆角、间距、焦点反馈。
/// 组件只引用令牌，不再各自写死数值，改一处即可整体调整。
///
/// 两条使用约束：
///   · 这里的字号是**未缩放基准**，实际文字仍走外壳注入的
///     `MediaQuery.textScaler`（沉浸观影的字号缩放设置），不要用裸
///     `TextStyle(fontSize:)` 绕过缩放；
///   · 断点（宽屏 / 矮屏 / 紧凑）仍由 `ImmersiveMetrics` 决定，令牌不参与布局判断。
class ImmersiveTokens {
  const ImmersiveTokens._();

  // ---- 颜色 ---------------------------------------------------------------

  /// 页面底色：近黑带一点冷绿，长时间观看不刺眼。
  static const Color canvas = Color(0xFF050706);

  /// 一级表面：卡片 / 面板底。
  static const Color surface1 = Color(0xFF0E1310);

  /// 二级表面：悬浮层 / 选中态底。
  static const Color surface2 = Color(0xFF161D18);

  /// 常规描边（white@0.10）。
  static const Color stroke = Color(0x1AFFFFFF);

  /// 强调描边（white@0.22）。
  static const Color strokeStrong = Color(0x38FFFFFF);

  /// 卡片底部压暗（black@0.92），保证叠在图片上的文字可读。
  static const Color scrimBottom = Color(0xEB000000);

  /// Hero 左侧遮罩起点（#080C09@0.95）。
  static const Color heroScrimLeft = Color(0xF2080C09);

  /// 焦点描边：跟随主题强调色。
  static Color focusRing(Color accent) => accent;

  /// 焦点发光（accent@0.42）。
  static Color focusGlow(Color accent) => accent.withValues(alpha: 0.42);

  /// 焦点阴影：大屏上靠发光而不是靠描边厚度来指示焦点。
  static List<BoxShadow> focusShadow(Color accent) => <BoxShadow>[
    BoxShadow(
      color: focusGlow(accent),
      blurRadius: 30,
      offset: const Offset(0, 12),
    ),
  ];

  // ---- 字号（未缩放基准） --------------------------------------------------

  static const double fontDisplay = 58;
  static const double fontH1 = 40;
  static const double fontH2 = 28;
  static const double fontH3 = 22;
  static const double fontBody = 16;
  static const double fontLabel = 13;
  static const double fontCaption = 11;

  // ---- 圆角 ---------------------------------------------------------------

  static const double radiusCard = 14;
  static const double radiusWideCard = 16;
  static const double radiusButton = 12;
  static const double radiusSheet = 28;
  static const double radiusPill = 999;

  // ---- 间距 ---------------------------------------------------------------

  static const double space4 = 4;
  static const double space8 = 8;
  static const double space12 = 12;
  static const double space16 = 16;
  static const double space24 = 24;
  static const double space32 = 32;
  static const double space48 = 48;

  // ---- 焦点反馈 -----------------------------------------------------------

  /// 卡片聚焦放大倍数：电视上要一眼看出焦点在哪。
  static const double scaleCard = 1.08;
  static const double scaleButton = 1.05;
  static const double scaleChip = 1.04;
  static const double ringWidth = 2.5;
  static const Duration focusDuration = Duration(milliseconds: 180);
  static const Curve focusCurve = Curves.easeOutCubic;
}
