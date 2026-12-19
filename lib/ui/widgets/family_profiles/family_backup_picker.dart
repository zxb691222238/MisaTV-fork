// 04A 备份档案选择：导出选成员、恢复按可信标识。
//
// 边界：
// - 不做文件读写、不调用目录选择器，也不把「已确认」当成备份完成；
// - 旧版无标识备份只能由用户明确选择默认档案，未知/未配对/错成员一律
//   阻断并给出原因，绝不静默套用到默认档案或其他成员；
// - 只展示宿主传入的档案（宿主已按权限过滤）。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../services/family_profiles/family_profile_models.dart';
import 'family_avatar.dart';
import 'family_focus.dart';

class FamilyBackupPicker extends StatefulWidget {
  const FamilyBackupPicker({
    super.key,
    required this.members,
    required this.importing,
    required this.sourceMemberId,
    required this.legacy,
    required this.tv,
    required this.onConfirm,
  });

  /// 宿主允许参与备份的档案（已按当前身份过滤）。
  final List<FamilyMember> members;

  /// true 表示恢复导入，false 表示导出。
  final bool importing;

  /// 导出时作为默认选中项；导入时是备份来源成员标识（可为空=未配对）。
  final String? sourceMemberId;

  /// 是否为旧版无成员标识备份（仅恢复时生效）。
  final bool legacy;
  final bool tv;

  /// 用户明确确认后交给宿主执行；返回值是宿主真实结果。
  final Future<bool> Function(String memberId) onConfirm;

  @override
  State<FamilyBackupPicker> createState() => _FamilyBackupPickerState();
}

class _FamilyBackupPickerState extends State<FamilyBackupPicker> {
  int _generation = 0;
  String? _selectedId;
  bool _pending = false;
  String? _status;
  bool _statusError = false;

  @override
  void initState() {
    super.initState();
    _initSelection();
  }

  @override
  void didUpdateWidget(covariant FamilyBackupPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.importing != widget.importing ||
        oldWidget.legacy != widget.legacy ||
        oldWidget.sourceMemberId != widget.sourceMemberId ||
        !listEquals(oldWidget.members, widget.members);
    if (!changed) return;
    _generation++;
    _pending = false;
    _status = null;
    _statusError = false;
    _initSelection();
  }

  void _initSelection() {
    _selectedId = null;
    if (widget.importing && widget.legacy) {
      // 旧版备份必须由用户明确点选默认档案，不预选。
      return;
    }
    final source = widget.sourceMemberId;
    if (source == null || source.isEmpty) return;
    if (_memberById(source) != null) {
      _selectedId = source;
    }
  }

  FamilyMember? _memberById(String id) {
    for (final member in widget.members) {
      if (member.id == id) return member;
    }
    return null;
  }

  FamilyMember? get _defaultMember {
    for (final member in widget.members) {
      if (member.isDefault) return member;
    }
    return null;
  }

  String _shortId(String id) =>
      id.length <= 4 ? id : id.substring(id.length - 4);

  String? get _blockedReason {
    if (widget.members.isEmpty) return '没有可用档案，无法继续。';
    if (!widget.importing) return null;
    if (widget.legacy) {
      if (_defaultMember == null) {
        return '旧版备份只能恢复到默认档案，但当前没有默认档案，已阻止导入。';
      }
      return null;
    }
    final source = widget.sourceMemberId;
    if (source == null || source.trim().isEmpty) {
      return '备份未携带可识别的档案标识（未配对），已阻止静默导入。';
    }
    if (_memberById(source) == null) {
      return '备份来自未知档案（标识 #${_shortId(source)}），'
          '与当前档案不匹配，已阻止导入。';
    }
    return null;
  }

  List<FamilyMember> get _visibleMembers {
    if (widget.importing && widget.legacy) {
      final partner = _defaultMember;
      return partner == null ? const <FamilyMember>[] : <FamilyMember>[partner];
    }
    return widget.members;
  }

  bool _isSelectable(FamilyMember member) {
    if (_blockedReason != null) return false;
    if (!widget.importing) return true;
    if (widget.legacy) return member.isDefault;
    // 已配对备份只能恢复到备份来源档案；其他成员不可选。
    return member.id == widget.sourceMemberId;
  }

  bool get _confirmEnabled =>
      _selectedId != null && !_pending && _blockedReason == null;

