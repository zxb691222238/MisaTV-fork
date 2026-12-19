// 05C 私人媒体库面板：根目录状态、扫描进度、同片多版本、疑似移动与手动纠错。
//
// 受控组件：所有索引、播放与纠错动作由宿主回调；模块不读目录、不写原片。
import 'package:flutter/material.dart';

import '../../../services/media/media_library_index.dart';

class MediaLibraryPanel extends StatelessWidget {
  const MediaLibraryPanel({
    super.key,
    required this.libraryName,
    required this.index,
    required this.scanning,
    this.report,
    this.roots = const [],
    this.moveCandidates = const [],
    this.blockedReason = '',
    this.previewEntries,
    this.migrationNotices = const [],
    this.serverStatus = '',
    this.tv = false,
    required this.onScan,
    required this.onCancel,
    required this.onPlayEntry,
    required this.onRenameWork,
    required this.onSplitVersion,
    required this.onUnlinkVersion,
    this.onConfirmMove,
    this.onIgnoreMove,
  });

  final String libraryName;
  final LocalMediaIndex index;
  final bool scanning;
  final MediaScanReport? report;
  final List<MediaRootStatus> roots;
  final List<MediaMoveCandidate> moveCandidates;
  final String blockedReason;
  final List<LocalMediaEntry>? previewEntries;
  final List<String> migrationNotices;
  final String serverStatus;
  final bool tv;
  final VoidCallback onScan;
  final VoidCallback onCancel;
  final ValueChanged<LocalMediaEntry> onPlayEntry;
  final ValueChanged<String> onRenameWork;
  final ValueChanged<LocalMediaEntry> onSplitVersion;
  final ValueChanged<LocalMediaEntry> onUnlinkVersion;
  final ValueChanged<MediaMoveCandidate>? onConfirmMove;
  final ValueChanged<MediaMoveCandidate>? onIgnoreMove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scanReport = report;
    final hintStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
      height: 1.5,
    );
    final blocked = blockedReason.isNotEmpty;
    final works = blocked ? const <LocalMediaWork>[] : index.works;
    final preview = previewEntries;
    return Card(
      key: const Key('media-library-panel'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.all(tv ? 22 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  Icons.video_library_rounded,
                  color: theme.colorScheme.primary,
                  size: tv ? 28 : 23,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        libraryName.isEmpty ? '私人媒体库' : libraryName,
                        style:
                            (tv
                                    ? theme.textTheme.titleLarge
                                    : theme.textTheme.titleMedium)
                                ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text('按库内稳定身份播放；路径与标题不作为身份。', style: hintStyle),
                    ],
                  ),
                ),
                if (scanning)
                  TextButton(
                    key: const Key('media-library-cancel'),
                    onPressed: onCancel,
                    child: const Text('取消扫描'),
                  )
                else
                  FilledButton.icon(
                    key: const Key('media-library-scan'),
                    onPressed: blocked ? null : onScan,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('增量扫描'),
                  ),
              ],
            ),
            if (blocked) ...[
              const SizedBox(height: 10),
              _Notice(
                key: const Key('media-library-blocked'),
                message: blockedReason,
                isError: true,
              ),
            ],
            if (roots.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('目录状态', style: theme.textTheme.labelMedium),
              const SizedBox(height: 4),
              for (final root in roots)
                Padding(
                  key: Key('media-root-${root.rootKey}'),
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    children: [
                      Icon(
                        root.state.isAvailable
                            ? Icons.folder_open_rounded
                            : Icons.folder_off_rounded,
                        size: 15,
                        color: root.state.isAvailable
                            ? theme.colorScheme.onSurface.withValues(alpha: 0.6)
                            : theme.colorScheme.error,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${root.label.isEmpty ? root.rootKey : root.label} · '
                          '${root.stateLabel}'
                          '${root.discovered > 0 ? ' · ${root.discovered} 个' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: hintStyle?.copyWith(
                            color: root.state.isAvailable
                                ? null
                                : theme.colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
            ],
            if (migrationNotices.isNotEmpty) ...[
              const SizedBox(height: 8),
              _Notice(
                key: const Key('media-library-migration'),
                message: migrationNotices.join('\n'),
              ),
            ],
            if (scanning || scanReport != null) ...[
              const SizedBox(height: 10),
              _Notice(
                key: const Key('media-library-progress'),
                message: scanning
                    ? '扫描中：已发现 ${scanReport?.discovered ?? 0}，'
                          '复用 ${scanReport?.reused ?? 0}，新解析 ${scanReport?.parsed ?? 0}'
                          '${preview == null ? '' : ' · 预览 ${preview.length} 项（未提交）'}'
                    : '上次扫描：发现 ${scanReport!.discovered}，复用 ${scanReport.reused}，'
                          '解析 ${scanReport.parsed}，删除 ${scanReport.removed}，'
                          '疑似移动 ${scanReport.moveCandidates.length}，'
                          '${scanReport.elapsedMs} ms'
                          '${scanReport.complete ? '' : ' · 未完整完成'}',
                isError:
                    (scanReport?.issues.isNotEmpty ?? false) ||
                    (scanReport?.unavailableRoots.isNotEmpty ?? false),
              ),
              if (scanReport?.issues.isNotEmpty ?? false) ...[
                const SizedBox(height: 6),
                for (final issue in scanReport!.issues)
                  Text(
                    '目录 ${issue.rootKey}：${issue.message}',
                    style: hintStyle,
                  ),
              ],
            ],
            if (moveCandidates.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('疑似移动（需确认后才迁移历史与纠错）', style: theme.textTheme.labelMedium),
              const SizedBox(height: 4),
              for (final candidate in moveCandidates)
                Row(
                  key: Key('media-move-${candidate.key}'),
                  children: [
                    Expanded(
                      child: Text(
                        '${candidate.oldTitle}'
                        '${candidate.oldEpisodeToken.isEmpty ? '' : ' · ${candidate.oldEpisodeToken}'}'
                        ' → ${candidate.newFileKey.split('|').last}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: hintStyle,
                      ),
                    ),
                    TextButton(
                      key: Key('media-move-confirm-${candidate.key}'),
                      onPressed: onConfirmMove == null
                          ? null
                          : () => onConfirmMove!(candidate),
                      child: const Text('确认移动'),
                    ),
                    TextButton(
                      key: Key('media-move-ignore-${candidate.key}'),
                      onPressed: onIgnoreMove == null
                          ? null
                          : () => onIgnoreMove!(candidate),
                      child: const Text('忽略'),
                    ),
                  ],
                ),
            ],
            if (serverStatus.isNotEmpty) ...[
              const SizedBox(height: 8),
              _Notice(
                key: const Key('media-library-server'),
                message: serverStatus,
              ),
            ],
            const SizedBox(height: 12),
            if (works.isEmpty && !blocked)
              Text(
                '还没有索引到视频。选择目录后开始扫描，'
                '权限失效或目录离线不会清空已有索引。',
                key: const Key('media-library-empty'),
                style: hintStyle,
              )
            else
              for (final work in works) ...[
                _WorkRow(
                  key: Key('media-work-${work.workId}-${work.episodeToken}'),
                  work: work,
                  onPlay: onPlayEntry,
                  onRename: () => onRenameWork(work.workId),
                  onSplit: onSplitVersion,
                  onUnlink: onUnlinkVersion,
                ),
                const Divider(height: 12),
              ],
          ],
        ),
      ),
    );
  }
}

