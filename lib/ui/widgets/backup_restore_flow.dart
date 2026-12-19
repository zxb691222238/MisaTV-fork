import 'package:material_ui/material_ui.dart';

import '../../services/backup_data.dart';
import '../../services/viewer/backup_import_policy.dart';
import '../../state/app_state.dart';
import '../immersive/immersive_settings_widgets.dart';

enum BackupRestoreOutcome { imported, cancelled, rejected, failed }

class BackupRestoreResult {
  const BackupRestoreResult({
    required this.outcome,
    required this.message,
    this.decision,
  });

  final BackupRestoreOutcome outcome;
  final String message;
  final BackupImportDecision? decision;
}

/// 普通设置「导入设置备份」入口调用的共享流程。
Future<BackupRestoreResult> restoreBackupNormal(
  BuildContext context,
  AppState app, {
  required String rawText,
  Future<void> Function(Map<String, dynamic>)? executeOverride,
}) => runBackupRestoreFlow(
  context,
  app,
  rawText: rawText,
  immersive: false,
  executeOverride: executeOverride,
);

/// 沉浸设置「导入设置备份」入口调用的共享流程。
Future<BackupRestoreResult> restoreBackupImmersive(
  BuildContext context,
  AppState app, {
  required String rawText,
  Future<void> Function(Map<String, dynamic>)? executeOverride,
}) => runBackupRestoreFlow(
  context,
  app,
  rawText: rawText,
  immersive: true,
  executeOverride: executeOverride,
);

/// 核心（不依赖 BuildContext）：校验 → 预览文本 → 确认 → 再次校验 → 执行。
Future<BackupRestoreResult> applyBackupRestore({
  required AppState app,
  required String rawText,
  required Future<bool> Function(String previewText) confirm,
  Future<void> Function(Map<String, dynamic>)? executeOverride,
}) async {
  Map<String, dynamic> normalized;
  try {
    normalized = BackupData.parse(rawText);
  } catch (e) {
    return BackupRestoreResult(
      outcome: BackupRestoreOutcome.rejected,
      message: '导入备份失败：${e is FormatException ? e.message : e}',
    );
  }
  final previewDecision = decideBackupImport(
    rawBackupText: rawText,
    overwriteConfirmed: false,
  );
  if (!previewDecision.canImport) {
    final reason = previewDecision.hasCorrupted
        ? previewDecision.categories
              .where((c) => c.action == BackupImportAction.rejectCorrupted)
              .map((c) => '${c.category}(${c.reason ?? 'invalid'})')
              .join('、')
        : '未知或无效的备份格式';
    return BackupRestoreResult(
      outcome: BackupRestoreOutcome.rejected,
      message: '备份校验未通过，未导入：$reason',
      decision: previewDecision,
    );
  }
  final previewText =
      '${previewDecision.previewSummary}\n\n'
      '将严格按上方逐类结果执行：只有备份中明确提供且经确认的类别会替换或清空；'
      '缺失或未提供的类别保留本地，不会清空。订阅档案与播放设置如备份提供则按备份恢复，'
      '未提供则保留本地。\n'
      '备份文件里的网盘凭据是明文，请只导入你信任的文件。';
  final confirmed = await confirm(previewText);
  if (!confirmed) {
    return BackupRestoreResult(
      outcome: BackupRestoreOutcome.cancelled,
      message: '已取消导入',
      decision: previewDecision,
    );
  }
  // 应用前再次校验，防止确认按钮绕过校验。
  final confirmedDecision = decideBackupImport(
    rawBackupText: rawText,
    overwriteConfirmed: true,
  );
  if (!confirmedDecision.canImport) {
    return BackupRestoreResult(
      outcome: BackupRestoreOutcome.rejected,
      message: '备份校验未通过，未导入',
      decision: confirmedDecision,
    );
  }
  final payload = prepareBackupRestoreData(
    normalizedData: normalized,
    decision: confirmedDecision,
  );
  try {
    if (executeOverride != null) {
      await executeOverride(payload);
    } else {
      await app.restoreBackupData(payload);
    }
    return BackupRestoreResult(
      outcome: BackupRestoreOutcome.imported,
      message: '设置备份已导入',
      decision: confirmedDecision,
    );
  } catch (e) {
    return BackupRestoreResult(
      outcome: BackupRestoreOutcome.failed,
      message: '导入备份失败：$e',
      decision: confirmedDecision,
    );
  }
}

/// 普通与沉浸两处入口共用的预览、确认与执行逻辑。
///
/// 关键约束：
/// - 先完成原始备份校验，损坏或未知格式在确认前直接拒绝；
/// - 确认弹窗只展示脱敏预览（保留 / 替换 N 条 / 清空 / 拒绝），不显示凭据；
/// - 缺失与未确认的分类从恢复 payload 中移除，不会把归一化补出的空列表
///   误当作用户确认的清空；
/// - 应用前再次校验，恢复失败不得把部分写入当作成功。
Future<BackupRestoreResult> runBackupRestoreFlow(
  BuildContext context,
  AppState app, {
  required String rawText,
  bool immersive = false,
  Future<void> Function(Map<String, dynamic>)? executeOverride,
}) {
  return applyBackupRestore(
    app: app,
    rawText: rawText,
    executeOverride: executeOverride,
    confirm: (previewText) async {
      if (immersive) {
        return showImmersiveConfirm(
          context,
          title: '导入设置备份？',
          message: previewText,
          confirmLabel: '覆盖导入',
          destructive: true,
        );
      }
      return await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('导入设置备份？'),
              content: SingleChildScrollView(child: Text(previewText)),
              actions: [
                TextButton(
                  key: const Key('backup-import-cancel'),
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const Key('backup-import-confirm'),
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('覆盖导入'),
                ),
              ],
            ),
          ) ??
          false;
    },
  );
}
