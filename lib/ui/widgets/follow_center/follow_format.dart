/// Small formatting helpers shared by the follow-center UI.
library;

import '../../../services/follow_center/follow_calendar.dart';

/// Formats milliseconds as `mm:ss` or `h:mm:ss`.
String formatFollowDuration(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$mm:$ss';
}

/// Progress percentage clamped to 0..100.
int followProgressPercent(int positionMs, int durationMs) {
  if (durationMs <= 0 || positionMs <= 0) return 0;
  return ((positionMs / durationMs) * 100).round().clamp(0, 100);
}

/// Formats a local time as `HH:mm`.
String formatFollowClock(DateTime local) {
  final value = local.toLocal();
  final hh = value.hour.toString().padLeft(2, '0');
  final mm = value.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

/// Formats a local day as `M月d日 周X`.
String formatFollowDayTitle(DateTime date) {
  return '${formatFollowMonthDay(date)} ${formatFollowWeekday(date)}';
}

/// Formats the displayed week range, including years when they differ.
String formatFollowWeekRange(DateTime start, DateTime end) {
  final s = start.toLocal();
  final e = end.toLocal();
  if (s.year != e.year) {
    return '${s.year}年${s.month}月${s.day}日 – ${e.year}年${e.month}月${e.day}日';
  }
  return '${s.month}月${s.day}日 – ${e.month}月${e.day}日';
}

/// Stable day key `yyyyMMdd` for local calendar dates.
int followDayKey(DateTime date) {
  final local = date.toLocal();
  return local.year * 10000 + local.month * 100 + local.day;
}
