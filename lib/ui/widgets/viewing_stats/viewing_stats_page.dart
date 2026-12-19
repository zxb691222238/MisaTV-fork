// 04C 年度观看报告页：真实可打开的界面，数据来自 A 采集的观看事件。
//
// 只展示实际播放时长、观看天数、作品数与有依据的分布；不把进度心跳、
// 历史同步或片长反推当成观看时长。受限作品在汇总前由 allowsWork 剔除，
// 计数、标题、海报与分布都不会泄露。
import 'package:flutter/material.dart';

import '../../../services/viewing_stats/viewing_stats.dart';

String formatViewingDuration(int ms) {
  final seconds = ms ~/ 1000;
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final rest = seconds % 60;
  if (hours > 0) return '$hours 小时 $minutes 分';
  if (minutes > 0) return '$minutes 分 $rest 秒';
  return '$rest 秒';
}

class ViewingStatsPage extends StatefulWidget {
  const ViewingStatsPage({
    super.key,
    required this.events,
    required this.memberId,
    required this.workTitle,
    required this.allowsWork,
    required this.nowMs,
    required this.utcOffsetMinutes,
    this.tv = false,
    this.initialYear,
  });

  final List<ViewingEvent> events;
  final String memberId;
  final String Function(String workId) workTitle;

  /// 家庭内容权限：返回 false 的作品在汇总前剔除。
  final bool Function(String workId) allowsWork;
  final int nowMs;
  final int utcOffsetMinutes;
  final bool tv;
  final int? initialYear;

  @override
  State<ViewingStatsPage> createState() => _ViewingStatsPageState();
}

class _ViewingStatsPageState extends State<ViewingStatsPage> {
  int? _year;

  List<ViewingEvent> get _permitted => [
    for (final event in widget.events)
      if (widget.allowsWork(event.workId)) event,
  ];

  List<int> get _years => ViewingStats.years(
    events: _permitted,
    memberId: widget.memberId,
    allowsWork: widget.allowsWork,
  );

  bool get _hasAnyMemberEvent =>
      widget.events.any((event) => event.memberId == widget.memberId);

  bool get _hasIncognitoEvent => widget.events.any(
    (event) => event.memberId == widget.memberId && event.incognito,
  );

  @override
  void initState() {
    super.initState();
    _year = widget.initialYear;
  }

  @override
  void didUpdateWidget(covariant ViewingStatsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.memberId != widget.memberId) {
      _year = widget.initialYear;
    }
  }

  int _resolveYear(List<int> years) {
    if (years.isEmpty) {
      return widget.initialYear ??
          DateTime.fromMillisecondsSinceEpoch(
            widget.nowMs + widget.utcOffsetMinutes * 60000,
            isUtc: true,
          ).year;
    }
    final picked = _year;
    if (picked != null && years.contains(picked)) return picked;
    return years.first;
  }

  String _dateLabel(int epochMs) {
    final local = DateTime.fromMillisecondsSinceEpoch(
      epochMs + widget.utcOffsetMinutes * 60000,
      isUtc: true,
    );
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final years = _years;
    final year = _resolveYear(years);
    final summary = ViewingStats.summarize(
      events: _permitted,
      memberId: widget.memberId,
      year: year,
      allowsWork: widget.allowsWork,
    );
    final hintStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
      height: 1.5,
    );
    final pad = widget.tv ? 24.0 : 16.0;

    return Scaffold(
      key: const Key('viewing-stats-page'),
      appBar: AppBar(title: const Text('年度观看报告')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: ListView(
              padding: EdgeInsets.all(pad),
              children: [
                Text('统计口径', style: theme.textTheme.labelLarge),
                const SizedBox(height: 4),
                Text(
                  '只统计实际播放经过的时间（单调时钟）；暂停、缓冲、拖动本身、'
                  '闲置与无痕不计入，倍速按真实时间计。旧历史不足时不按片长或'
                  '最后位置反推全年。',
                  style: hintStyle,
                ),
                const SizedBox(height: 14),
                if (!_hasAnyMemberEvent)
                  _EmptyCard(
                    key: const Key('viewing-stats-empty'),
                    title: '暂无观看记录',
                    message: '开始播放后，实际观看时间会按本地日期计入这里。',
                  )
                else if (summary.countedEvents == 0 && _hasIncognitoEvent)
                  _EmptyCard(
                    key: const Key('viewing-stats-incognito'),
                    title: '无痕播放不留记录',
                    message: '无痕会话的观看时间不会被统计，也不会出现在报告中。',
                  )
                else ...[
                  if (years.isNotEmpty) ...[
                    Text('年份', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final option in years)
                          ChoiceChip(
                            key: Key('viewing-stats-year-$option'),
                            selected: option == year,
                            onSelected: (_) => setState(() => _year = option),
                            label: Text('$option 年'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: _MetricCard(
                          key: const Key('viewing-stats-total'),
                          label: '实际观看',
                          value: formatViewingDuration(summary.totalActiveMs),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _MetricCard(
                          key: const Key('viewing-stats-days'),
                          label: '观看天数',
                          value: '${summary.activeDays} 天',
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _MetricCard(
                          key: const Key('viewing-stats-works'),
                          label: '作品数',
                          value: '${summary.workCount} 部',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    summary.firstEventAtMs == null
                        ? '统计起点：该年份没有可计入的事件'
                        : '统计起点：${_dateLabel(summary.firstEventAtMs!)}'
                              ' · 已计入 ${summary.countedEvents} 段有效播放',
                    style: hintStyle,
                  ),
                  if (summary.totalActiveMs > 0 &&
                      summary.totalActiveMs < 60000) ...[
                    const SizedBox(height: 4),
                    Text(
                      '记录不足 1 分钟，分布仅供参考。',
                      key: const Key('viewing-stats-insufficient'),
                      style: hintStyle,
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (summary.workTotals.isEmpty)
                    _EmptyCard(
                      key: const Key('viewing-stats-year-empty'),
                      title: '该年份没有可统计的记录',
                      message: '换一个年份，或继续观看后刷新。',
                    )
                  else ...[
                    Text('观看分布', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 8),
                    for (final work in summary.workTotals.take(8))
                      _WorkBar(
                        key: Key('viewing-stats-work-${work.workId}'),
                        title: widget.workTitle(work.workId),
                        activeMs: work.activeMs,
                        maxMs: summary.workTotals.first.activeMs,
                      ),
                    if (summary.workTotals.length > 8)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '另有 ${summary.workTotals.length - 8} 部作品',
                          style: hintStyle,
                        ),
                      ),
                  ],
                  if (summary.excludedIncognito > 0) ...[
                    const SizedBox(height: 10),
                    Text(
                      '已排除 ${summary.excludedIncognito} 段无痕播放；'
                      '${summary.excludedInvalid} 条记录因数据不完整未计入。',
                      key: const Key('viewing-stats-excluded'),
                      style: hintStyle,
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: theme.textTheme.titleMedium),
          const SizedBox(height: 3),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({super.key, required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            message,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _WorkBar extends StatelessWidget {
  const _WorkBar({
    super.key,
    required this.title,
    required this.activeMs,
    required this.maxMs,
  });

  final String title;
  final int activeMs;
  final int maxMs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ratio = maxMs <= 0 ? 0.0 : (activeMs / maxMs).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatViewingDuration(activeMs),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 6,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }
}
