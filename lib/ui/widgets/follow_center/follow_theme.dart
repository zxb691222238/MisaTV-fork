/// Visual tokens and tiny custom-painted glyphs for the follow center.
///
/// The module intentionally depends only on `package:flutter/widgets.dart`
/// (never `package:flutter/material.dart` or `package:material_ui`) so that
/// the same files can be imported unchanged into the MisaTV host, which uses
/// the standalone `material_ui` package.
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Color palette aligned with MisaTV's light and dark themes.
class FollowPalette {
  const FollowPalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.inputBackground,
    required this.outline,
    required this.outlineStrong,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.danger,
    required this.dangerSoft,
    required this.warning,
    required this.warningSoft,
    required this.info,
    required this.infoSoft,
    required this.scrim,
    required this.shadow,
  });

  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color inputBackground;
  final Color outline;
  final Color outlineStrong;
  final Color text;
  final Color textMuted;
  final Color textFaint;
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color danger;
  final Color dangerSoft;
  final Color warning;
  final Color warningSoft;
  final Color info;
  final Color infoSoft;
  final Color scrim;
  final Color shadow;

  bool get isDark => brightness == Brightness.dark;

  static const FollowPalette dark = FollowPalette(
    brightness: Brightness.dark,
    background: Color(0xFF0F130D),
    surface: Color(0xFF171C14),
    surfaceRaised: Color(0xFF1F281C),
    inputBackground: Color(0xFF1B2318),
    outline: Color(0xFF2B3327),
    outlineStrong: Color(0xFF3A4634),
    text: Color(0xFFE9F0E4),
    textMuted: Color(0xFFA7B5A0),
    textFaint: Color(0xFF768271),
    accent: Color(0xFF8FBF8F),
    onAccent: Color(0xFF10160E),
    accentSoft: Color(0x298FBF8F),
    danger: Color(0xFFF28B82),
    dangerSoft: Color(0x24F28B82),
    warning: Color(0xFFE0A27E),
    warningSoft: Color(0x26E0A27E),
    info: Color(0xFF8FB4E8),
    infoSoft: Color(0x247EA6E0),
    scrim: Color(0x8C000000),
    shadow: Color(0x66000000),
  );

  static const FollowPalette light = FollowPalette(
    brightness: Brightness.light,
    background: Color(0xFFF3F7F0),
    surface: Color(0xFFF8FAF6),
    surfaceRaised: Color(0xFFFFFFFF),
    inputBackground: Color(0xFFFFFFFF),
    outline: Color(0xFFDCE5D6),
    outlineStrong: Color(0xFFBCCAB5),
    text: Color(0xFF182015),
    textMuted: Color(0xFF53604D),
    textFaint: Color(0xFF7C8976),
    accent: Color(0xFF4F7F52),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0x1F4F7F52),
    danger: Color(0xFFB3261E),
    dangerSoft: Color(0x1FB3261E),
    warning: Color(0xFF9A5B20),
    warningSoft: Color(0x1F9A5B20),
    info: Color(0xFF3D69A3),
    infoSoft: Color(0x1F3D69A3),
    scrim: Color(0x52000000),
    shadow: Color(0x26000000),
  );

  static FollowPalette of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;
}

/// Shared UI context (palette, TV mode, narrow layout, text scale).
class FollowUi extends InheritedWidget {
  const FollowUi({
    super.key,
    required this.palette,
    required this.tv,
    required this.narrow,
    required super.child,
  });

  final FollowPalette palette;
  final bool tv;
  final bool narrow;

  static FollowUi of(BuildContext context) {
    final ui = context.dependOnInheritedWidgetOfExactType<FollowUi>();
    assert(ui != null, 'FollowUi must be provided by FollowCenter');
    return ui!;
  }

  double get scale => tv ? 1.12 : 1.0;

  double fs(double size) => size * scale;

  @override
  bool updateShouldNotify(FollowUi oldWidget) {
    return palette.brightness != oldWidget.palette.brightness ||
        tv != oldWidget.tv ||
        narrow != oldWidget.narrow;
  }
}

