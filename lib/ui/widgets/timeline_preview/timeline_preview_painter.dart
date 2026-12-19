/// Internal painter for the timeline preview layer.
///
/// Not exported by the public barrel: hosts only use [TimelinePreviewLayer].
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../../../services/timeline_preview/timeline_preview_contract.dart';

/// Shape used for one kind of caller mark.
enum TimelineMarkShape { circle, diamond, triangle, square }

/// Tight bounds of the visible track inside one layer size.
class TimelineTrackGeometry {
  const TimelineTrackGeometry({
    required this.visible,
    required this.trackStart,
    required this.trackEnd,
    required this.centerY,
    required this.marks,
  });

  final bool visible;
  final double trackStart;
  final double trackEnd;
  final double centerY;
  final List<TimelineMarkGeometry> marks;
}

/// Resolved draw position and style of one valid caller mark.
class TimelineMarkGeometry {
  const TimelineMarkGeometry({
    required this.x,
    required this.y,
    required this.kind,
    required this.shape,
    required this.color,
  });

  final double x;
  final double y;
  final TimelineMarkKind kind;
  final TimelineMarkShape shape;
  final Color color;
}

/// Paints caller marks and the callout backdrop only; the track itself
/// belongs to the host slider and is never redrawn here.
class TimelineMarksPainter extends CustomPainter {
  TimelineMarksPainter({
    required this.marks,
    required this.duration,
    required this.trackInset,
    this.imageRect,
    this.badgeRect,
  });

  final List<TimelineMark> marks;
  final Duration duration;
  final double trackInset;
  final Rect? imageRect;
  final Rect? badgeRect;

  static const double markRadius = 3.5;

  /// Public-to-dynamic test entry: resolves every drawn mark for [size].
  TimelineTrackGeometry describeTrack(Size size) {
    const empty = TimelineTrackGeometry(
      visible: false,
      trackStart: 0,
      trackEnd: 0,
      centerY: 0,
      marks: <TimelineMarkGeometry>[],
    );
    final double width = size.width;
    final double height = size.height;
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return empty;
    }
    if (duration <= Duration.zero) return empty;
    if (!trackInset.isFinite || trackInset < 0 || trackInset > width / 2) {
      return empty;
    }
    final double start = trackInset;
    final double end = width - trackInset;
    if (end - start <= 0) return empty;
    final double centerY = (height / 2).clamp(0.0, height);
    final int durationUs = duration.inMicroseconds;
    final List<TimelineMarkGeometry> resolved = <TimelineMarkGeometry>[];
    if (durationUs <= 0) return empty;
    for (final TimelineMark mark in marks) {
      if (mark.at < Duration.zero || mark.at > duration) continue;
      final double ratio = (mark.at.inMicroseconds / durationUs).clamp(
        0.0,
        1.0,
      );
      final double x = (start + (end - start) * ratio).clamp(0.0, width);
      final (TimelineMarkShape, Color) style = _styleFor(mark.kind);
      resolved.add(
        TimelineMarkGeometry(
          x: x,
          y: centerY,
          kind: mark.kind,
          shape: style.$1,
          color: style.$2,
        ),
      );
      if (resolved.length >= TimelineBudget.maxMarks) break;
    }
    return TimelineTrackGeometry(
      visible: true,
      trackStart: start,
      trackEnd: end,
      centerY: centerY,
      marks: resolved,
    );
  }

  static (TimelineMarkShape, Color) _styleFor(TimelineMarkKind kind) {
    switch (kind) {
      case TimelineMarkKind.bookmark:
        return (TimelineMarkShape.circle, const Color(0xFFFFC107));
      case TimelineMarkKind.chapter:
        return (TimelineMarkShape.diamond, const Color(0xFF4DD0E1));
      case TimelineMarkKind.introEnd:
        return (TimelineMarkShape.triangle, const Color(0xFF66BB6A));
      case TimelineMarkKind.outroStart:
        return (TimelineMarkShape.square, const Color(0xFFE040FB));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!size.width.isFinite ||
        !size.height.isFinite ||
        size.width <= 0 ||
        size.height <= 0) {
      return;
    }
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    _paintBackdrop(canvas);
    final TimelineTrackGeometry geometry = describeTrack(size);
    if (geometry.visible) {
      final double radius = (size.height / 4).clamp(1.0, markRadius).toDouble();
      for (final TimelineMarkGeometry mark in geometry.marks) {
        _paintMark(canvas, mark, radius);
      }
    }
    canvas.restore();
  }

  void _paintBackdrop(Canvas canvas) {
    Rect? box;
    if (imageRect != null && badgeRect != null) {
      box = imageRect!.expandToInclude(badgeRect!);
    } else {
      box = imageRect ?? badgeRect;
    }
    if (box == null) return;
    final Rect padded = box.inflate(3);
    final RRect rrect = RRect.fromRectAndRadius(
      padded,
      const Radius.circular(6),
    );
    canvas.drawRRect(rrect, Paint()..color = const Color(0xB3000000));
  }

  void _paintMark(Canvas canvas, TimelineMarkGeometry mark, double radius) {
    final Paint paint = Paint()
      ..color = mark.color
      ..style = PaintingStyle.fill;
    final Offset center = Offset(mark.x, mark.y);
    switch (mark.shape) {
      case TimelineMarkShape.circle:
        canvas.drawCircle(center, radius, paint);
      case TimelineMarkShape.diamond:
        final Path path = Path()
          ..moveTo(center.dx, center.dy - radius * 1.15)
          ..lineTo(center.dx + radius, center.dy)
          ..lineTo(center.dx, center.dy + radius * 1.15)
          ..lineTo(center.dx - radius, center.dy)
          ..close();
        canvas.drawPath(path, paint);
      case TimelineMarkShape.triangle:
        final Path path = Path()
          ..moveTo(center.dx, center.dy - radius * 1.1)
          ..lineTo(center.dx + radius * 1.1, center.dy + radius)
          ..lineTo(center.dx - radius * 1.1, center.dy + radius)
          ..close();
        canvas.drawPath(path, paint);
      case TimelineMarkShape.square:
        canvas.drawRect(
          Rect.fromCenter(
            center: center,
            width: radius * 1.7,
            height: radius * 1.7,
          ),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(TimelineMarksPainter oldDelegate) {
    return oldDelegate.duration != duration ||
        oldDelegate.trackInset != trackInset ||
        oldDelegate.imageRect != imageRect ||
        oldDelegate.badgeRect != badgeRect ||
        !listEquals(oldDelegate.marks, marks);
  }
}
