import 'package:material_ui/material_ui.dart';

import '../../../core/logging/app_log.dart';
import '../../../models/site_config.dart';
import '../../../services/kazumi/kazumi_rule.dart';
import '../../../state/app_state.dart';
import '../../widgets/repo_picker.dart';
import '../../widgets/import_sheet.dart';
import '../immersive_settings_widgets.dart';
import '../immersive_widgets.dart';
import '../tv_assist_page.dart';

/// 「订阅配置」分类：切换 / 删除订阅、订阅历史。
TvGroup subscriptionGroup(AppState app) => TvGroup(
  title: '订阅配置',
  icon: Icons.playlist_add_check_rounded,
  items: [
    TvActionItem(
      icon: Icons.phone_iphone_rounded,
      title: '手机协助',
      hint: '手机扫码后由电视确认连接；手机提交订阅候选，电视本机预览并确认',
      run: (context) => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const TvAssistHostPage())),
    ),
    TvActionItem(
      icon: Icons.add_rounded,
      title: '导入订阅',
      hint: '输入订阅地址、粘贴 JSON 或导入本地配置',
      run: (context) async {
        await showImportConfigSheet(context);
      },
    ),
    TvInfoItem(
      icon: Icons.bookmark_outline_rounded,
      title: '当前订阅',
      value: () => app.activeProfile == null
          ? '未导入'
          : '${app.activeProfile!.name} · ${app.activeProfile!.siteCount} 个站点',
    ),
    TvActionItem(
      icon: Icons.swap_horiz_rounded,
      title: '切换订阅',
      hint: '多仓 / 单仓订阅的可聚焦选择面板',
      enabled: () => app.vodProfiles.length > 1,
      run: (context) => showImmersiveRepoPicker(context),
    ),
    for (final profile in app.vodProfiles)
      TvActionItem(
        icon: Icons.playlist_add_check_rounded,
        title: profile.name,
        hint: profile.url.isEmpty ? '本地导入' : profile.url,
        run: (context) => activateProfileWithFeedback(context, profile.id),
      ),
    if (app.vodProfiles.isNotEmpty)
      TvChoiceItem<String>(
        icon: Icons.delete_outline_rounded,
        title: '删除订阅',
        hint: '选一份订阅删除；删除后需要重新导入',
        read: () => app.vodProfiles.first.id,
        write: (id) async {
          final profile = app.vodProfiles.where((p) => p.id == id).firstOrNull;
          if (profile == null) return;
          await app.removeProfile(id);
        },
        options: [
          for (final profile in app.vodProfiles)
            (label: profile.name, value: profile.id),
        ],
      ),
    if (app.profileHistory.isNotEmpty) ...[
      TvChoiceItem<String>(
        icon: Icons.history_rounded,
        title: '恢复订阅快照',
        hint: '回到之前保存的某个版本',
        read: () => app.profileHistory.first.profileId,
        write: (id) async {
          final snapshot = app.profileHistory
              .where((s) => s.profileId == id)
              .firstOrNull;
          if (snapshot == null) return;
          await app.restoreProfileSnapshot(snapshot);
        },
        options: [
          for (final snapshot in app.profileHistory)
            (
              label: '${snapshot.name} · ${snapshot.siteCount} 站点',
              value: snapshot.profileId,
            ),
        ],
      ),
      TvActionItem(
        icon: Icons.delete_sweep_outlined,
        title: '清空订阅历史',
        destructive: true,
        run: (context) async {
          final ok = await showImmersiveConfirm(
            context,
            title: '清空订阅历史',
            message: '共 ${app.profileHistory.length} 条快照，清空后无法恢复。',
            confirmLabel: '清空',
            destructive: true,
          );
          if (!ok) return;
          await app.clearProfileHistory();
        },
      ),
    ],
  ],
);

/// 「站点」分类：每个站点一行，OK 设为当前。
///
/// 站点可能有上百个，单列长列表靠遥控器上下键走；不做二级编辑（改 API / 搜索
/// 开关那类桌面表单），那部分留在桌面设置页。
TvGroup sitesGroup(AppState app) => TvGroup(
  title: '站点',
  icon: Icons.dns_rounded,
  items: [
    TvInfoItem(
      icon: Icons.check_circle_outline_rounded,
      title: '可用站点',
      value: () =>
          '${app.usableSites.length} / ${app.config?.sites.length ?? 0}',
    ),
    for (final site in app.config?.sites ?? const <SourceBean>[])
      TvActionItem(
        icon: site.key == app.activeSiteKey
            ? Icons.radio_button_checked_rounded
            : Icons.radio_button_unchecked_rounded,
        title: site.displayName,
        hint: site.api.isEmpty ? '无接口地址' : site.api,
        run: (context) => app.setActiveSite(site.key),
      ),
  ],
);