/// Builds the body text style used across the module.
TextStyle followTextStyle({
  required double size,
  FontWeight weight = FontWeight.w500,
  Color? color,
  double? height,
  bool title = false,
  double? letterSpacing,
  TextDecoration? decoration,
}) {
  const bodyFallback = <String>[
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'MiSans',
    'Segoe UI',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'sans-serif',
  ];
  return TextStyle(
    fontFamily: title ? 'MiSans' : 'Microsoft YaHei UI',
    fontFamilyFallback: bodyFallback,
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
    decoration: decoration,
  );
}

/// Simple vector glyphs used by the module (no Material icons dependency).
enum FollowGlyph {
  play,
  check,
  close,
  plus,
  chevronRight,
  chevronLeft,
  search,
  refresh,
  calendar,
  list,
  folder,
  sliders,
  trash,
  edit,
  undo,
  alert,
  clock,
  checkCircle,
  more,
}

/// Paints a [FollowGlyph] at a given size and color.
class FollowGlyphView extends StatelessWidget {
  const FollowGlyphView({
    super.key,
    required this.glyph,
    required this.color,
    this.size = 18,
    this.strokeWidth = 1.8,
  });

  final FollowGlyph glyph;
  final Color color;
  final double size;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _FollowGlyphPainter(
          glyph: glyph,
          color: color,
          strokeWidth: strokeWidth,
        ),
      ),
    );
  }
}

class _FollowGlyphPainter extends CustomPainter {
  const _FollowGlyphPainter({
    required this.glyph,
    required this.color,
    required this.strokeWidth,
  });

