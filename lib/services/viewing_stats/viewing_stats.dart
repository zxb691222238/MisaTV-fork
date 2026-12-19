// 04C 年度观看统计：事件模型、去重汇总与会话计时。
//
// 边界：
// - 只统计实际播放经过的时间（单调时钟）；暂停、缓冲、拖动本身、闲置与
//   无痕都不产生有效事件；倍速按真实时间计，不倍增；
// - 事件按本地日期分桶，跨年按午夜拆分；
// - 不记录播放链接、请求头或凭据；workId / episodeId 由宿主提供稳定标识；
// - 本模块只做纯计算与去重，真实事件采集与持久化由 A 接线。

/// 一段连续有效播放。activeMs 必须由单调时钟测得，且该段内没有暂停/缓冲。
typedef ViewingEvent = ({
  String id,
  String memberId,
  String profileId,
  String workId,
  String? episodeId,
  String? sessionId,
  int startedAtMs,
  int endedAtMs,
  int activeMs,
  int utcOffsetMinutes,
  String source,
  bool incognito,
});

typedef ViewingDay = ({int year, int month, int day, int activeMs});

typedef ViewingWorkTotal = ({String workId, int activeMs});

class ViewingYearSummary {
  const ViewingYearSummary({
    required this.memberId,
    required this.year,
    required this.totalActiveMs,
    required this.activeDays,
    required this.workTotals,
    required this.firstEventAtMs,
    required this.lastEventAtMs,
    required this.countedEvents,
    required this.excludedIncognito,
    required this.excludedInvalid,
    required this.days,
  });

  final String memberId;
  final int year;
  final int totalActiveMs;
  final int activeDays;
  final List<ViewingWorkTotal> workTotals;
  final int? firstEventAtMs;
  final int? lastEventAtMs;
  final int countedEvents;
  final int excludedIncognito;
  final int excludedInvalid;
  final List<ViewingDay> days;

  int get workCount => workTotals.length;

  bool get isEmpty => totalActiveMs <= 0;
}

abstract final class ViewingStats {
  static const int _dayMs = 86400000;

  /// 按成员、年份汇总。重复事件按 id 去重；无痕与非法记录不计入。
  ///
  /// [allowsWork] 用于儿童档案：受限作品在汇总前剔除，计数与分布不会泄露。
  static ViewingYearSummary summarize({
    required Iterable<ViewingEvent> events,
    required String memberId,
    required int year,
    bool Function(String workId)? allowsWork,
  }) {
    final seen = <String>{};
    final dayTotals = <String, int>{};
    final workTotals = <String, int>{};
    var total = 0;
    var counted = 0;
    var incognito = 0;
    var invalid = 0;
    int? firstAt;
    int? lastAt;

    for (final event in events) {
      if (!seen.add(event.id)) continue; // 重复投递/重复导入只算一次
      if (event.memberId != memberId) continue;
      if (event.incognito) {
        incognito++;
        continue;
      }
      if (allowsWork != null && !allowsWork(event.workId)) continue;
      if (event.activeMs <= 0 ||
          event.startedAtMs <= 0 ||
          event.endedAtMs < event.startedAtMs ||
          event.utcOffsetMinutes.abs() > 14 * 60) {
        invalid++;
        continue;
      }
      counted++;
      firstAt = firstAt == null || event.startedAtMs < firstAt
          ? event.startedAtMs
          : firstAt;
      lastAt = lastAt == null || event.startedAtMs > lastAt
          ? event.startedAtMs
          : lastAt;

      // 把连续有效时长按本地日期切片；偏移固定为事件携带的值。
      final offsetMs = event.utcOffsetMinutes * 60000;
      var cursor = event.startedAtMs;
      var remaining = event.activeMs;
      while (remaining > 0) {
        final local = cursor + offsetMs;
        final dayStartLocal = local - (local % _dayMs);
        final nextLocal = dayStartLocal + _dayMs;
        final slice = remaining < nextLocal - local
            ? remaining
            : nextLocal - local;
        final localDate = DateTime.fromMillisecondsSinceEpoch(
          dayStartLocal,
          isUtc: true,
        );
        final key = '${localDate.year}-${localDate.month}-${localDate.day}';
        if (localDate.year == year) {
          total += slice;
          workTotals[event.workId] = (workTotals[event.workId] ?? 0) + slice;
        }
        dayTotals[key] = (dayTotals[key] ?? 0) + slice;
        cursor += slice;
        remaining -= slice;
      }
    }

    final works = workTotals.entries.toList()
      ..sort((a, b) {
        final byMs = b.value.compareTo(a.value);
        return byMs != 0 ? byMs : a.key.compareTo(b.key);
      });
    final days = <ViewingDay>[];
    for (final entry in dayTotals.entries) {
      final parts = entry.key.split('-');
      final y = int.parse(parts[0]);
      if (y != year) continue;
      days.add((
        year: y,
        month: int.parse(parts[1]),
        day: int.parse(parts[2]),
        activeMs: entry.value,
      ));
    }
    days.sort((a, b) {
      final byMonth = a.month.compareTo(b.month);
      return byMonth != 0 ? byMonth : a.day.compareTo(b.day);
    });

    return ViewingYearSummary(
      memberId: memberId,
      year: year,
      totalActiveMs: total,
      activeDays: days.length,
      workTotals: works
          .map((e) => (workId: e.key, activeMs: e.value))
          .toList(growable: false),
      firstEventAtMs: firstAt,
      lastEventAtMs: lastAt,
      countedEvents: counted,
      excludedIncognito: incognito,
      excludedInvalid: invalid,
      days: days,
    );
  }

