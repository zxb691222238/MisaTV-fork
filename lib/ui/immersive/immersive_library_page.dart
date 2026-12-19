import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../state/app_state.dart';
import '../pages/follow_center_page.dart';
import '../widgets/library_tabs.dart';
import 'immersive_favorites_page.dart';
import 'immersive_history_page.dart';
import 'immersive_metrics.dart';
import 'immersive_widgets.dart';

/// 沉浸观影 / TV 版的「追片」页：历史与收藏合并成一个 Tab 下的两个分页。
///
/// 与常规版 LibraryPage 的差别只在切换控件：这里用可聚焦的胶囊按钮，
/// 遥控器方向键 + 确定键就能换页，符合大屏的操作习惯。
class ImmersiveLibraryPage extends StatefulWidget {
  const ImmersiveLibraryPage({super.key});

  @override
  State<ImmersiveLibraryPage> createState() => _ImmersiveLibraryPageState();
}

class _ImmersiveLibraryPageState extends State<ImmersiveLibraryPage> {
  LibraryTab _tab = LibraryTab.history;
  late final List<FocusNode> _tabNodes = List<FocusNode>.generate(
    LibraryTab.values.length,
    (i) => FocusNode(debugLabel: 'immersive-library-tab-$i'),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tabNodes[0].requestFocus();
    });
  }

  @override
  void dispose() {
    for (final node in _tabNodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _select(LibraryTab tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
    _tabNodes[tab.index].requestFocus();
    // 只在打开收藏分页时检查更新，避免进追片页就占着源站请求。
    if (tab == LibraryTab.favorites) {
      unawaited(AppScope.of(context).checkFavoriteUpdates());
    }
  }

  /// 分页计数必须与分页内实际可见条目一致，不能泄露受限内容数量。
  List<Widget> _pills(AppState app) {
    final visibleHistory = app.history.where(app.familyAllowsHistory).length;
    final visibleFavorites = app.favorites
        .where(app.familyAllowsFavorite)
        .length;
    return [
      for (final tab in LibraryTab.values)
        Padding(
          padding: const EdgeInsets.only(right: 10),
          child: _LibraryTabPill(
            tab: tab,
            selected: tab == _tab,
            count: switch (tab) {
              LibraryTab.history => visibleHistory,
              LibraryTab.favorites => visibleFavorites,
            },
            focusNode: _tabNodes[tab.index],
            onTap: () => _select(tab),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final m = ImmersiveMetrics.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(m.gutter, m.contentTop, m.gutter, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 手机窄屏（< 720）放不下「追片 + 两个带计数的胶囊」，会横向溢出；
          // 那里改成上下两行，宽屏仍保持标题与胶囊同一行。
          if (m.compact)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '追片',
                  style: theme.textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1,
                  ),
                ),
                const SizedBox(height: 12),
                // 窄屏上两个胶囊加计数可能刚好超出几像素，
                // 用单行横向滚动兜底，而不是靠压缩字号。
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ..._pills(app),
                      TextButton.icon(
                        key: const Key('immersive-open-follow'),
                        onPressed: () => openFollowCenterPage(context),
                        icon: const Icon(Icons.playlist_play_rounded, size: 18),
                        label: const Text('追剧中心'),
                      ),
                    ],
                  ),
                ),
              ],
            )
          else
            Row(
              children: [
                Text(
                  '追片',
                  style: theme.textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1,
                  ),
                ),
                const SizedBox(width: 20),
                // 窗口被拖得很窄时（< 720 的 compact 分支之外，
                // 例如测试或极端缩放下用 800 宽仍可能挤），让胶囊区可收缩，
                // 而不是让整行溢出。
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ..._pills(app),
                        TextButton.icon(
                          key: const Key('immersive-open-follow'),
                          onPressed: () => openFollowCenterPage(context),
                          icon: const Icon(
                            Icons.playlist_play_rounded,
                            size: 18,
                          ),
                          label: const Text('追剧中心'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 20),
          Expanded(
            child: IndexedStack(
              index: _tab.index,
              children: const [
                ImmersiveHistoryPage(embedded: true),
                ImmersiveFavoritesPage(embedded: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 大屏分页胶囊：聚焦时描边 + 高亮，遥控器确定键即切换。
class _LibraryTabPill extends StatelessWidget {
  const _LibraryTabPill({
    required this.tab,
    required this.selected,
    required this.count,
    required this.focusNode,
    required this.onTap,
  });

  final LibraryTab tab;
  final bool selected;
  final int count;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ImmersiveFocusable(
      focusNode: focusNode,
      onTap: onTap,
      builder: (context, active) {
        final color = selected
            ? theme.colorScheme.primary
            : Colors.white.withValues(alpha: active ? 0.96 : 0.58);
        return AnimatedScale(
          scale: active ? 1.045 : 1,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            decoration: BoxDecoration(
              color: selected
                  ? theme.colorScheme.primary.withValues(alpha: 0.16)
                  : (active ? Colors.white.withValues(alpha: 0.10) : null),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: active
                    ? theme.colorScheme.primary.withValues(alpha: 0.72)
                    : Colors.transparent,
                width: active ? 1.5 : 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(tab.icon, size: 18, color: color),
                const SizedBox(width: 8),
                Text(
                  tab.label,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: color,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 7),
                  Text(
                    '$count',
                    key: Key('immersive-library-count-${tab.name}'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: color.withValues(alpha: 0.72),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
