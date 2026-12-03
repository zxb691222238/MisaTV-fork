import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../widgets/library_tabs.dart';
import 'favorites_page.dart';
import 'history_page.dart';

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

  @override
  void initState() {
    super.initState();
    // 进页时静默检查一次收藏更新（AppState 内部 30 分钟节流）。
    // 原来挂在「收藏」这个导航项被点开时，合并后进追片页就要检查：
    // 收藏分页可能不是当前分页，但更新提示本身属于整页的信息。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(AppScope.of(context).checkFavoriteUpdates());
    });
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
                      LibraryTab.history: app.history.length,
                      LibraryTab.favorites: app.favorites.length,
                    },
                    onChanged: (tab) => setState(() => _tab = tab),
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
