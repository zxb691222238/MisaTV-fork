// 儿童明确许可管理：家长为指定档案、订阅与稳定作品放行未知分级内容。
//
// 受控组件：许可集合由宿主传入，模块只提交草稿；不读 AppState、不写存储。
// 儿童档案本身不能管理许可；家长许可不越过设备限制、可信分级上限、
// 关键词屏蔽或搜索/下载禁用（判定见 familyContentVerdict）。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../services/family_profiles/family_allowances.dart';
import '../../../services/family_profiles/family_profile_models.dart';
import 'family_avatar.dart';

/// 宿主任一可被许可的稳定作品（不含链接、凭据或临时地址）。
typedef FamilyAllowedWorkCandidate = ({
  String workId,
  String title,
  String? subtitle,
});

class FamilyAllowedWorksPanel extends StatefulWidget {
  const FamilyAllowedWorksPanel({
    super.key,
    required this.members,
    required this.activeId,
    required this.profileId,
    required this.book,
    required this.candidates,
    required this.tv,
    required this.onGrant,
    required this.onRevoke,
    this.nowMs,
  });

  final List<FamilyMember> members;
  final String activeId;

  /// 当前订阅作用域；许可只在同一订阅内生效。
  final String profileId;
  final FamilyAllowanceBook book;
  final List<FamilyAllowedWorkCandidate> candidates;
  final bool tv;
  final Future<bool> Function(FamilyAllowance allowance) onGrant;
  final Future<bool> Function(FamilyAllowance allowance) onRevoke;

  /// 测试注入时间；生产不传则使用本机时间。
  final int? nowMs;

  @override
  State<FamilyAllowedWorksPanel> createState() =>
      _FamilyAllowedWorksPanelState();
}

class _FamilyAllowedWorksPanelState extends State<FamilyAllowedWorksPanel> {
  String? _childId;
  String? _pendingKey;
  String? _notice;
  bool _noticeError = false;

  @override
  void initState() {
    super.initState();
    _pickDefaultChild();
  }

