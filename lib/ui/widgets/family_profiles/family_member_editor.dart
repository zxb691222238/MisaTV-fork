// 04A 新建 / 编辑档案对话框。
//
// 只产出草稿记录，保存通过宿主 onRequest；本模块不写存储、不保存密码、
// 不进行真实档案切换。保存中锁定重复提交；取消或拒绝不改变当前成员。
import 'package:flutter/material.dart';

import '../../../services/family_profiles/family_profile_models.dart';
import '../../../services/family_profiles/family_profile_rules.dart';
import 'family_avatar.dart';
import 'family_focus.dart';

class FamilyMemberEditorDialog extends StatefulWidget {
  const FamilyMemberEditorDialog({
    super.key,
    required this.creating,
    required this.initial,
    required this.active,
    required this.deviceLimits,
    required this.hasGuardianPassword,
    required this.tv,
    required this.generation,
    required this.onSubmit,
  });

  final bool creating;
  final FamilyMember initial;
  final FamilyMember active;
  final FamilyLimits deviceLimits;
  final bool hasGuardianPassword;
  final bool tv;

  /// 宿主快照代次：变化时丢弃本对话框与迟到保存结果。
  final ValueNotifier<int> generation;

  final Future<bool> Function(FamilyMember draft) onSubmit;

  @override
  State<FamilyMemberEditorDialog> createState() =>
      _FamilyMemberEditorDialogState();
}

class _FamilyMemberEditorDialogState extends State<FamilyMemberEditorDialog> {
  late final TextEditingController _nameController;
  late String _avatarKey;
  late bool _child;
  late int _maxRating;
  late bool _allowSearch;
  late bool _allowDownloads;

