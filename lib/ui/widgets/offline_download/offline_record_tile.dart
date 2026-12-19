import 'package:material_ui/material_ui.dart';

import '../../../models/download_task.dart';
import '../../../models/video_download.dart';
import '../../../models/video_download_record.dart';

String offlineStatusLabel(VideoDownloadStatus status) => switch (status) {
  VideoDownloadStatus.downloading => '下载中',
  VideoDownloadStatus.paused => '已暂停',
  VideoDownloadStatus.completed => '已完成',
  VideoDownloadStatus.failed => '下载失败',
  VideoDownloadStatus.cancelled => '已取消',
  VideoDownloadStatus.queued => '排队中',
};

IconData offlineStatusIcon(VideoDownloadStatus status) => switch (status) {
  VideoDownloadStatus.downloading => Icons.downloading_rounded,
  VideoDownloadStatus.paused => Icons.pause_circle_outline_rounded,
  VideoDownloadStatus.completed => Icons.check_circle_outline_rounded,
  VideoDownloadStatus.failed => Icons.error_outline_rounded,
  VideoDownloadStatus.cancelled => Icons.cancel_outlined,
  VideoDownloadStatus.queued => Icons.schedule_rounded,
};

Color offlineStatusColor(ThemeData theme, VideoDownloadStatus status) =>
    switch (status) {
      VideoDownloadStatus.completed => theme.colorScheme.primary,
      VideoDownloadStatus.downloading => theme.colorScheme.primary,
      VideoDownloadStatus.failed => theme.colorScheme.error,
      VideoDownloadStatus.paused => theme.colorScheme.tertiary,
      VideoDownloadStatus.queued => theme.colorScheme.secondary,
      VideoDownloadStatus.cancelled => theme.colorScheme.onSurface.withValues(
        alpha: 0.6,
      ),
    };

String offlineVerificationLabel(DownloadVerification verification) =>
    switch (verification) {
      DownloadVerification.unverified => '未校验',
      DownloadVerification.verified => '已校验',
      DownloadVerification.failed => '校验失败',
    };

/// 下载任务卡片：展示归属、资源类别、校验状态、失败原因与可用操作。
class OfflineRecordTile extends StatelessWidget {
  const OfflineRecordTile({
    super.key,
    required this.record,
    this.speed = 0,
    this.onPause,
    this.onResume,
    this.onRetry,
    this.onRepair,
    this.onReauthorize,
    this.onPlayOffline,
    this.onOpenFolder,
    this.onDeleteManagedCopy,
    this.onRemoveRecord,
    this.onClaim,
    this.onToggleRetained,
  });