/// 「Kazumi 规则」分类：列表 + 删除 + 从官方仓库导入。
TvGroup kazumiGroup(AppState app) => TvGroup(
  title: 'Kazumi 规则',
  icon: Icons.auto_awesome_rounded,
  items: [
    TvActionItem(
      icon: Icons.cloud_download_outlined,
      title: '导入官方规则',
      hint: '从官方仓库挑选动漫源规则；首页会显示每日新番',
      run: (context) => _importKazumiFromRepo(context, app),
    ),
    for (final rule in app.kazumiRules)
      TvActionItem(
        icon: Icons.auto_awesome_outlined,
        title: rule.name,
        hint: 'v${rule.version} · ${rule.api}',
        destructive: true,
        run: (context) async {
          final ok = await showImmersiveConfirm(
            context,
            title: '删除 Kazumi 规则',
            message: '删除「${rule.name}」后需要重新导入才能使用。',
            confirmLabel: '删除',
            destructive: true,
          );
          if (!ok) return;
          await app.removeKazumiRule(rule.key);
        },
      ),
  ],
);

/// 「直播源」分类：切换当前直播订阅。
TvGroup liveGroup(AppState app) => TvGroup(
  title: '直播源',
  icon: Icons.live_tv_rounded,
  items: [
    TvInfoItem(
      icon: Icons.live_tv_outlined,
      title: '频道数',
      value: () => '${app.lives.length} 条',
    ),
    for (final profile in app.liveProfiles)
      TvActionItem(
        icon: profile.id == app.activeLiveProfileId
            ? Icons.radio_button_checked_rounded
            : Icons.radio_button_unchecked_rounded,
        title: profile.name,
        hint: profile.url.isEmpty ? '本地导入' : profile.url,
        run: (context) => app.setActiveLiveProfile(profile.id),
      ),
  ],
);

/// 「导入诊断」分类：只读。有源被降级或跳过时才出现。
TvGroup? importReportGroup(AppState app) {
  final items = app.activeReport.items.where((e) => e.status != 'OK').toList();
  if (items.isEmpty) return null;
  return TvGroup(
    title: '导入诊断',
    icon: Icons.healing_rounded,
    items: [
      for (final item in items)
        TvInfoItem(
          icon: item.status == 'SKIP'
              ? Icons.remove_circle_outline
              : Icons.warning_amber_rounded,
          title: item.name,
          hint: item.message,
          value: () => item.reason ?? item.status,
        ),
    ],
  );
}

/// 「源审计」分类：批量访问每个源的主页，检查条目 / 分类 / 耗时。
TvGroup auditGroup(AppState app) => TvGroup(
  title: '源审计',
  icon: Icons.manage_search_rounded,
  items: [
    TvActionItem(
      icon: Icons.play_arrow_rounded,
      title: '开始审计',
      hint: '批量访问每个源的主页，检查条目 / 分类 / 耗时',
      enabled: () => !app.auditingSources && app.usableSites.isNotEmpty,
      run: (context) => app.auditSources(),
    ),
    TvInfoItem(
      icon: Icons.fact_check_outlined,
      title: '审计进度',
      value: () => app.auditingSources
          ? '${app.auditDone}/${app.auditTotal}'
          : (app.auditResults.isEmpty
                ? '未审计'
                : '${app.auditResults.where((e) => !e.ok).length} 个异常'),
    ),
  ],
);

