import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/site_config.dart';

/// 常规版：底部弹层里快速切换多仓子仓 / 单仓订阅。
Future<void> showRepoPicker(
  BuildContext context, {
  String? initialDepotId,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _RepoPickerSheet(initialDepotId: initialDepotId),
  );
}

/// 沉浸 / TV 版：大屏居中面板，卡片可聚焦，方向键 + 确定键切换。
Future<void> showImmersiveRepoPicker(
  BuildContext context, {
  String? initialDepotId,
}) async {
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.72),
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 40),
      backgroundColor: Theme.of(ctx).colorScheme.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980, maxHeight: 680),
        child: _RepoPickerPanel(large: true, initialDepotId: initialDepotId),
      ),
    ),
  );
}

/// 切换订阅并兜底错误：懒加载子仓可能拉取失败，不能把异常抛给芯片回调。
Future<void> activateProfileWithFeedback(
  BuildContext context,
  String id,
) async {
  final app = AppScope.of(context);
  try {
    await app.activateProfile(id);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('切换失败：$e')));
    }
  }
}

class _RepoPickerSheet extends StatelessWidget {
  const _RepoPickerSheet({this.initialDepotId});

  final String? initialDepotId;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 560),
        child: _RepoPickerPanel(initialDepotId: initialDepotId),
      ),
    );
  }
}

class _RepoPickerPanel extends StatefulWidget {
  const _RepoPickerPanel({this.large = false, this.initialDepotId});

  final bool large;
  final String? initialDepotId;

  @override
  State<_RepoPickerPanel> createState() => _RepoPickerPanelState();
}

class _RepoPickerPanelState extends State<_RepoPickerPanel> {
  String? _busyProfileId;
  String? _busyDepotId;

  Future<void> _select(ConfigProfile profile) async {
    if (_busyProfileId != null) return;
    setState(() => _busyProfileId = profile.id);
    final app = AppScope.of(context);
    try {
      await app.activateProfile(profile.id);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('切换失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _busyProfileId = null);
    }
  }

  Future<void> _refreshDepot(ConfigDepotGroup group) async {
    if (_busyDepotId != null) return;
    setState(() => _busyDepotId = group.id);
    final app = AppScope.of(context);
    try {
      await app.refreshDepot(group.id);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已刷新多仓「${group.name}」')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('刷新多仓失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _busyDepotId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final groups = app.depotGroups;
    final standalone = app.standaloneVodProfiles;
    final large = widget.large;
    final titleStyle = large
        ? theme.textTheme.headlineSmall
        : theme.textTheme.titleLarge;

    return FocusTraversalGroup(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          large ? 28 : 20,
          large ? 24 : 16,
          large ? 28 : 20,
          large ? 24 : 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    large ? '切换仓库 / 订阅' : '选择订阅',
                    style: titleStyle?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                if (large)
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            SizedBox(height: large ? 8 : 4),
            Text(
              '多仓只加载当前子仓；其余子仓切换时才拉取，不会合并全部站点。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
              ),
            ),
            SizedBox(height: large ? 18 : 12),
            Flexible(
              child: groups.isEmpty && standalone.isEmpty
                  ? Center(
                      child: Text(
                        '还没有订阅，请先导入配置',
                        style: theme.textTheme.bodyMedium,
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        for (final group in groups) ...[
                          _GroupHeader(
                            group: group,
                            large: large,
                            busy: _busyDepotId == group.id,
                            onRefresh: group.url.isEmpty
                                ? null
                                : () => _refreshDepot(group),
                          ),
                          for (final child in group.children)
                            _ProfileOption(
                              profile: child,
                              active: app.activeProfileId == child.id,
                              large: large,
                              busy: _busyProfileId == child.id,
                              onTap: () => _select(child),
                            ),
                          SizedBox(height: large ? 14 : 8),
                        ],
                        if (standalone.isNotEmpty) ...[
                          _SectionLabel(text: '单仓订阅', large: large),
                          for (final profile in standalone)
                            _ProfileOption(
                              profile: profile,
                              active: app.activeProfileId == profile.id,
                              large: large,
                              busy: _busyProfileId == profile.id,
                              onTap: () => _select(profile),
                            ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.text, required this.large});

  final String text;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: large ? 10 : 6, top: large ? 4 : 0),
      child: Text(
        text,
        style:
            (large ? theme.textTheme.titleMedium : theme.textTheme.labelMedium)
                ?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
                ),
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.group,
    required this.large,
    required this.busy,
    this.onRefresh,
  });

  final ConfigDepotGroup group;
  final bool large;
  final bool busy;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: large ? 10 : 6),
      child: Row(
        children: [
          Icon(
            Icons.account_tree_rounded,
            size: large ? 26 : 20,
            color: theme.colorScheme.primary,
          ),
          SizedBox(width: large ? 12 : 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  group.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (large
                              ? theme.textTheme.titleLarge
                              : theme.textTheme.titleSmall)
                          ?.copyWith(fontWeight: FontWeight.w800),
                ),
                Text(
                  '${group.children.length} 个子仓 · ${group.loadedCount} 已加载',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.60),
                  ),
                ),
              ],
            ),
          ),
          if (busy)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (onRefresh != null)
            IconButton(
              tooltip: '刷新仓库列表',
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
    );
  }
}

class _ProfileOption extends StatelessWidget {
  const _ProfileOption({
    required this.profile,
    required this.active,
    required this.large,
    required this.busy,
    required this.onTap,
  });

  final ConfigProfile profile;
  final bool active;
  final bool large;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = profile.isLazy
        ? '未加载 · 切换时拉取'
        : '${profile.siteCount} 站点 · ${profile.liveCount} 直播';
    return Padding(
      padding: EdgeInsets.only(bottom: large ? 10 : 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(large ? 18 : 14),
        onTap: busy ? null : onTap,
        autofocus: large && active,
        focusColor: theme.colorScheme.primary.withValues(alpha: 0.18),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: large ? 20 : 14,
            vertical: large ? 18 : 12,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(large ? 18 : 14),
            color: active
                ? theme.colorScheme.primary.withValues(alpha: 0.12)
                : null,
            border: Border.all(
              color: active
                  ? theme.colorScheme.primary.withValues(alpha: 0.55)
                  : theme.dividerColor,
            ),
          ),
          child: Row(
            children: [
              Icon(
                active
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: large ? 26 : 20,
                color: active ? theme.colorScheme.primary : theme.disabledColor,
              ),
              SizedBox(width: large ? 16 : 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (large
                                  ? theme.textTheme.titleMedium
                                  : theme.textTheme.titleSmall)
                              ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: profile.isLazy ? 0.50 : 0.66,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (busy)
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (active)
                Icon(
                  Icons.check_rounded,
                  size: large ? 26 : 20,
                  color: theme.colorScheme.primary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