  Future<void> _confirm() async {
    final memberId = _selectedId;
    if (memberId == null || !_confirmEnabled) return;
    final generation = _generation;
    setState(() {
      _pending = true;
      _status = null;
      _statusError = false;
    });
    var ok = false;
    try {
      ok = await widget.onConfirm(memberId);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (generation != _generation) {
      setState(() => _pending = false);
      return;
    }
    setState(() {
      _pending = false;
      _statusError = !ok;
      if (ok) {
        _status = widget.importing
            ? '已提交给主程序；恢复结果以主程序校验与写入为准。'
            : '已提交给主程序；导出结果以主程序写入为准。';
      } else {
        _status = widget.importing ? '未恢复：已取消或未通过校验。' : '未导出：已取消或未通过校验。';
      }
    });
  }

  String _limitsLine(FamilyMember member) {
    final rating = member.maxRating >= familyRatingMax
        ? '分级不限'
        : '分级 ≤${member.maxRating}';
    return '$rating · ${member.allowSearch ? '可搜索' : '搜索关闭'}'
        ' · ${member.allowDownloads ? '可下载' : '下载关闭'}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocked = _blockedReason;
    final members = _visibleMembers;
    var firstSelectable = -1;
    for (var i = 0; i < members.length; i++) {
      if (_isSelectable(members[i])) {
        firstSelectable = i;
        break;
      }
    }
    final hintStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
      height: 1.5,
    );

    return Card(
      key: const Key('family-backup-picker'),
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
                  widget.importing
                      ? Icons.restore_rounded
                      : Icons.backup_rounded,
                  size: widget.tv ? 28 : 23,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.importing ? '恢复档案备份' : '导出档案备份',
                        style:
                            (widget.tv
                                    ? theme.textTheme.titleLarge
                                    : theme.textTheme.titleMedium)
                                ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.importing
                            ? '备份只覆盖明确选中的档案，其他档案不受影响。'
                            : '只导出所选档案的个人数据；设备订阅与网盘账号不在其中。',
                        style: hintStyle,
                      ),
                    ],
                  ),
                ),
                if (_pending)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (widget.importing && widget.legacy) ...[
              const SizedBox(height: 10),
              _PickerNotice(
                message:
                    '旧版备份没有档案标识，只能由你明确选择默认档案，'
                    '不会自动套用到其他成员。',
              ),
            ],
            if (blocked != null) ...[
              const SizedBox(height: 10),
              _PickerNotice(
                key: const Key('family-backup-blocked'),
                message: blocked,
                isError: true,
              ),
            ],
            if (_status != null) ...[
              const SizedBox(height: 10),
              _PickerNotice(
                key: const Key('family-backup-status'),
                message: _status!,
                isError: _statusError,
              ),
            ],
            if (members.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                widget.importing ? '恢复到哪个档案' : '选择要导出的档案',
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < members.length; i++)
                _BackupMemberRow(
                  member: members[i],
                  selected: members[i].id == _selectedId,
                  selectable: _isSelectable(members[i]),
                  autofocus: widget.tv && i == firstSelectable,
                  tv: widget.tv,
                  limitsLine: _limitsLine(members[i]),
                  disabledHint: widget.importing && !widget.legacy
                      ? '备份来源为其他档案，不能作为恢复目标'
                      : '旧版备份只能选择默认档案',
                  onSelect: () => setState(() => _selectedId = members[i].id),
                ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('family-backup-confirm'),
                onPressed: _confirmEnabled ? _confirm : null,
                icon: const Icon(Icons.check_rounded, size: 18),
                label: Text(widget.importing ? '恢复到此档案' : '导出所选档案'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '实际文件读写、校验与写入由主程序执行；本界面不读取目录，'
              '也不把确认视为备份完成。',
              style: hintStyle,
            ),
          ],
        ),
      ),
    );
  }
}

class _PickerNotice extends StatelessWidget {
  const _PickerNotice({super.key, required this.message, this.isError = false});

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
            isError ? Icons.block_rounded : Icons.info_outline_rounded,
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

class _BackupMemberRow extends StatelessWidget {
  const _BackupMemberRow({
    required this.member,
    required this.selected,
    required this.selectable,
    required this.autofocus,
    required this.tv,
    required this.limitsLine,
    required this.disabledHint,
    required this.onSelect,
  });

  final FamilyMember member;
  final bool selected;
  final bool selectable;
  final bool autofocus;
  final bool tv;
  final String limitsLine;
  final String disabledHint;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FamilyFocusAction(
        key: Key('family-backup-member-${member.id}'),
        autofocus: autofocus,
        onActivate: selectable ? onSelect : null,
        builder: (context, focused) => AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: EdgeInsets.symmetric(
            horizontal: tv ? 14 : 11,
            vertical: tv ? 11 : 9,
          ),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.primaryContainer
                : theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? theme.colorScheme.primary
                  : focused
                  ? theme.colorScheme.secondary
                  : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            children: [
              FamilyAvatarView(
                avatarKey: member.avatarKey,
                child: member.child,
                size: tv ? 46 : 38,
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
                        if (member.isDefault) ...[
                          const SizedBox(width: 4),
                          _MiniBadge(text: '默认'),
                        ],
                        if (member.child) ...[
                          const SizedBox(width: 4),
                          _MiniBadge(text: '儿童'),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      selectable ? limitsLine : disabledHint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color:
                            (selectable
                                    ? theme.colorScheme.onSurface
                                    : theme.colorScheme.error)
                                .withValues(alpha: 0.66),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                selectable
                    ? selected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded
                    : Icons.lock_rounded,
                size: 22,
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurface.withValues(alpha: 0.45),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurface.withValues(alpha: 0.6);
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
