/// Weekly calendar view for the follow center.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../services/follow_center/follow_calendar.dart';
import 'follow_format.dart';
import 'follow_theme.dart';
import 'follow_widgets.dart';

/// Weekly calendar: today's update summary, a Monday–Sunday strip, the
/// selected day's available / estimated entries and the "暂无排期" section.
class FollowCalendarView extends StatelessWidget {
  const FollowCalendarView({
    super.key,
    required this.calendar,
    required this.selectedDayKey,
    required this.onSelectDay,
    required this.onPrevWeek,
    required this.onNextWeek,
    required this.onToday,
    required this.onPlayEntry,
    required this.openingWorkId,
  });

  final FollowCalendar calendar;
  final int selectedDayKey;
  final ValueChanged<int> onSelectDay;
  final VoidCallback onPrevWeek;
  final VoidCallback onNextWeek;
  final VoidCallback onToday;
  final ValueChanged<FollowCalendarEntry> onPlayEntry;
  final String? openingWorkId;

  FollowCalendarDay _selectedDay() {
    for (final day in calendar.days) {
      if (followDayKey(day.date) == selectedDayKey) return day;
    }
    return calendar.days.first;
  }

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final selectedDay = _selectedDay();
    final hasAnyData =
        calendar.days.any((day) => day.hasEntries) ||
        calendar.unscheduledWorks.isNotEmpty;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        ui.narrow ? 14 : 24,
        ui.narrow ? 4 : 8,
        ui.narrow ? 14 : 24,
        32,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FollowButton(
                key: const ValueKey<String>('follow-week-prev'),
                label: '上周',
                glyph: FollowGlyph.chevronLeft,
                variant: FollowButtonVariant.secondary,
                dense: true,
                onPressed: onPrevWeek,
              ),
              Text(
                formatFollowWeekRange(calendar.weekStart, calendar.weekEnd),
                style: followTextStyle(
                  size: ui.fs(16),
                  weight: FontWeight.w700,
                  color: p.text,
                  height: 1.3,
                  title: true,
                ),
              ),
              FollowButton(
                key: const ValueKey<String>('follow-week-next'),
                label: '下周',
                glyph: FollowGlyph.chevronRight,
                variant: FollowButtonVariant.secondary,
                dense: true,
                onPressed: onNextWeek,
              ),
              FollowButton(
                key: const ValueKey<String>('follow-week-today'),
                label: '回到本周',
                variant: FollowButtonVariant.ghost,
                dense: true,
                onPressed: calendar.weekOffset == 0 ? null : onToday,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: <Widget>[
              _SummaryCard(
                key: const ValueKey<String>('follow-summary-today'),
                label: '今日更新',
                value: calendar.todayUpdates.length,
                color: p.accent,
              ),
              _SummaryCard(
                key: const ValueKey<String>('follow-summary-unwatched'),
                label: '更新未看',
                value: calendar.todayUnwatched.length,
                color: p.warning,
              ),
              _SummaryCard(
                key: const ValueKey<String>('follow-summary-estimated'),
                label: '今日预计',
                value: calendar.todayEstimated.length,
                color: p.info,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              for (var i = 0; i < calendar.days.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 5),
                Expanded(
                  child: _CalendarDayCell(
                    key: ValueKey<String>('follow-calendar-day-$i'),
                    day: calendar.days[i],
                    selected:
                        followDayKey(calendar.days[i].date) ==
                        followDayKey(selectedDay.date),
                    isToday:
                        followDayKey(calendar.days[i].date) ==
                        followDayKey(calendar.today),
                    onTap: () =>
                        onSelectDay(followDayKey(calendar.days[i].date)),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 18),
          Text(
            formatFollowDayTitle(selectedDay.date),
            style: followTextStyle(
              size: ui.fs(16),
              weight: FontWeight.w700,
              color: p.text,
              height: 1.3,
              title: true,
            ),
          ),
          const SizedBox(height: 10),
          if (selectedDay.entries.isEmpty)
            const _EmptyLine(
              key: ValueKey<String>('follow-calendar-day-empty'),
              text: '当天暂无更新',
            )
          else ...<Widget>[
            if (selectedDay.availableEntries.isNotEmpty) ...<Widget>[
              _SectionLabel(
                label: '已上线',
                color: p.accent,
                glyph: FollowGlyph.checkCircle,
              ),
              const SizedBox(height: 8),
              for (final entry in selectedDay.availableEntries) ...<Widget>[
                _CalendarEntryRow(
                  key: ValueKey<String>(
                    'follow-calendar-entry-${entry.work.id}-${entry.episode.id}',
                  ),
                  entry: entry,
                  playKey: ValueKey<String>(
                    'follow-calendar-play-${entry.work.id}-${entry.episode.id}',
                  ),
                  onPlay: openingWorkId == null
                      ? () => onPlayEntry(entry)
                      : null,
                ),
                const SizedBox(height: 8),
              ],
            ],
            if (selectedDay.pendingEntries.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              _SectionLabel(
                label: '预计 / 待上线',
                color: p.info,
                glyph: FollowGlyph.clock,
              ),
              const SizedBox(height: 8),
              for (final entry in selectedDay.pendingEntries) ...<Widget>[
                _CalendarEntryRow(
                  key: ValueKey<String>(
                    'follow-calendar-entry-${entry.work.id}-${entry.episode.id}',
                  ),
                  entry: entry,
                  playKey: null,
                  onPlay: null,
                ),
                const SizedBox(height: 8),
              ],
            ],
          ],
          if (calendar.unscheduledWorks.isNotEmpty) ...<Widget>[
            const SizedBox(height: 18),
            _SectionLabel(
              label: '暂无排期',
              color: p.textMuted,
              glyph: FollowGlyph.clock,
            ),
            const SizedBox(height: 8),
            for (final item in calendar.unscheduledWorks) ...<Widget>[
              Container(
                key: ValueKey<String>('follow-unscheduled-${item.work.id}'),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: p.surfaceRaised.withValues(alpha: 0.62),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.outline),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        item.work.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: followTextStyle(
                          size: ui.fs(13.5),
                          weight: FontWeight.w600,
                          color: p.text,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      item.hasTrustedEpisodes
                          ? '${item.undatedUnwatchedCount} 集未定档 · 暂无排期'
                          : '暂无排期 · 暂无剧集信息',
                      style: followTextStyle(
                        size: ui.fs(11.5),
                        color: p.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
            ],
          ],
          if (!hasAnyData) ...<Widget>[
            const SizedBox(height: 12),
            Center(
              child: Text(
                '暂无排期',
                style: followTextStyle(
                  size: ui.fs(15),
                  weight: FontWeight.w700,
                  color: p.textMuted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    super.key,
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    return Container(
      constraints: BoxConstraints(minWidth: ui.narrow ? 92 : 116),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.surfaceRaised.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Text(
            '$value',
            style: followTextStyle(
              size: ui.fs(20),
              weight: FontWeight.w800,
              color: color,
              height: 1.1,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: followTextStyle(
              size: ui.fs(12),
              weight: FontWeight.w600,
              color: p.textMuted,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

class _CalendarDayCell extends StatefulWidget {
  const _CalendarDayCell({
    super.key,
    required this.day,
    required this.selected,
    required this.isToday,
    required this.onTap,
  });

  final FollowCalendarDay day;
  final bool selected;
  final bool isToday;
  final VoidCallback onTap;

  @override
  State<_CalendarDayCell> createState() => _CalendarDayCellState();
}

class _CalendarDayCellState extends State<_CalendarDayCell> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final day = widget.day;
    final glow = p.accent.withValues(alpha: p.isDark ? 0.45 : 0.3);
    final count = day.entries.length;
    final bg = widget.selected
        ? p.accentSoft
        : (_hovered
              ? p.surfaceRaised
              : p.surfaceRaised.withValues(alpha: 0.55));
    final border = (widget.selected || _focused) ? p.accent : p.outline;
    return Semantics(
      button: true,
      selected: widget.selected,
      label:
          '${formatFollowMonthDay(day.date)} ${formatFollowWeekday(day.date)}，'
          '$count 条更新${widget.isToday ? '，今天' : ''}',
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        onShowHoverHighlight: (value) {
          if (_hovered != value) setState(() => _hovered = value);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: 2,
              vertical: ui.tv ? 10 : 8,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: border,
                width: (widget.selected || _focused) ? 2.0 : 1.1,
              ),
              boxShadow: _focused
                  ? <BoxShadow>[
                      BoxShadow(color: glow, blurRadius: 8, spreadRadius: 1),
                    ]
                  : null,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  formatFollowWeekday(day.date),
                  maxLines: 1,
                  style: followTextStyle(
                    size: ui.fs(10.5),
                    weight: FontWeight.w600,
                    color: widget.isToday ? p.accent : p.textMuted,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${day.date.day}',
                  style: followTextStyle(
                    size: ui.fs(16),
                    weight: FontWeight.w800,
                    color: widget.selected ? p.accent : p.text,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  count > 0 ? '$count 条' : '—',
                  maxLines: 1,
                  style: followTextStyle(
                    size: ui.fs(10),
                    weight: FontWeight.w600,
                    color: count > 0 ? p.accent : p.textFaint,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CalendarEntryRow extends StatelessWidget {
  const _CalendarEntryRow({
    super.key,
    required this.entry,
    required this.playKey,
    required this.onPlay,
  });

  final FollowCalendarEntry entry;
  final Key? playKey;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final episode = entry.episode;
    final badges = <Widget>[
      if (entry.isNew)
        FollowBadge(label: '上新', color: p.accent, icon: FollowGlyph.plus),
      if (entry.bucket != FollowScheduleBucket.available)
        FollowBadge(
          label: entry.bucketLabel,
          color: entry.bucket == FollowScheduleBucket.estimated
              ? p.warning
              : p.info,
        ),
      if (entry.watched)
        FollowBadge(label: '已看', color: p.textMuted)
      else
        FollowBadge(label: '未看', color: p.warning),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: p.surfaceRaised.withValues(alpha: 0.82),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.outline),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 4,
            height: 34,
            decoration: BoxDecoration(
              color: entry.available ? p.accent : p.info,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  entry.work.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: followTextStyle(
                    size: ui.fs(14),
                    weight: FontWeight.w700,
                    color: p.text,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      '${episode.label} · ${formatFollowClock(entry.scheduledLocal)}',
                      style: followTextStyle(
                        size: ui.fs(12),
                        weight: FontWeight.w500,
                        color: p.textMuted,
                        height: 1.3,
                      ),
                    ),
                    ...badges,
                  ],
                ),
              ],
            ),
          ),
          if (playKey != null) ...<Widget>[
            const SizedBox(width: 10),
            FollowButton(
              key: playKey,
              label: '播放',
              glyph: FollowGlyph.play,
              variant: FollowButtonVariant.primary,
              dense: true,
              onPressed: onPlay,
            ),
          ],
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.label,
    required this.color,
    required this.glyph,
  });

  final String label;
  final Color color;
  final FollowGlyph glyph;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FollowGlyphView(glyph: glyph, color: color, size: 15),
        const SizedBox(width: 6),
        Text(
          label,
          style: followTextStyle(
            size: ui.fs(13),
            weight: FontWeight.w700,
            color: color,
            height: 1.3,
          ),
        ),
      ],
    );
  }
}

class _EmptyLine extends StatelessWidget {
  const _EmptyLine({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      decoration: BoxDecoration(
        color: p.surfaceRaised.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.outline),
      ),
      child: Text(
        text,
        style: followTextStyle(
          size: ui.fs(12.5),
          weight: FontWeight.w500,
          color: p.textMuted,
        ),
      ),
    );
  }
}
