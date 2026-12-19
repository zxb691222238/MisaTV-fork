import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../widgets/library_tabs.dart';
import 'favorites_page.dart';
import 'follow_center_page.dart';
import 'history_page.dart';
import 'viewing_stats_host_page.dart';

/// 追片：把原本分开的「历史」与「收藏」合并成一个底部导航页。
///
/// 两者本来就是同一件事的两面 —— 历史是「看过的」，收藏是「想看的」；
/// 拆成两个 Tab 时用户要在底部横条上二选一，合并后同一屏内一键切换。
///
/// 用 [IndexedStack] 而不是按需构建：两个分页都要读 AppState 的列表，
/// 切换时保留各自的滚动位置与搜索框内容，来回点不会重置状态。
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  LibraryTab _tab = LibraryTab.history;

  void _select(LibraryTab tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
    // 只在真正打开「收藏」时静默检查更新：进入追片页就查会在后台占着
    // 源站 / 详情请求，用户马上点历史时会被拖慢。
    if (tab == LibraryTab.favorites) {
      unawaited(AppScope.of(context).checkFavoriteUpdates());
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 720;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                narrow ? 18 : 28,
                8,
                narrow ? 18 : 28,
                6,
              ),
              child: Row(
                children: [
                  Text(
                    '追片',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontSize: 26,
                    ),
                  ),
                  const SizedBox(width: 14),
                  LibrarySegmentedTabs(
                    value: _tab,
                    counts: {
                      LibraryTab.history: app.history
                          .where(app.familyAllowsHistory)
                          .length,
                      LibraryTab.favorites: app.favorites
                          .where(app.familyAllowsFavorite)
                          .length,
                    },
                    onChanged: _select,
                  ),
                  const Spacer(),
                  TextButton.icon(
                    key: const Key('library-open-viewing-stats'),
                    onPressed: () => openViewingStatsPage(context),
                    icon: const Icon(Icons.insights_rounded, size: 18),
                    label: const Text('年度报告'),
                  ),
                  TextButton.icon(
                    key: const Key('library-open-follow'),
                    onPressed: () => openFollowCenterPage(context),
                    icon: const Icon(Icons.playlist_play_rounded, size: 18),
                    label: const Text('追剧中心'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _tab == LibraryTab.history ? 0 : 1,
                children: const [
                  HistoryPage(embedded: true),
                  FavoritesPage(embedded: true),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