  bool _saving = false;
  bool _closed = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initial.name);
    _avatarKey = widget.initial.avatarKey;
    _child = widget.initial.child;
    _maxRating = widget.initial.maxRating;
    _allowSearch = widget.initial.allowSearch;
    _allowDownloads = widget.initial.allowDownloads;
    widget.generation.addListener(_onGenerationChanged);
  }

  @override
  void dispose() {
    widget.generation.removeListener(_onGenerationChanged);
    _nameController.dispose();
    super.dispose();
  }

  /// 宿主刷新了档案快照：关闭可能已过期的对话框，迟到结果不再展示。
  void _onGenerationChanged() {
    if (_closed) return;
    _closed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });
  }

  FamilyMember _draft({String? nameOverride}) {
    final name = (nameOverride ?? _nameController.text).trim();
    return (
      id: widget.creating ? '' : widget.initial.id,
      name: name,
      avatarKey: _avatarKey,
      child: _child,
      isDefault: widget.creating ? false : widget.initial.isDefault,
      maxRating: _maxRating,
      allowSearch: _allowSearch,
      allowDownloads: _allowDownloads,
    );
  }

  FamilyAccess _accessFor(FamilyMember draft) => familyAccess(
    active: widget.active,
    target: draft,
    action: widget.creating ? FamilyAction.create : FamilyAction.edit,
    previous: widget.creating ? null : widget.initial,
  );

  /// 只为提示计算的草稿：名称为空时用占位名，避免把「还没输入」显示成无权。
  FamilyMember _draftForHint() {
    final name = _nameController.text.trim();
    return _draft(nameOverride: name.isEmpty ? '未命名' : name);
  }

  void _setChild(bool value) {
    setState(() {
      _child = value;
      // 切换为儿童档案时套用保守预设；切回成人时恢复默认不限。
      // 已有儿童档案不改开关时保留原限制。
      if (value) {
        _maxRating = 12;
        _allowSearch = false;
        _allowDownloads = false;
      } else {
        _maxRating = familyRatingMax;
        _allowSearch = true;
        _allowDownloads = true;
      }
      _error = '';
    });
  }

  Future<void> _save() async {
    if (_saving || _closed) return;
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入档案名称。');
      return;
    }
    if (name.length > 24) {
      setState(() => _error = '档案名称最多 24 个字符。');
      return;
    }
    final draft = _draft();
    if (_accessFor(draft) == FamilyAccess.deny) {
      setState(() => _error = '当前档案状态不允许本次保存，请刷新后重试。');
      return;
    }
    final generation = widget.generation.value;
    setState(() {
      _saving = true;
      _error = '';
    });
    var ok = false;
    try {
      ok = await widget.onSubmit(draft);
    } catch (_) {
      ok = false;
    }
    if (!mounted || _closed) return;
    if (widget.generation.value != generation) {
      _closed = true;
      Navigator.of(context).pop();
      return;
    }
    if (ok) {
      _closed = true;
      Navigator.of(context).pop(draft);
      return;
    }
    setState(() {
      _saving = false;
      _error = '未保存：已取消或未通过家长验证，档案未改变。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
      height: 1.5,
    );
    final draft = _draftForHint();
    final access = _accessFor(draft);
    final effective = effectiveFamilyLimits(draft, widget.deviceLimits);
    final canSubmit = !_saving && access != FamilyAccess.deny;

    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        key: const Key('family-editor'),
        insetPadding: EdgeInsets.all(widget.tv ? 40 : 20),
        title: Text(widget.creating ? '新建家庭档案' : '编辑「${widget.initial.name}」'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.creating
                      ? '新档案有独立的收藏、历史、书签与偏好，不会复制当前档案的数据。'
                      : widget.initial.isDefault
                      ? '默认档案可以改名或更换头像，但不能取消默认，也不能删除。'
                      : '编辑会保留档案标识；重名档案靠头像与附加标识区分。',
                  style: hintStyle,
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('family-editor-name'),
                  controller: _nameController,
                  autofocus: true,
                  enabled: !_saving,
                  maxLength: 24,
                  decoration: const InputDecoration(
                    labelText: '档案名称',
                    hintText: '例如：爸爸、妈妈、儿童',
                  ),
                  onChanged: (_) => setState(() => _error = ''),
                ),
                const SizedBox(height: 4),
                Text('头像', style: theme.textTheme.labelLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final key in familyProfileAvatarKeys)
                      _AvatarChoice(
                        key: Key('family-editor-avatar-$key'),
                        avatarKey: key,
                        child: _child,
                        selected: key == _avatarKey,
                        enabled: !_saving,
                        onSelect: () => setState(() => _avatarKey = key),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const Key('family-editor-child'),
                  contentPadding: EdgeInsets.zero,
                  value: _child,
                  onChanged: _saving ? null : _setChild,
                  title: const Text('儿童档案'),
                  subtitle: const Text(
                    '儿童只能看到分级与权限允许的内容；离开儿童档案、放宽限制或修改受保护项目需要家长验证。',
                  ),
                ),
                const Divider(height: 20),
                Text('内容权限', style: theme.textTheme.labelLarge),
                const SizedBox(height: 4),
                Text('设备限制是下限，成员设置只能更严；无可信分级的内容一律视为不可见。', style: hintStyle),
                const SizedBox(height: 10),
                Text('允许的最高分级', style: theme.textTheme.bodySmall),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final value in familyRatingChoices)
                      _RatingChoice(
                        key: Key('family-editor-rating-$value'),
                        value: value,
                        selected: value == _maxRating,
                        enabled: !_saving,
                        onSelect: () => setState(() => _maxRating = value),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  widget.deviceLimits.maxRating < _maxRating
                      ? '设备上限为 ≤${widget.deviceLimits.maxRating}，实际生效以设备为准。'
                      : '仅对已获可信分级的条目生效；缺失分级不当作通过。',
                  style: hintStyle,
                ),
                const SizedBox(height: 4),
                SwitchListTile(
                  key: const Key('family-editor-search'),
                  contentPadding: EdgeInsets.zero,
                  value: _allowSearch,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _allowSearch = value),
                  title: const Text('允许搜索'),
                  subtitle: Text(
                    widget.deviceLimits.allowSearch
                        ? '关闭后搜索入口不展示任何受限内容。'
                        : '设备已关闭搜索，成员设置不会放宽。',
                  ),
                ),
                SwitchListTile(
                  key: const Key('family-editor-downloads'),
                  contentPadding: EdgeInsets.zero,
                  value: _allowDownloads,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _allowDownloads = value),
                  title: const Text('允许下载'),
                  subtitle: Text(
                    widget.deviceLimits.allowDownloads
                        ? '关闭后下载入口不展示受限内容。'
                        : '设备已关闭下载，成员设置不会放宽。',
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '实际生效：'
                  '${effective.maxRating >= familyRatingMax ? '分级不限' : '分级 ≤${effective.maxRating}'}'
                  ' · ${effective.allowSearch ? '可搜索' : '搜索关闭'}'
                  ' · ${effective.allowDownloads ? '可下载' : '下载关闭'}',
                  key: const Key('family-editor-effective'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (_error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      _error,
                      key: const Key('family-editor-error'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  _accessHint(access),
                  key: const Key('family-editor-access-hint'),
                  style: hintStyle,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const Key('family-editor-cancel'),
            onPressed: _saving
                ? null
                : () {
                    _closed = true;
                    Navigator.of(context).pop();
                  },
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('family-editor-save'),
            onPressed: canSubmit ? _save : null,
            child: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.creating ? '创建档案' : '保存修改'),
          ),
        ],
      ),
    );
  }

  String _accessHint(FamilyAccess access) {
    switch (access) {
      case FamilyAccess.allow:
        return '保存后由主程序写入并刷新档案列表。';
      case FamilyAccess.verify:
        return widget.hasGuardianPassword
            ? '保存时会要求家长验证；验证取消或失败不会改变任何档案。'
            : '保存时会要求家长验证；尚未设置家长保护密码，主程序会先引导设置密码。';
      case FamilyAccess.deny:
        return '当前身份或档案状态不允许该操作，保存已停用。';
    }
  }
}

class _AvatarChoice extends StatelessWidget {
  const _AvatarChoice({
    super.key,
    required this.avatarKey,
    required this.child,
    required this.selected,
    required this.enabled,
    required this.onSelect,
  });

  final String avatarKey;
  final bool child;
  final bool selected;
  final bool enabled;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FamilyFocusAction(
      enabled: enabled,
      onActivate: onSelect,
      builder: (context, focused) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? theme.colorScheme.primary
                : focused
                ? theme.colorScheme.secondary
                : Colors.transparent,
            width: selected ? 2.5 : 2,
          ),
        ),
        child: FamilyAvatarView(avatarKey: avatarKey, child: child, size: 40),
      ),
    );
  }
}

class _RatingChoice extends StatelessWidget {
  const _RatingChoice({
    super.key,
    required this.value,
    required this.selected,
    required this.enabled,
    required this.onSelect,
  });

  final int value;
  final bool selected;
  final bool enabled;
  final VoidCallback onSelect;

  String get _label => switch (value) {
    0 => '全年龄',
    6 => '≤6',
    12 => '≤12',
    16 => '≤16',
    _ => '18（不限）',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FamilyFocusAction(
      enabled: enabled,
      onActivate: onSelect,
      builder: (context, focused) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? theme.colorScheme.primary
                : focused
                ? theme.colorScheme.secondary
                : Colors.transparent,
            width: 2,
          ),
        ),
        child: Text(
          _label,
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
