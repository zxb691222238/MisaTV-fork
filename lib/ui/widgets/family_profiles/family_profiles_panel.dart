// 04A 家庭档案面板：切换、创建、编辑与备份入口。
//
// 受控组件：成员列表与当前档案全部来自宿主快照，模块不改写 activeId；
// 所有写入、验证与真实切换都通过 onRequest 交给宿主，界面只反映宿主结果。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../services/family_profiles/family_profile_models.dart';
import '../../../services/family_profiles/family_profile_rules.dart';
import 'family_avatar.dart';
import 'family_focus.dart';
import 'family_member_editor.dart';

class FamilyProfilesPanel extends StatefulWidget {
  const FamilyProfilesPanel({
    super.key,
    required this.members,
    required this.activeId,
    required this.deviceLimits,
    required this.hasGuardianPassword,
    required this.tv,
    required this.onRequest,
  });

  /// 宿主提供的不可变快照；顺序即展示顺序，模块不按名字重排。
  final List<FamilyMember> members;
  final String activeId;
  final FamilyLimits deviceLimits;
  final bool hasGuardianPassword;
  final bool tv;

  /// 宿主重新读取当前档案、计算权限并执行验证后的真实结果。
  final Future<bool> Function(FamilyAction action, FamilyMember target)
  onRequest;

  @override
  State<FamilyProfilesPanel> createState() => _FamilyProfilesPanelState();
}

class _FamilyProfilesPanelState extends State<FamilyProfilesPanel> {
  int _generation = 0;
  final ValueNotifier<int> _generationListenable = ValueNotifier<int>(0);
  String? _pendingKey;
  String? _notice;
  bool _noticeError = false;
  bool _editorOpen = false;

  @override
  void didUpdateWidget(covariant FamilyProfilesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.activeId != widget.activeId ||
        oldWidget.hasGuardianPassword != widget.hasGuardianPassword ||
        oldWidget.deviceLimits != widget.deviceLimits ||
        !listEquals(oldWidget.members, widget.members);
    if (!changed) return;
    _generation++;
    _generationListenable.value = _generation;
    // 旧请求不再代表当前快照：清掉进行中状态，迟到结果由代次比较丢弃。
    _pendingKey = null;
  }

  @override
  void dispose() {
    _generationListenable.dispose();
    super.dispose();
  }

  FamilyMember? get _active {
    for (final member in widget.members) {
      if (member.id == widget.activeId) return member;
    }
    return null;
  }

  bool get _hasDuplicateIds {
    final ids = <String>{};
    for (final member in widget.members) {
      if (!ids.add(member.id)) return true;
    }
    return false;
  }

  bool get _broken => _active == null || _hasDuplicateIds;

