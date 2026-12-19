import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import 'immersive_metrics.dart';
import 'immersive_settings_widgets.dart';
import 'settings/group_features.dart';

/// 大屏 / TV 版功能页。
///
/// 桌面版 `FeaturesPage` 是玻璃卡片 + `SwitchListTile` / `ListTile`，大屏上字小、
/// 说明文字一整段挤在一起。这里换成与设置页同一套 [TvItem]：一屏一条大条目，
/// OK 激活，遥控器方向键上下走。
///
/// **默认只展开一个分类**：与设置页一样用顶部分类胶囊切换，其余分类收起 ——
/// 四个分类全部平铺会把一屏塞满，遥控器要按很久才够到后面的条目。
class ImmersiveFeaturesPage extends StatefulWidget {
  const ImmersiveFeaturesPage({super.key});

  @override
  State<ImmersiveFeaturesPage> createState() => _ImmersiveFeaturesPageState();
}

class _ImmersiveFeaturesPageState extends State<ImmersiveFeaturesPage> {
  int _group = 0;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final m = ImmersiveMetrics.of(context);
    // 手机（竖屏 / 横屏）可视高度只有三四百像素：标题缩小、胶囊收成一行横向
    // 滚动，和设置页同一套收紧规则。
    final tight = m.compact || m.short;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final groups = featuresGroups(app);
        final group = groups[_group.clamp(0, groups.length - 1)];
        return Padding(
          padding: EdgeInsets.fromLTRB(m.gutter, m.contentTop, m.gutter, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '功能',
                style:
                    (tight
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.displaySmall)
                        ?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: -1,
                        ),
              ),
              const SizedBox(height: 4),
              Text(
                '这里的功能一次设置、长期生效，状态一眼可见',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.48),
                ),
              ),
              SizedBox(height: tight ? 12 : 18),
              // 分类胶囊：遥控器左右键在胶囊间移动，确定键切换分类。
              if (tight)
                SizedBox(
                  height: 46,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: groups.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, index) => TvCategoryPill(
                      group: groups[index],
                      selected: index == _group,
                      onTap: () => setState(() => _group = index),
                    ),
                  ),
                )
              else
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (var i = 0; i < groups.length; i++)
                      TvCategoryPill(
                        group: groups[i],
                        selected: i == _group,
                        onTap: () => setState(() => _group = i),
                      ),
                  ],
                ),
              SizedBox(height: tight ? 12 : 18),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: group.items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) =>
                      TvItemRow(item: group.items[index]),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