  /// 事件中出现过的年份（降序），供年份选择。
  static List<int> years({
    required Iterable<ViewingEvent> events,
    required String memberId,
    bool Function(String workId)? allowsWork,
  }) {
    final seen = <String>{};
    final years = <int>{};
    for (final event in events) {
      if (!seen.add(event.id)) continue;
      if (event.memberId != memberId || event.incognito) continue;
      if (allowsWork != null && !allowsWork(event.workId)) continue;
      if (event.activeMs <= 0 || event.startedAtMs <= 0) continue;
      final offsetMs = event.utcOffsetMinutes * 60000;
      final local = event.startedAtMs + offsetMs;
      final dayStartLocal = local - (local % _dayMs);
      final date = DateTime.fromMillisecondsSinceEpoch(
        dayStartLocal,
        isUtc: true,
      );
      years.add(date.year);
      // 事件跨年时把结束日期对应的年份也算上。
      final endLocal = event.startedAtMs + event.activeMs + offsetMs;
      final endDay = endLocal - (endLocal % _dayMs);
      years.add(DateTime.fromMillisecondsSinceEpoch(endDay, isUtc: true).year);
    }
    final out = years.toList()..sort((a, b) => b.compareTo(a));
    return out;
  }
}

/// 会话计时器：只在 play→pause/buffer/seek/stop 之间累计真实时间。
///
/// - pause / bufferStart 会结清当前段；
/// - seek 本身不加时，但会切断上一段，避免把跳转前后的时间连成一段；
/// - 无痕段直接丢弃，不写事件；
/// - 倍速不参与计算，按墙钟真实时间累计。
class ViewingSessionTracker {
  ViewingSessionTracker({
    required this.memberId,
    required this.profileId,
    required this.workId,
    required this.sessionId,
    required this.monotonicNowMs,
    required this.wallNowMs,
    required this.utcOffsetMinutes,
    this.episodeId,
    this.source = 'player',
    this.eventIdPrefix = 'view',
    bool incognito = false,
    // ignore: prefer_initializing_formals
  }) : _incognito = incognito;

  final String memberId;
  final String profileId;
  final String workId;
  final String? episodeId;
  final String sessionId;
  final int Function() monotonicNowMs;
  final int Function() wallNowMs;
  final int utcOffsetMinutes;
  final String source;
  final String eventIdPrefix;

  final List<ViewingEvent> events = <ViewingEvent>[];
  int _seq = 0;
  bool _running = false;
  bool _incognito;
  int _segmentStartMono = 0;
  int _segmentStartWall = 0;

  bool get isRunning => _running;
  bool get incognito => _incognito;

  void play() {
    if (_running) return;
    _segmentStartMono = monotonicNowMs();
    _segmentStartWall = wallNowMs();
    _running = true;
  }

  void pause() => _flush();

  void bufferStart() => _flush();

  void bufferEnd() {
    if (!_running) play();
  }

  /// 拖动本身不计时，但要把拖动前后的播放切成两段。
  void seek() {
    final wasRunning = _running;
    _flush();
    if (wasRunning) play();
  }

  void setIncognito(bool value) {
    if (_incognito == value) return;
    _flush();
    _incognito = value;
  }

  /// 结束会话并返回本次产生的全部事件（只读快照）。
  List<ViewingEvent> stop() {
    _flush();
    return List<ViewingEvent>.unmodifiable(events);
  }

  void _flush() {
    if (!_running) return;
    _running = false;
    final elapsed = monotonicNowMs() - _segmentStartMono;
    if (elapsed <= 0) return;
    if (_incognito) return; // 无痕播放不留记录
    final endedAt = wallNowMs();
    _seq++;
    events.add((
      id: '$eventIdPrefix:$sessionId:$_seq',
      memberId: memberId,
      profileId: profileId,
      workId: workId,
      episodeId: episodeId,
      sessionId: sessionId,
      startedAtMs: _segmentStartWall,
      endedAtMs: endedAt < _segmentStartWall ? _segmentStartWall : endedAt,
      activeMs: elapsed,
      utcOffsetMinutes: utcOffsetMinutes,
      source: source,
      incognito: false,
    ));
  }
}