  Future<void> _runRequest({
    required FamilyAction action,
    required FamilyMember target,
    required String pendingKey,
    String? successNotice,
    required String failureNotice,
  }) async {
    if (_pendingKey != null) return;
    final generation = _generation;
    setState(() {
      _pendingKey = pendingKey;
      _notice = null;
      _noticeError = false;
    });
    var ok = false;
    try {
      ok = await widget.onRequest(action, target);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    final stale = generation != _generation;
    setState(() {
      if (_pendingKey == pendingKey) _pendingKey = null;
      if (stale) return;
      if (ok) {
        if (successNotice != null) {
          _notice = successNotice;
          _noticeError = false;
        }
      } else {
        _notice = failureNotice;
        _noticeError = true;
      }
    });
  }

  Future<void> _requestSwitch(FamilyMember target) => _runRequest(
    action: FamilyAction.switchMember,
    target: target,
    pendingKey: 'switch:${target.id}',
    failureNotice: '未切换：已取消或未通过家长验证。',
  );

  Future<void> _requestExport(FamilyMember active) => _runRequest(
    action: FamilyAction.exportData,
    target: active,
    pendingKey: 'export',
    failureNotice: '导出未进行：已取消或未通过家长验证。',
  );

  Future<void> _requestImport(FamilyMember active) => _runRequest(
    action: FamilyAction.importData,
    target: active,
    pendingKey: 'import',
    failureNotice: '导入未进行：已取消或未通过家长验证。',
  );

  Future<void> _openEditor({
    required bool creating,
    FamilyMember? initial,
  }) async {
    final active = _active;
    if (_editorOpen || active == null || _broken || active.child) return;
    final seed = creating
        ? (
            id: '',
            name: '',
            avatarKey: familyDefaultAvatarKey,
            child: false,
            isDefault: false,
            maxRating: familyRatingMax,
            allowSearch: true,
            allowDownloads: true,
          )
        : initial;
    if (!creating && seed == null) return;
    _editorOpen = true;
    FamilyMember? saved;
    try {
      saved = await showDialog<FamilyMember>(
        context: context,
        barrierDismissible: false,
        builder: (context) => FamilyMemberEditorDialog(
          creating: creating,
          initial: seed!,
          active: active,
          deviceLimits: widget.deviceLimits,
          hasGuardianPassword: widget.hasGuardianPassword,
          tv: widget.tv,
          generation: _generationListenable,
          onSubmit: (draft) => widget.onRequest(
            creating ? FamilyAction.create : FamilyAction.edit,
            draft,
          ),
        ),
      );
    } finally {
      _editorOpen = false;
    }
    if (!mounted || saved == null) return;
    final name = saved.name;
    setState(() {
      _notice = creating ? '已保存新档案「$name」。' : '已保存「$name」的修改。';
      _noticeError = false;
    });
  }

  String _limitsLine(FamilyMember member) {
    final limits = effectiveFamilyLimits(member, widget.deviceLimits);
    final rating = limits.maxRating >= familyRatingMax
        ? '分级不限'
        : '分级 ≤${limits.maxRating}';
    return '$rating · ${limits.allowSearch ? '可搜索' : '搜索关闭'}'
        ' · ${limits.allowDownloads ? '可下载' : '下载关闭'}';
  }

  bool _deviceStricter(FamilyMember member) {
    final effective = effectiveFamilyLimits(member, widget.deviceLimits);
    final own = (
      maxRating: member.maxRating,
      allowSearch: member.allowSearch,
      allowDownloads: member.allowDownloads,
    );
    if (own.maxRating < familyRatingMin) return true;
    if (own.maxRating > familyRatingMax) return true;
    return effective != own;
  }

  String _shortId(String id) =>
      id.length <= 4 ? id : id.substring(id.length - 4);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = _active;
    final duplicateIds = _hasDuplicateIds;
    final busy = _pendingKey != null;
    final nameCounts = <String, int>{};
    for (final member in widget.members) {
      final key = member.name.trim();
      nameCounts[key] = (nameCounts[key] ?? 0) + 1;
    }

    return Card(
      key: const Key('family-profiles-panel'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.all(widget.tv ? 22 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.family_restroom_rounded,
                  size: widget.tv ? 30 : 24,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '家庭档案',
                        style:
                            (widget.tv
                                    ? theme.textTheme.titleLarge
                                    : theme.textTheme.titleMedium)
                                ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '每位成员的收藏、历史、书签、偏好与本地统计相互独立。',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.62,
                          ),
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (_notice != null) ...[
              const SizedBox(height: 10),
              _FamilyNotice(
                key: const Key('family-panel-notice'),
                message: _notice!,
                isError: _noticeError,
              ),
            ],
            if (duplicateIds) ...[
              const SizedBox(height: 10),
              _FamilyNotice(
                key: const Key('family-panel-error'),
                message: '档案数据异常：存在重复的档案标识，已停用切换与编辑。',
                isError: true,
              ),
            ] else if (active == null) ...[
              const SizedBox(height: 10),
              _FamilyNotice(
                key: const Key('family-panel-error'),
                message: '当前档案无效：找不到活动档案，已停用切换与编辑。',
                isError: true,
              ),
            ],
            if (active != null && !duplicateIds) ...[
              if (!widget.hasGuardianPassword) ...[
                const SizedBox(height: 10),
                _FamilyNotice(
                  key: const Key('family-panel-password-warning'),
                  message: active.child
                      ? '尚未设置家长保护密码。离开儿童档案或放宽限制会要求验证；'
                            '请先设置密码，避免无法离开儿童档案。'
                      : '尚未设置家长保护密码。创建成人档案、放宽限制与导入备份会要求验证，'
                            '请先在内容过滤中设置关闭密码。',
                  isError: false,
                ),
              ],
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 880;
                  final summary = _ActiveSummary(
                    active: active,
                    limitsLine: _limitsLine(active),
                    deviceStricter: _deviceStricter(active),
                    tv: widget.tv,
                  );
                  final actions = _Actions(
                    active: active,
                    busy: busy,
                    tv: widget.tv,
                    onCreate: () => _openEditor(creating: true),
                    onExport: () => _requestExport(active),
                    onImport: () => _requestImport(active),
                  );
                  final list = _MemberList(
                    members: widget.members,
                    activeId: widget.activeId,
                    busy: busy,
                    tv: widget.tv,
                    canEdit: !active.child,
                    limitsLine: _limitsLine,
                    deviceStricter: _deviceStricter,
                    shortId: _shortId,
                    duplicateNames: nameCounts,
                    onSwitch: _requestSwitch,
                    onEdit: (member) =>
                        _openEditor(creating: false, initial: member),
                  );
                  if (wide) {
                    return KeyedSubtree(
                      key: const Key('family-panel-wide'),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: widget.tv ? 360 : 320,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                summary,
                                const SizedBox(height: 14),
                                actions,
                              ],
                            ),
                          ),
                          SizedBox(width: widget.tv ? 24 : 20),
                          Expanded(child: list),
                        ],
                      ),
                    );
                  }
                  return KeyedSubtree(
                    key: const Key('family-panel-narrow'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        summary,
                        const SizedBox(height: 12),
                        actions,
                        const SizedBox(height: 14),
                        list,
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
              Text(
                '收藏、历史、书签、偏好与本地统计属于个人；'
                '设备订阅、网盘账号和下载文件的访问须另外授权。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  height: 1.5,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FamilyNotice extends StatelessWidget {
  const _FamilyNotice({
    super.key,
    required this.message,
    required this.isError,
  });

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = isError ? theme.colorScheme.error : theme.colorScheme.primary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isError ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            size: 17,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.labelSmall?.copyWith(
                color: color,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FamilyBadge extends StatelessWidget {
  const _FamilyBadge({required this.text, this.emphasized = false});

  final String text;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = emphasized
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontSize: 10,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _ActiveSummary extends StatelessWidget {
  const _ActiveSummary({
    required this.active,
    required this.limitsLine,
    required this.deviceStricter,
    required this.tv,
  });

  final FamilyMember active;
  final String limitsLine;
  final bool deviceStricter;
  final bool tv;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('family-active-summary'),
      width: double.infinity,
      padding: EdgeInsets.all(tv ? 16 : 13),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          FamilyAvatarView(
            avatarKey: active.avatarKey,
            child: active.child,
            size: tv ? 58 : 48,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        active.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            (tv
                                    ? theme.textTheme.titleMedium
                                    : theme.textTheme.titleSmall)
                                ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const _FamilyBadge(text: '当前', emphasized: true),
                    if (active.isDefault) ...[
                      const SizedBox(width: 4),
                      const _FamilyBadge(text: '默认'),
                    ],
                    if (active.child) ...[
                      const SizedBox(width: 4),
                      const _FamilyBadge(text: '儿童'),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  limitsLine,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
                if (deviceStricter) ...[
                  const SizedBox(height: 2),
                  Text(
                    '设备限制更严，个人设置不会放宽。',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.active,
    required this.busy,
    required this.tv,
    required this.onCreate,
    required this.onExport,
    required this.onImport,
  });

  final FamilyMember active;
  final bool busy;
  final bool tv;
  final VoidCallback onCreate;
  final VoidCallback onExport;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canCreate = !active.child && !busy;
    final canImport = !active.child && !busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              key: const Key('family-create'),
              onPressed: canCreate ? onCreate : null,
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: const Text('新建档案'),
            ),
            OutlinedButton.icon(
              key: const Key('family-export'),
              onPressed: busy ? null : onExport,
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: Text(active.child ? '导出本档案' : '导出档案备份…'),
            ),
            OutlinedButton.icon(
              key: const Key('family-import'),
              onPressed: canImport ? onImport : null,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('导入备份…'),
            ),
          ],
        ),
        if (active.child) ...[
          const SizedBox(height: 8),
          Text(
            '儿童档案不能创建、编辑或导入档案；需要管理时请切换到家长档案，'
            '切换会要求家长验证。',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              height: 1.5,
            ),
          ),
        ],
      ],
    );
  }
}

