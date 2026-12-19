import 'package:material_ui/material_ui.dart';

import '../../../models/download_task.dart';
import '../../../services/relay/stream_cache_io.dart';

/// 流式临时缓存条目卡片：显示来源、占用与可用操作。
class CacheEntryTile extends StatelessWidget {
  const CacheEntryTile({
    super.key,
    required this.entry,
    this.onRetain,
    this.onRelease,
    this.onConvertToOffline,
    this.onRemove,
  });

  final StreamCacheEntryInfo entry;
  final VoidCallback? onRetain;
  final VoidCallback? onRelease;
  final VoidCallback? onConvertToOffline;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shortKey = entry.key.length > 10
        ? '${entry.key.substring(0, 10)}…'
        : entry.key;
    final tags = <String>[
      if (entry.complete) '完整' else '未完成',
      if (entry.retained) '已保留',
      if (entry.pinned) '播放中',
      if (entry.convertible) '可转离线',
      if (!entry.persistable) '不可保留',
      if (!entry.convertible && entry.persistable && !entry.wholeResource)
        '仅分片/部分',
    ].join(' · ');
    final subtitle = <String>[
      formatDownloadSize(entry.sizeBytes),
      entry.contentType,
      tags,
    ].join(' · ');
    return ListTile(
      key: ValueKey('cache-entry-${entry.key}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      dense: true,
      leading: Icon(
        entry.convertible
            ? Icons.offline_pin_outlined
            : Icons.sd_storage_outlined,
      ),
      title: Text(shortKey, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
          if (!entry.convertible &&
              (entry.notConvertibleReason.isNotEmpty ||
                  entry.notPersistableReason.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                entry.notConvertibleReason.isNotEmpty
                    ? entry.notConvertibleReason
                    : entry.notPersistableReason,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ),
      trailing: Wrap(
        spacing: 2,
        children: [
          if (entry.convertible && onConvertToOffline != null)
            IconButton(
              key: ValueKey('cache-convert-${entry.key}'),
              tooltip: '转为离线副本',
              onPressed: onConvertToOffline,
              icon: const Icon(Icons.download_for_offline_outlined),
            ),
          if (entry.retained && onRelease != null)
            IconButton(
              key: ValueKey('cache-release-${entry.key}'),
              tooltip: '取消保留',
              onPressed: onRelease,
              icon: const Icon(Icons.bookmark_remove_outlined),
            )
          else if (!entry.retained && entry.convertible && onRetain != null)
            IconButton(
              key: ValueKey('cache-retain-${entry.key}'),
              tooltip: '保留缓存',
              onPressed: onRetain,
              icon: const Icon(Icons.bookmark_add_outlined),
            ),
          if (!entry.retained && !entry.pinned && onRemove != null)
            IconButton(
              key: ValueKey('cache-remove-${entry.key}'),
              tooltip: '删除此缓存条目',
              onPressed: onRemove,
              icon: const Icon(Icons.delete_outline_rounded),
            ),
        ],
      ),
    );
  }
}
