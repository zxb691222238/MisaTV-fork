import 'package:material_ui/material_ui.dart';

/// 追片页的两个分页。
///
/// 「历史」与「收藏」原本是两个独立的底部导航 Tab。合并后它们成为同一个
/// 页面下的两个分页：常规外壳与沉浸外壳共用这里的枚举与顺序，避免两边
/// 各写一份下标映射后失调。
enum LibraryTab {
  /// 观看历史：播放过什么、看到第几集。
  history,

  /// 收藏：想看 / 在追的片单。
  favorites,
}

extension LibraryTabLabel on LibraryTab {
  String get label => switch (this) {
    LibraryTab.history => '历史',
    LibraryTab.favorites => '收藏',
  };

  IconData get icon => switch (this) {
    LibraryTab.history => Icons.history_rounded,
    LibraryTab.favorites => Icons.favorite_rounded,
  };
}

/// 常规界面（非沉浸）的分段切换控件。
///
/// 刻意不复用 Material 的 TabBar：本项目其余界面都是自绘的玻璃拟态，
/// TabBar 的指示条与主题色对不上，还会额外引入一个 TabController 的生命
/// 周期要维护。这里只用一个受控的分段条，状态由外层页面持有。
class LibrarySegmentedTabs extends StatelessWidget {
  const LibrarySegmentedTabs({
    super.key,
    required this.value,
    required this.onChanged,
    this.counts = const {},
  });

  final LibraryTab value;
  final ValueChanged<LibraryTab> onChanged;

  /// 每个分页右侧的计数（历史条数 / 收藏部数）；为 null 或 0 时不显示。
  final Map<LibraryTab, int> counts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final tab in LibraryTab.values)
            _Segment(
              tab: tab,
              selected: tab == value,
              count: counts[tab] ?? 0,
              onTap: () => onChanged(tab),
            ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.tab,
    required this.selected,
    required this.count,
    required this.onTap,
  });

  final LibraryTab tab;
  final bool selected;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = selected
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurface.withValues(alpha: 0.66);
    return InkWell(
      borderRadius: BorderRadius.circular(11),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primary.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(tab.icon, size: 17, color: color),
            const SizedBox(width: 7),
            Text(
              tab.label,
              style: theme.textTheme.labelLarge?.copyWith(
                color: color,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            if (count > 0) ...[
              const SizedBox(width: 6),
              Text(
                '$count',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: color.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
