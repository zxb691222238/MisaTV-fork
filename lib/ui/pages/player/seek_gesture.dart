/// 画面横滑用于微调进度，整屏最多两分钟。进度条仍可定位到全片。
Duration swipeSeekTarget(Duration start, Duration duration, double screens) {
  if (duration <= Duration.zero) return Duration.zero;
  final total = duration.inMilliseconds;
  final span = total.clamp(0, const Duration(minutes: 2).inMilliseconds);
  final offset = (screens.clamp(-1.0, 1.0) * span).round();
  return Duration(
    milliseconds: (start.inMilliseconds + offset).clamp(0, total),
  );
}