/// 「源健康」分类：连续失败的源按 15 分钟 / 2 小时 / 24 小时依次冷却，可手动恢复。
TvGroup sourceHealthGroup(AppState app) => TvGroup(
  title: '源健康',
  icon: Icons.health_and_safety_outlined,
  items: [
    TvInfoItem(
      icon: Icons.timer_off_outlined,
      title: '冷却中的源',
      value: () => '${app.coolingSources.length} 个',
    ),
    for (final row in app.coolingSources)
      TvActionItem(
        icon: Icons.restore_rounded,
        title: row.site.displayName,
        hint: row.record.lastError.isEmpty ? '连续失败' : row.record.lastError,
        run: (context) => app.resetSourceHealthOf(row.site),
      ),
    if (app.coolingSources.isNotEmpty)
      TvActionItem(
        icon: Icons.restart_alt_rounded,
        title: '全部恢复',
        destructive: true,
        run: (context) => app.resetSourceHealth(),
      ),
  ],
);

/// 内容与订阅页的全部分类（诊断为空时不出现）。
List<TvGroup> contentGroups(AppState app) => [
  subscriptionGroup(app),
  sitesGroup(app),
  kazumiGroup(app),
  liveGroup(app),
  ?importReportGroup(app),
  auditGroup(app),
  sourceHealthGroup(app),
];

/// 从官方仓库挑规则导入：索引 → 可聚焦多选面板 → 逐条下载 → 写入。
Future<void> _importKazumiFromRepo(BuildContext context, AppState app) async {
  _snack(context, '正在获取 Kazumi 规则仓库…');
  List<Map<String, dynamic>> index;
  try {
    index = await app.sourceService.kazumi.fetchIndex();
  } catch (e) {
    if (context.mounted) _snack(context, '获取 Kazumi 规则仓库失败：$e');
    return;
  }
  if (!context.mounted) return;
  final installed = {for (final rule in app.kazumiRules) rule.name};
  final picked = await showDialog<Set<String>>(
    context: context,
    builder: (_) => _KazumiPickerDialog(rules: index, installed: installed),
  );
  if (picked == null || picked.isEmpty || !context.mounted) return;
  _snack(context, '正在下载 ${picked.length} 条规则…');
  final results = await Future.wait([
    for (final name in picked) _fetchKazumiRule(app, name),
  ]);
  final rules = <KazumiRule>[];
  var failed = 0;
  for (final rule in results) {
    if (rule == null) {
      failed++;
    } else {
      rules.add(rule);
    }
  }
  final added = await app.importKazumiRules(rules);
  if (!context.mounted) return;
  _snack(
    context,
    failed == 0 ? '已导入 $added 条新规则' : '已导入 $added 条新规则，$failed 条下载失败',
  );
}

Future<KazumiRule?> _fetchKazumiRule(AppState app, String name) async {
  try {
    return KazumiRule.fromJson(await app.sourceService.kazumi.fetchRule(name));
  } catch (e) {
    AppLog.w('kazumi', '规则 $name 下载失败', e);
    return null;
  }
}

/// Kazumi 规则多选面板：每行可聚焦，OK 勾选 / 取消勾选，确定后返回名字集合。
class _KazumiPickerDialog extends StatefulWidget {
  const _KazumiPickerDialog({required this.rules, required this.installed});

  final List<Map<String, dynamic>> rules;
  final Set<String> installed;

  @override
  State<_KazumiPickerDialog> createState() => _KazumiPickerDialogState();
}

class _KazumiPickerDialogState extends State<_KazumiPickerDialog> {
  final Set<String> _picked = <String>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      backgroundColor: theme.colorScheme.surface,
      title: const Text('导入官方规则'),
      content: SizedBox(
        width: 620,
        height: 460,
        child: ListView.builder(
          itemCount: widget.rules.length,
          itemBuilder: (context, index) {
            final name = (widget.rules[index]['name'] ?? '').toString();
            if (name.isEmpty) return const SizedBox.shrink();
            final done = widget.installed.contains(name);
            final selected = _picked.contains(name);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ImmersiveFocusable(
                autofocus: index == 0,
                onTap: () => setState(() {
                  if (selected) {
                    _picked.remove(name);
                  } else {
                    _picked.add(name);
                  }
                }),
                builder: (context, active) => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: active
                        ? theme.colorScheme.primary.withValues(alpha: 0.18)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: active
                          ? theme.colorScheme.primary
                          : Colors.white.withValues(alpha: 0.1),
                      width: active ? 2.5 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        selected
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded,
                        color: selected ? theme.colorScheme.primary : null,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (done)
                        Text(
                          '已安装',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_picked),
          child: Text('导入 ${_picked.length} 条'),
        ),
      ],
    );
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