  final FollowGlyph glyph;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width, size.height);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    Offset p(double x, double y) => Offset(x * s, y * s);

    switch (glyph) {
      case FollowGlyph.play:
        final path = Path()
          ..moveTo(0.34 * s, 0.22 * s)
          ..lineTo(0.78 * s, 0.5 * s)
          ..lineTo(0.34 * s, 0.78 * s)
          ..close();
        canvas.drawPath(path, fill);
      case FollowGlyph.check:
        final path = Path()
          ..moveTo(0.22 * s, 0.52 * s)
          ..lineTo(0.42 * s, 0.72 * s)
          ..lineTo(0.79 * s, 0.3 * s);
        canvas.drawPath(path, stroke);
      case FollowGlyph.close:
        canvas.drawLine(p(0.26, 0.26), p(0.74, 0.74), stroke);
        canvas.drawLine(p(0.74, 0.26), p(0.26, 0.74), stroke);
      case FollowGlyph.plus:
        canvas.drawLine(p(0.5, 0.22), p(0.5, 0.78), stroke);
        canvas.drawLine(p(0.22, 0.5), p(0.78, 0.5), stroke);
      case FollowGlyph.chevronRight:
        final path = Path()
          ..moveTo(0.38 * s, 0.24 * s)
          ..lineTo(0.64 * s, 0.5 * s)
          ..lineTo(0.38 * s, 0.76 * s);
        canvas.drawPath(path, stroke);
      case FollowGlyph.chevronLeft:
        final path = Path()
          ..moveTo(0.62 * s, 0.24 * s)
          ..lineTo(0.36 * s, 0.5 * s)
          ..lineTo(0.62 * s, 0.76 * s);
        canvas.drawPath(path, stroke);
      case FollowGlyph.search:
        canvas.drawCircle(p(0.44, 0.44), 0.22 * s, stroke);
        canvas.drawLine(p(0.61, 0.61), p(0.8, 0.8), stroke);
      case FollowGlyph.refresh:
        final rect = Rect.fromCircle(center: p(0.5, 0.5), radius: 0.28 * s);
        final path = Path()..addArc(rect, -math.pi * 0.35, math.pi * 1.55);
        canvas.drawPath(path, stroke);
        final tip = Path()
          ..moveTo(0.72 * s, 0.18 * s)
          ..lineTo(0.76 * s, 0.38 * s)
          ..lineTo(0.56 * s, 0.34 * s)
          ..close();
        canvas.drawPath(tip, fill);
      case FollowGlyph.calendar:
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(0.18 * s, 0.24 * s, 0.64 * s, 0.58 * s),
          Radius.circular(0.1 * s),
        );
        canvas.drawRRect(rect, stroke);
        canvas.drawLine(p(0.18, 0.42), p(0.82, 0.42), stroke);
        canvas.drawLine(p(0.34, 0.16), p(0.34, 0.3), stroke);
        canvas.drawLine(p(0.66, 0.16), p(0.66, 0.3), stroke);
        canvas.drawCircle(p(0.5, 0.62), 0.055 * s, fill);
      case FollowGlyph.list:
        for (final y in <double>[0.3, 0.5, 0.7]) {
          canvas.drawCircle(p(0.24, y), 0.045 * s, fill);
          canvas.drawLine(p(0.38, y), p(0.8, y), stroke);
        }
      case FollowGlyph.folder:
        final path = Path()
          ..moveTo(0.16 * s, 0.3 * s)
          ..lineTo(0.42 * s, 0.3 * s)
          ..lineTo(0.5 * s, 0.4 * s)
          ..lineTo(0.84 * s, 0.4 * s)
          ..lineTo(0.84 * s, 0.74 * s)
          ..lineTo(0.16 * s, 0.74 * s)
          ..close();
        canvas.drawPath(path, stroke);
      case FollowGlyph.sliders:
        canvas.drawLine(p(0.18, 0.34), p(0.82, 0.34), stroke);
        canvas.drawLine(p(0.18, 0.66), p(0.82, 0.66), stroke);
        canvas.drawCircle(p(0.38, 0.34), 0.075 * s, fill);
        canvas.drawCircle(p(0.64, 0.66), 0.075 * s, fill);
      case FollowGlyph.trash:
        canvas.drawLine(p(0.2, 0.3), p(0.8, 0.3), stroke);
        canvas.drawLine(p(0.38, 0.2), p(0.62, 0.2), stroke);
        final path = Path()
          ..moveTo(0.28 * s, 0.3 * s)
          ..lineTo(0.33 * s, 0.82 * s)
          ..lineTo(0.67 * s, 0.82 * s)
          ..lineTo(0.72 * s, 0.3 * s);
        canvas.drawPath(path, stroke);
      case FollowGlyph.edit:
        final path = Path()
          ..moveTo(0.24 * s, 0.76 * s)
          ..lineTo(0.3 * s, 0.56 * s)
          ..lineTo(0.66 * s, 0.2 * s)
          ..lineTo(0.8 * s, 0.34 * s)
          ..lineTo(0.44 * s, 0.7 * s)
          ..close();
        canvas.drawPath(path, stroke);
      case FollowGlyph.undo:
        final rect = Rect.fromCircle(center: p(0.52, 0.56), radius: 0.24 * s);
        final path = Path()..addArc(rect, math.pi * 0.95, math.pi * 1.2);
        canvas.drawPath(path, stroke);
        final tip = Path()
          ..moveTo(0.22 * s, 0.44 * s)
          ..lineTo(0.42 * s, 0.4 * s)
          ..lineTo(0.36 * s, 0.6 * s)
          ..close();
        canvas.drawPath(tip, fill);
      case FollowGlyph.alert:
        final path = Path()
          ..moveTo(0.5 * s, 0.16 * s)
          ..lineTo(0.86 * s, 0.8 * s)
          ..lineTo(0.14 * s, 0.8 * s)
          ..close();
        canvas.drawPath(path, stroke);
        canvas.drawLine(p(0.5, 0.4), p(0.5, 0.58), stroke);
        canvas.drawCircle(p(0.5, 0.69), 0.035 * s, fill);
      case FollowGlyph.clock:
        canvas.drawCircle(p(0.5, 0.5), 0.3 * s, stroke);
        canvas.drawLine(p(0.5, 0.3), p(0.5, 0.52), stroke);
        canvas.drawLine(p(0.5, 0.52), p(0.66, 0.62), stroke);
      case FollowGlyph.checkCircle:
        canvas.drawCircle(p(0.5, 0.5), 0.32 * s, stroke);
        final path = Path()
          ..moveTo(0.34 * s, 0.52 * s)
          ..lineTo(0.46 * s, 0.64 * s)
          ..lineTo(0.68 * s, 0.38 * s);
        canvas.drawPath(path, stroke);
      case FollowGlyph.more:
        canvas.drawCircle(p(0.26, 0.5), 0.06 * s, fill);
        canvas.drawCircle(p(0.5, 0.5), 0.06 * s, fill);
        canvas.drawCircle(p(0.74, 0.5), 0.06 * s, fill);
    }
  }

  @override
  bool shouldRepaint(covariant _FollowGlyphPainter oldDelegate) {
    return glyph != oldDelegate.glyph ||
        color != oldDelegate.color ||
        strokeWidth != oldDelegate.strokeWidth;
  }
}