class _MemberList extends StatelessWidget {
  const _MemberList({
    required this.members,
    required this.activeId,
    required this.busy,
    required this.tv,
    required this.canEdit,
    required this.limitsLine,
    required this.deviceStricter,
    required this.shortId,
    required this.duplicateNames,
    required this.onSwitch,
    required this.onEdit,
  });

  final List<FamilyMember> members;
  final String activeId;
  final bool busy;
  final bool tv;
  final bool canEdit;
  final String Function(FamilyMember member) limitsLine;
  final bool Function(FamilyMember member) deviceStricter;
  final String Function(String id) shortId;
  final Map<String, int> duplicateNames;
  final ValueChanged<FamilyMember> onSwitch;
  final ValueChanged<FamilyMember> onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var firstSwitchable = -1;
    for (var i = 0; i < members.length; i++) {
      if (members[i].id != activeId) {
        firstSwitchable = i;
        break;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('档案列表', style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        for (var i = 0; i < members.length; i++)
          _MemberTile(
            member: members[i],
            isActive: members[i].id == activeId,
            busy: busy,
            tv: tv,
            autofocus: tv && i == firstSwitchable,
            showNameTag: (duplicateNames[members[i].name.trim()] ?? 0) > 1,
            nameTag: shortId(members[i].id),
            limitsLine: limitsLine(members[i]),
            deviceStricter: deviceStricter(members[i]),
            onSwitch: () => onSwitch(members[i]),
            onEdit: canEdit ? () => onEdit(members[i]) : null,
          ),
      ],
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.member,
    required this.isActive,
    required this.busy,
    required this.tv,
    required this.autofocus,
    required this.showNameTag,
    required this.nameTag,
    required this.limitsLine,
    required this.deviceStricter,
    required this.onSwitch,
    required this.onEdit,
  });

