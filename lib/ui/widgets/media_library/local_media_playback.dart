// 媒体库本机条目播放：统一走 A 的持久化播放入口，并在异步解析后复核权限。
import 'package:flutter/widgets.dart';

import '../../../services/media/media_library_index.dart';
import '../../../services/media/media_library_service.dart';
import '../../../services/playback/persistent_playback.dart';
import '../../../state/app_state.dart';
import '../../persistent_playback.dart';

/// 返回空串表示已打开播放器；否则是给用户看的原因。
Future<String> playLocalMediaEntry(
  BuildContext context,
  AppState app,
  MediaLibraryController controller,
  LocalMediaEntry entry,
) async {
  final blocked = controller.playBlockedReason(entry);
  if (blocked.isNotEmpty) return blocked;
  final resume = resolveMediaLibraryResume(
    app.history,
    workId: entry.workId,
    episodeToken: entry.episodeToken,
  );
  final started = DateTime.now().millisecondsSinceEpoch;
  final intent = buildMediaPlaybackIntent(
    entry: entry,
    libraryId: controller.libraryId,
    memberId: app.activeViewerId.value,
    requestId: 'media-$started-${entry.resourceRef}',
    launchedAtMs: started,
    startPositionMs: resume?.positionMs ?? 0,
    expectedDurationMs: resume?.durationMs,
  );
  final request = PersistentPlaybackRequest(
    requestId: intent.requestId,
    memberId: intent.memberId,
    scopeKind: intent.scopeKind,
    mediaScopeId: intent.mediaScopeId,
    workId: intent.workId,
    episodeToken: intent.episodeToken,
    versionId: intent.versionId,
    sourceKind: PersistentPlaybackSource.mediaLibrary,
    resourceRef: intent.resourceRef,
    startPositionMs: intent.startPositionMs,
    allowRecord: intent.allowRecord,
    allowReport: false,
    launchedAtMs: intent.launchedAtMs,
    expectedDurationMs: intent.expectedDurationMs,
  );
  final result = await openPersistentPlayback(
    context,
    app,
    request,
    resolveResource: (req) async {
      // 异步解析后再复核：成员切换、目录撤权或文件被移动都拒绝。
      final check = controller.playBlockedReason(entry);
      if (check.isNotEmpty) return null;
      return PersistentPlaybackResource(
        localPath: entry.path,
        workTitle: entry.title,
        episodeLabel: entry.episodeToken.isEmpty
            ? entry.title
            : entry.episodeToken,
        sourceKey: 'media',
        vodId: entry.workId,
        versionId: entry.versionId,
      );
    },
  );
  if (result.opened) return '';
  return result.message.isEmpty ? '无法播放该条目' : result.message;
}
