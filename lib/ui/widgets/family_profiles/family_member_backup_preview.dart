// 成员个人备份预览：恢复前逐类展示可恢复数据、明确排除项与旧包差异。
//
// 受控组件：真实文件读写、事务与回滚由 A 执行；本界面不把“确认”当成
// 备份完成，也不自动授权通知、放宽限制或开启下载。
import 'package:flutter/material.dart';

import '../../../services/family_profiles/member_backup.dart';

class FamilyMemberBackupPreviewPanel extends StatefulWidget {
  const FamilyMemberBackupPreviewPanel({
    super.key,
    required this.preview,
    required this.importing,
    required this.legacyProgressBundle,
    required this.tv,
    required this.onConfirm,
  });

  final MemberBackupPreview preview;
  final bool importing;

  /// 旧 ViewerSyncBundle 进度包：保留兼容入口，但文案必须说明不是完整备份。
  final bool legacyProgressBundle;
  final bool tv;
  final Future<bool> Function() onConfirm;

  @override
  State<FamilyMemberBackupPreviewPanel> createState() =>
      _FamilyMemberBackupPreviewPanelState();
}

class _FamilyMemberBackupPreviewPanelState
    extends State<FamilyMemberBackupPreviewPanel> {
  bool _pending = false;
  String? _status;
  bool _statusError = false;

  @override
  void didUpdateWidget(covariant FamilyMemberBackupPreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preview.memberId != widget.preview.memberId ||
        oldWidget.importing != widget.importing) {
      _pending = false;
      _status = null;
      _statusError = false;
    }
  }

  Future<void> _confirm() async {
    if (_pending) return;
    setState(() {
      _pending = true;
      _status = null;
      _statusError = false;
    });
    var ok = false;
    try {
      ok = await widget.onConfirm();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _pending = false;
      _statusError = !ok;
      _status = ok ? '已提交给主程序；实际结果以校验与事务写入为准。' : '未执行：已取消或校验未通过。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
      height: 1.5,
    );
    return Card(
      key: const Key('family-member-backup-preview'),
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
                  color: theme.colorScheme.primary,
                  size: widget.tv ? 28 : 23,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.importing ? '恢复成员个人备份' : '导出成员个人备份',
                    style:
                        (widget.tv
                                ? theme.textTheme.titleLarge
                                : theme.textTheme.titleMedium)
                            ?.copyWith(fontWeight: FontWeight.w700),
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
            const SizedBox(height: 4),
            Text('成员标识：${widget.preview.memberId}', style: hintStyle),
            if (widget.legacyProgressBundle) ...[
              const SizedBox(height: 8),
              _Notice(
                message:
                    '这是旧版进度同步包，只含进度与同步数据，'
                    '不是完整个人备份；收藏、历史、逐集状态与书签需使用完整备份。',
              ),
            ],
            const SizedBox(height: 10),
            for (final category in widget.preview.categories)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        category.label,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    Text(
                      '${category.count}',
                      style: theme.textTheme.labelMedium,
                    ),
                  ],
                ),
              ),
            const Divider(height: 20),
            for (final note in widget.preview.notes)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('· $note', style: hintStyle),
              ),
            if (_status != null) ...[
              const SizedBox(height: 8),
              _Notice(
                key: const Key('family-member-backup-status'),
                message: _status!,
                isError: _statusError,
              ),
            ],
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('family-member-backup-confirm'),
                onPressed: _pending ? null : _confirm,
                icon: Icon(
                  widget.importing
                      ? Icons.restore_rounded
                      : Icons.download_rounded,
                  size: 18,
                ),
                label: Text(widget.importing ? '确认恢复到此成员' : '导出该成员备份'),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '真实文件读写、覆盖范围、失败回滚与恢复后的刷新均由主程序执行；'
              '本界面只提交已校验的字段集合。',
              style: hintStyle,
            ),
          ],
        ),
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