class _WorkRow extends StatelessWidget {
  const _WorkRow({
    super.key,
    required this.work,
    required this.onPlay,
    required this.onRename,
    required this.onSplit,
    required this.onUnlink,
  });

  final LocalMediaWork work;
  final ValueChanged<LocalMediaEntry> onPlay;
  final VoidCallback onRename;
  final ValueChanged<LocalMediaEntry> onSplit;
  final ValueChanged<LocalMediaEntry> onUnlink;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = work.episodeToken.isEmpty
        ? work.title
        : '${work.title} · ${work.episodeToken}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (work.year > 0)
                Text('${work.year}', style: theme.textTheme.labelSmall),
              IconButton(
                key: Key('media-work-rename-${work.workId}'),
                tooltip: '重命名或校正',
                onPressed: onRename,
                icon: const Icon(Icons.edit_rounded, size: 18),
              ),
            ],
          ),
          for (final entry in work.versions)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      [
                        entry.versionLabel,
                        if (entry.episodeToken.isNotEmpty) entry.episodeToken,
                        if (entry.rootLabel.isNotEmpty) entry.rootLabel,
                        entry.resourceRef,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.62,
                        ),
                      ),
                    ),
                  ),
                  TextButton(
                    key: Key('media-play-${entry.resourceRef}'),
                    onPressed: () => onPlay(entry),
                    child: const Text('播放'),
                  ),
                  PopupMenuButton<String>(
                    key: Key('media-correct-${entry.resourceRef}'),
                    tooltip: '手动纠错',
                    onSelected: (value) {
                      switch (value) {
                        case 'split':
                          onSplit(entry);
                        case 'unlink':
                          onUnlink(entry);
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: 'split', child: Text('拆分到独立作品')),
                      PopupMenuItem(value: 'unlink', child: Text('取消关联')),
                    ],
                  ),
                ],
              ),
            ),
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