  @override
  void didUpdateWidget(covariant FamilyAllowedWorksPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.members, widget.members) ||
        oldWidget.activeId != widget.activeId ||
        oldWidget.profileId != widget.profileId) {
      _pendingKey = null;
      if (!_isChild(_childId)) _pickDefaultChild();
    }
  }

  void _pickDefaultChild() {
    if (_isChild(widget.activeId)) {
      _childId = widget.activeId;
      return;
    }
    for (final member in widget.members) {
      if (member.child) {
        _childId = member.id;
        return;
      }
    }
    _childId = null;
  }

  bool _isChild(String? id) {
    if (id == null) return false;
    for (final member in widget.members) {
      if (member.id == id) return member.child;
    }
    return false;
  }

  FamilyMember? get _active {
    for (final member in widget.members) {
      if (member.id == widget.activeId) return member;
    }
    return null;
  }

  bool get _canManage => _active != null && !_active!.child;

  List<FamilyMember> get _children =>
      widget.members.where((m) => m.child).toList(growable: false);

  List<FamilyAllowance> get _visibleEntries => [
    for (final entry in widget.book.entries)
      if (entry.memberId == _childId && entry.profileId == widget.profileId)
        entry,
  ];

  String _titleOf(String workId) {
    for (final candidate in widget.candidates) {
      if (candidate.workId == workId) return candidate.title;
    }
    return workId;
  }

  Future<void> _run({
    required String pendingKey,
    required Future<bool> Function() action,
    required String success,
    required String failure,
  }) async {
    if (_pendingKey != null) return;
    setState(() {
      _pendingKey = pendingKey;
      _notice = null;
      _noticeError = false;
    });
    var ok = false;
    try {
      ok = await action();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      if (_pendingKey == pendingKey) _pendingKey = null;
      _notice = ok ? success : failure;
      _noticeError = !ok;
    });
  }

  Future<void> _grant(FamilyAllowedWorkCandidate candidate) {
    final childId = _childId;
    if (childId == null) return Future<void>.value();
    final now = widget.nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return _run(
      pendingKey: 'grant:${candidate.workId}',
      action: () => widget.onGrant((
        memberId: childId,
        profileId: widget.profileId,
        workId: candidate.workId,
        grantedAtMs: now,
      )),
      success: '已允许「${candidate.title}」；仅在当前订阅与档案生效。',
      failure: '未允许：已取消或校验未通过。',
    );
  }

  Future<void> _revoke(FamilyAllowance entry) {
    return _run(
      pendingKey: 'revoke:${entry.workId}',
      action: () => widget.onRevoke(entry),
      success: '已撤回「${_titleOf(entry.workId)}」。',
      failure: '未撤回：已取消或校验未通过。',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
      height: 1.5,
    );
    final children = _children;
    final candidates = [
      for (final candidate in widget.candidates)
        if (!widget.book.allows(
          memberId: _childId ?? '',
          profileId: widget.profileId,
          workId: candidate.workId,
        ))
          candidate,
    ];
    return Card(
      key: const Key('family-allowed-works-panel'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.all(widget.tv ? 22 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  Icons.verified_user_rounded,
                  size: widget.tv ? 28 : 23,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '儿童明确许可',
                    style:
                        (widget.tv
                                ? theme.textTheme.titleLarge
                                : theme.textTheme.titleMedium)
                            ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (_pendingKey != null)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '家长许可只对指定儿童档案、当前订阅和稳定作品标识生效；'
              '不能越过设备限制、可信分级上限、关键词屏蔽或搜索/下载禁用。'
              '同名的其他站点或版本不会继承。',
              style: hintStyle,
            ),
            if (!_canManage) ...[
              const SizedBox(height: 10),
              _Notice(
                message: _active == null
                    ? '当前档案无效，无法管理许可。'
                    : '儿童档案不能管理许可；请切换到家长档案后再操作。',
                isError: _active == null,
              ),
            ],
            if (_notice != null) ...[
              const SizedBox(height: 10),
              _Notice(
                key: const Key('family-allow-notice'),
                message: _notice!,
                isError: _noticeError,
              ),
            ],
            if (children.isEmpty) ...[
              const SizedBox(height: 10),
              Text('还没有儿童档案；先创建儿童档案后才能配置许可。', style: hintStyle),
            ] else if (_canManage) ...[
              const SizedBox(height: 12),
              Text('选择儿童档案', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final child in children)
                    ChoiceChip(
                      key: Key('family-allow-child-${child.id}'),
                      selected: _childId == child.id,
                      onSelected: _pendingKey == null
                          ? (_) => setState(() {
                              _childId = child.id;
                              _notice = null;
                            })
                          : null,
                      avatar: FamilyAvatarView(
                        avatarKey: child.avatarKey,
                        child: true,
                        size: 20,
                      ),
                      label: Text(child.name),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text('已允许的作品', style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
              if (_visibleEntries.isEmpty)
                Text('尚未允许任何作品；未知分级内容仍按不可见处理。', style: hintStyle)
              else
                for (final entry in _visibleEntries)
                  _EntryRow(
                    key: Key('family-allow-entry-${entry.workId}'),
                    title: _titleOf(entry.workId),
                    subtitle: '作品标识 ${entry.workId}',
                    trailing: TextButton(
                      key: Key('family-allow-revoke-${entry.workId}'),
                      onPressed: _pendingKey == null
                          ? () => _revoke(entry)
                          : null,
                      child: const Text('撤回'),
                    ),
                  ),
              const Divider(height: 22),
              Text('可添加的作品', style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
              if (candidates.isEmpty)
                Text('没有可添加的作品；许可只接受宿主提供的稳定标识。', style: hintStyle)
              else
                for (final candidate in candidates)
                  _EntryRow(
                    key: Key('family-allow-candidate-${candidate.workId}'),
                    title: candidate.title,
                    subtitle: candidate.subtitle ?? '作品标识 ${candidate.workId}',
                    trailing: FilledButton(
                      key: Key('family-allow-grant-${candidate.workId}'),
                      onPressed: _pendingKey == null
                          ? () => _grant(candidate)
                          : null,
                      child: const Text('允许'),
                    ),
                  ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          trailing,
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.message, this.isError = false});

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
      child: Text(
        message,
        style: theme.textTheme.labelSmall?.copyWith(color: color, height: 1.5),
      ),
    );
  }
}
