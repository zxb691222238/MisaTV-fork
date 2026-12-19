import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../state/app_state.dart';
import 'immersive_metrics.dart';
import 'immersive_settings_widgets.dart';
import 'settings/group_about.dart';
import 'settings/group_appearance.dart';
import 'settings/group_content.dart';
import 'settings/group_data.dart';
import 'settings/group_picture.dart';
import 'settings/group_playback.dart';
import 'settings/group_subtitle.dart';

/// 大屏 / TV 版设置页。
///
/// 桌面设置页（[SettingsPage]）是横向分页 + 可折叠卡片 + 下拉框那套鼠标语言，
/// 遥控器上几乎没法用。这里换成「顶部分类胶囊 + 单列大条目」：每个条目都能聚焦，
/// OK 键激活，值的选择走可聚焦的列表弹窗或左右键步进。
///
/// 分类内容按 [TvGroup] 声明，见 `settings/` 目录；本页只负责导航与渲染。
class ImmersiveSettingsPage extends StatefulWidget {
  const ImmersiveSettingsPage({super.key});

  @override
  State<ImmersiveSettingsPage> createState() => _ImmersiveSettingsPageState();
}

class _ImmersiveSettingsPageState extends State<ImmersiveSettingsPage> {
  int _group = 0;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final m = ImmersiveMetrics.of(context);
    // 监听 AppState：条目里的 read() 每次 build 现算，外层刷新即可同步，
    // 不需要每个条目自己 setState。
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final groups = _groups(app);
        final group = groups[_group.clamp(0, groups.length - 1)];
        // 手机（竖屏 / 横屏）以及 TV 窄而矮的顶栏窗口（如 851×393）可视高度
        // 只有三四百像素：标题缩小、分类胶囊收成一行横向滚动，否则光头部就
        // 占满整屏（TV 定义下曾出现底部 39px 溢出），设置条目一条都看不到。
        // 只在本页按实际可用高度收紧，不改变 ImmersiveMetrics.short 的 TV 语义；
        // 960×540 等使用侧栏的 TV 尺寸仍保留原分类胶囊换行布局。
        final tight =
            m.compact ||
            m.short ||
            (!m.useRail && MediaQuery.sizeOf(context).height < 560);
        return Padding(
          padding: EdgeInsets.fromLTRB(m.gutter, m.contentTop, m.gutter, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '设置',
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
                '所有数据都只存在这台设备上',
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

  List<TvGroup> _groups(AppState app) => [
    ...contentGroups(app),
    appearanceGroup(app),
    interfaceGroup(app),
    playbackGroup(app),
    bufferGroup(app),
    pictureNetworkGroup(app),
    subtitleDanmakuGroup(app),
    driveGroup(app),
    dataGroup(app),
    runtimeGroup(app),
    aboutGroup(app),
  ];
}