  final VideoDownloadRecord record;
  final double speed;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final VoidCallback? onRetry;
  final VoidCallback? onRepair;
  final VoidCallback? onReauthorize;
  final VoidCallback? onPlayOffline;
  final VoidCallback? onOpenFolder;
  final VoidCallback? onDeleteManagedCopy;
  final VoidCallback? onRemoveRecord;
  final VoidCallback? onClaim;
  final VoidCallback? onToggleRetained;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = record.active;
    final failed = record.status == VideoDownloadStatus.failed;
    final completed = record.status == VideoDownloadStatus.completed;
    final fraction = record.fraction;
    final details = <String>[
      if (record.receivedBytes > 0) formatDownloadSize(record.receivedBytes),
      if (record.totalBytes > 0) formatDownloadSize(record.totalBytes),
      if (record.hls && record.totalSegments > 0)
        '${record.completedSegments}/${record.totalSegments} 段',
      if (active && speed > 0) '${formatDownloadSize(speed.round())}/s',
    ].join(' · ');
    final identity = <String>[
      if (record.episodeToken.isNotEmpty) record.episodeToken,
      if (record.versionId != null && record.versionId!.isNotEmpty)
        '版本 ${record.versionId}',
      record.resourceKind.label,
      offlineVerificationLabel(record.verification),
      if (record.retained) '已保留',
    ].join(' · ');
    final failure = record.failureMessage.trim();
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: completed
            ? theme.colorScheme.primary.withValues(alpha: 0.07)
            : theme.colorScheme.onSurface.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  offlineStatusIcon(record.status),
                  size: 20,
                  color: offlineStatusColor(theme, record.status),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            record.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _Badge(
                          text: offlineStatusLabel(record.status),
                          color: offlineStatusColor(theme, record.status),
                        ),
                        if (record.retained) ...[
                          const SizedBox(width: 4),
                          _Badge(text: '保留', color: theme.colorScheme.primary),
                        ],
                        if (record.legacyUnowned) ...[
                          const SizedBox(width: 4),
                          _Badge(
                            text: '旧任务',
                            color: theme.colorScheme.tertiary,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      identity,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.62,
                        ),
                      ),
                    ),
                    if (active && record.stage.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        record.stage,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.6,
                          ),
                        ),
                      ),
                    ],
                    if (active || (failed && (fraction ?? 0) > 0)) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: fraction,
                          minHeight: 4,
                          color: offlineStatusColor(theme, record.status),
                          backgroundColor: theme.colorScheme.onSurface
                              .withValues(alpha: 0.08),
                        ),
                      ),
                    ],
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        details,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.62,
                          ),
                        ),
                      ),
                    ],
                    if (failed && failure.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 13,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              failure,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (record.offlinePlayable && onPlayOffline != null)
                    IconButton(
                      key: ValueKey('offline-play-${record.id}'),
                      tooltip: '离线播放',
                      onPressed: onPlayOffline,
                      icon: const Icon(Icons.play_circle_outline_rounded),
                    ),
                  if (active && onPause != null)
                    IconButton(
                      key: ValueKey('offline-pause-${record.id}'),
                      tooltip: '暂停下载',
                      onPressed: onPause,
                      icon: const Icon(Icons.pause_rounded),
                    ),
                  if (record.canResume && onResume != null)
                    IconButton(
                      key: ValueKey('offline-resume-${record.id}'),
                      tooltip: '继续下载',
                      onPressed: onResume,
                      icon: const Icon(Icons.play_arrow_rounded),
                    ),
                  if (record.needsRepair && onRepair != null)
                    TextButton(
                      key: ValueKey('offline-repair-${record.id}'),
                      onPressed: onRepair,
                      child: const Text('修复 / 重新下载'),
                    ),
                  PopupMenuButton<String>(
                    key: ValueKey('offline-menu-${record.id}'),
                    tooltip: '更多操作',
                    onSelected: (value) {
                      switch (value) {
                        case 'retry':
                          onRetry?.call();
                        case 'repair':
                          onRepair?.call();
                        case 'reauthorize':
                          onReauthorize?.call();
                        case 'folder':
                          onOpenFolder?.call();
                        case 'retain':
                          onToggleRetained?.call();
                        case 'claim':
                          onClaim?.call();
                        case 'deleteCopy':
                          onDeleteManagedCopy?.call();
                        case 'remove':
                          onRemoveRecord?.call();
                      }
                    },
                    itemBuilder: (context) => [
                      if (failed && onRetry != null)
                        const PopupMenuItem(
                          value: 'retry',
                          child: Text('重试下载'),
                        ),
                      if (record.needsRepair && onRepair != null)
                        const PopupMenuItem(
                          value: 'repair',
                          child: Text('修复 / 重新下载'),
                        ),
                      if (onReauthorize != null &&
                          (failed || record.legacyUnowned))
                        const PopupMenuItem(
                          value: 'reauthorize',
                          child: Text('重新授权 / 刷新来源'),
                        ),
                      if (record.legacyUnowned && onClaim != null)
                        const PopupMenuItem(
                          value: 'claim',
                          child: Text('认领到当前成员'),
                        ),
                      if (onOpenFolder != null && record.filePath.isNotEmpty)
                        const PopupMenuItem(
                          value: 'folder',
                          child: Text('打开文件夹'),
                        ),
                      if (onToggleRetained != null)
                        PopupMenuItem(
                          value: 'retain',
                          child: Text(record.retained ? '取消保留' : '保留此下载'),
                        ),
                      if (onDeleteManagedCopy != null &&
                          record.filePath.isNotEmpty)
                        const PopupMenuItem(
                          value: 'deleteCopy',
                          child: Text('删除托管副本（保留记录）'),
                        ),
                      if (onRemoveRecord != null)
                        const PopupMenuItem(
                          value: 'remove',
                          child: Text('仅移除记录（保留文件）'),
                        ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