  final FamilyMember member;
  final bool isActive;
  final bool busy;
  final bool tv;
  final bool autofocus;
  final bool showNameTag;
  final String nameTag;
  final String limitsLine;
  final bool deviceStricter;
  final VoidCallback onSwitch;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: FamilyFocusAction(
              key: Key('family-member-${member.id}'),
              autofocus: autofocus,
              onActivate: isActive ? null : onSwitch,
              builder: (context, focused) => AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                padding: EdgeInsets.symmetric(
                  horizontal: tv ? 14 : 11,
                  vertical: tv ? 11 : 9,
                ),
                decoration: BoxDecoration(
                  color: isActive
                      ? theme.colorScheme.primaryContainer.withValues(
                          alpha: 0.5,
                        )
                      : theme.colorScheme.surfaceContainerHigh.withValues(
                          alpha: 0.5,
                        ),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: focused
                        ? theme.colorScheme.primary
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: Row(
                  children: [
                    FamilyAvatarView(
                      avatarKey: member.avatarKey,
                      child: member.child,
                      size: tv ? 48 : 40,
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  member.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (showNameTag) ...[
                                const SizedBox(width: 5),
                                _FamilyBadge(text: '#$nameTag'),
                              ],
                              if (member.isDefault) ...[
                                const SizedBox(width: 4),
                                const _FamilyBadge(text: '默认'),
                              ],
                              if (member.child) ...[
                                const SizedBox(width: 4),
                                const _FamilyBadge(text: '儿童'),
                              ],
                              if (isActive) ...[
                                const SizedBox(width: 4),
                                const _FamilyBadge(
                                  text: '当前',
                                  emphasized: true,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            deviceStricter ? '$limitsLine · 设备更严' : limitsLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.62,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (onEdit != null)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: IconButton(
                key: Key('family-edit-${member.id}'),
                onPressed: busy ? null : onEdit,
                tooltip: '编辑「${member.name}」',
                icon: const Icon(Icons.edit_rounded),
              ),
            ),
        ],
      ),
    );
  }
}
