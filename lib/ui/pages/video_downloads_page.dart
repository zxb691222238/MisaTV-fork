import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/download_task.dart';
import '../../models/viewer_identity.dart' show ViewerKind;
import '../../models/video_download.dart';
import '../../models/video_download_record.dart';
import '../../services/download/download_adapters.dart';
import '../../services/download/download_identity.dart';
import '../../services/download/download_scope.dart';
import '../../services/download/download_settings.dart';
import '../../services/download/video_download_manager.dart';
import '../../services/download/video_download_service.dart';
import '../../services/relay/local_relay.dart';
import '../../services/relay/stream_cache_io.dart';
import '../../services/torrent/download_folder.dart';
import '../widgets/app_title_bar.dart';
import '../widgets/empty_state.dart';
import '../widgets/offline_download/cache_entry_tile.dart';
import '../widgets/offline_download/offline_record_tile.dart';
import '../widgets/offline_download/prefetch_controls.dart';

/// 下载管理：成员可见的离线副本 / 旧任务认领 / 流式缓存保留与清理 /
/// 批量下载进度 / 剩余空间 / 连播预取与清理策略。
///
/// 导航、播放器接线与设置页入口由 A 负责；本页可独立测试（注入 manager /
/// memberId / isChild / playbackOpener / cache / freeSpaceProvider）。
class VideoDownloadsPage extends StatefulWidget {
  const VideoDownloadsPage({
    super.key,
    this.manager,
    this.memberId,
    this.isChild,
    this.playbackOpener,
    this.settingsStore,
    this.freeSpaceProvider,
    this.cache,
    this.allowUnowned = true,
    this.identityForEntry,
    this.titleForEntry,
  });

  final VideoDownloadManager? manager;
  final String? memberId;
  final bool? isChild;
  final OfflinePlaybackOpener? playbackOpener;
  final DownloadSettingsStore? settingsStore;
  final Future<int?> Function(String dir)? freeSpaceProvider;
  final StreamDiskCache? cache;
  final bool allowUnowned;
  final DownloadRequestIdentity? Function(StreamCacheEntryInfo entry)?
  identityForEntry;
  final String? Function(StreamCacheEntryInfo entry)? titleForEntry;

  @override
  State<VideoDownloadsPage> createState() => _VideoDownloadsPageState();
}

class _VideoDownloadsPageState extends State<VideoDownloadsPage> {
  VideoDownloadManager? _manager;
  String _memberId = '';
  bool _isChild = false;
  bool _resolved = false;
  DownloadSettings _settings = const DownloadSettings();
  DownloadSettingsStore? _settingsStore;
  StreamDiskCache? _cacheInstance;
  List<LocalDownloadFile> _files = const [];
  List<StreamCacheEntryInfo> _cacheItems = const [];
  int _cacheBytes = 0;
  int _cacheEntries = 0;
  int _memberCacheBytes = 0;
  int _memberCacheEntries = 0;
  int _uncertainCacheEntries = 0;
  int? _remainingBytes;
  int _completedSeen = -1;

  /// 上一次看到的任务状态：用于「下载完成 / 失败」提示与状态切换动效。
  final Map<String, VideoDownloadStatus> _lastStatuses = {};

  /// 速度采样：进度回调很密，用滑动平均避免数字乱跳。
  final Map<String, _SpeedSample> _speedSamples = {};

  StreamDiskCache? get _cache {
    // A 提供的唯一公共缓存实例优先（注入或全局访问器），避免下载页/设置页/
    // 中继/淘汰各自新建导致保留集合不同步。
    final shared = widget.cache ?? OfflineDownloadHooks.cacheAccessor?.call();
    if (shared != null) return shared;
    if (_cacheInstance != null) return _cacheInstance;
    final dir = LocalRelay.instance.streamCacheDir;
    if (dir.trim().isEmpty) return null;
    _cacheInstance = StreamDiskCache(
      dir: dir,
      enabled: () => true,
      limitMb: () => _settings.cacheQuotaMb,
    );
    return _cacheInstance;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncFromWidget();
  }

  @override
  void didUpdateWidget(covariant VideoDownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFromWidget();
  }

  /// 同步注入的 manager / 成员 / 儿童视图 / 缓存实例；切换成员或档案时
  /// 重新加载对应设置并刷新列表，避免继续显示上一个成员的数据。
  void _syncFromWidget() {
    VideoDownloadManager? manager = widget.manager;
    String nextMember;
    bool nextChild;
    if (manager == null) {
      final app = AppScope.of(context);
      manager = app.videoDownloads;
      final member = app.activeViewerMember;
      nextMember =
          widget.memberId ?? member?.id.value ?? app.activeViewerId.value;
      nextChild =
          widget.isChild ?? (member != null && member.kind == ViewerKind.child);
    } else {
      nextMember = widget.memberId ?? 'viewer-default';
      nextChild = widget.isChild ?? false;
    }
    final managerChanged = !identical(_manager, manager);
    final memberChanged =
        _resolved && (nextMember != _memberId || nextChild != _isChild);
    if (_resolved && !managerChanged && !memberChanged) {
      _cacheInstance = widget.cache ?? _cacheInstance;
      _settingsStore = widget.settingsStore ?? _settingsStore;
      return;
    }
    _resolved = true;
    _memberId = nextMember;
    _isChild = nextChild;
    if (managerChanged) {
      _manager?.removeListener(_onManagerChanged);
      _manager = manager..loadIfNeeded();
      manager.addListener(_onManagerChanged);
    }
    if (managerChanged || memberChanged) {
      _completedSeen = _visibleCompletedCount(manager);
      _lastStatuses.clear();
      _speedSamples.clear();
      final visible = manager.visibleRecords(
        memberId: _memberId,
        isChild: _isChild,
        allowUnowned: widget.allowUnowned,
      );
      for (final record in [...visible.owned, ...visible.legacyUnowned]) {
        _lastStatuses[record.id] = record.status;
      }
    }
    _cacheInstance = widget.cache;
    _settingsStore = widget.settingsStore ?? DownloadSettingsStore();
    unawaited(_loadSettings());
    unawaited(_refresh());
  }

  Future<void> _loadSettings() async {
    try {
      final loaded = await _settingsStore?.load(_memberId);
      if (!mounted || loaded == null) return;
      setState(() => _settings = loaded);
    } catch (_) {}
  }

  Future<void> _saveSettings(DownloadSettings next) async {
    setState(() => _settings = next);
    await _settingsStore?.save(_memberId, next);
  }

  @override
  void dispose() {
    _manager?.removeListener(_onManagerChanged);
    super.dispose();
  }

  /// 任务状态变化时给出提示；只处理当前作用域可见记录，避免把其他档案的
  /// 任务标题/完成提示/文件夹入口暴露给当前成员。
  void _onManagerChanged() {
    final manager = _manager;
    if (manager == null) return;
    final visible = manager.visibleRecords(
      memberId: _memberId,
      isChild: _isChild,
      allowUnowned: widget.allowUnowned,
    );
    final visibleOwned = visible.owned;
    for (final record in visibleOwned) {
      _trackSpeed(record);
      final last = _lastStatuses[record.id];
      if (last == record.status) continue;
      _lastStatuses[record.id] = record.status;
      if (last == null) continue;
      if (record.status == VideoDownloadStatus.completed) {
        final folder = record.directory.isEmpty
            ? videoDownloadDir()
            : record.directory;
        _toast(
          '「${record.title}」下载完成',
          actionLabel: '打开文件夹',
          onAction: folder.isEmpty ? null : () => openDownloadFolder(folder),
        );
      } else if (record.status == VideoDownloadStatus.failed) {
        final message = record.failureMessage;
        _toast('「${record.title}」下载失败${message.isEmpty ? '' : '：$message'}');
      }
    }
    final ids = {for (final record in visibleOwned) record.id};
    _lastStatuses.removeWhere((id, _) => !ids.contains(id));
    _speedSamples.removeWhere((id, _) => !ids.contains(id));

    final done = _visibleCompletedCount(manager);
    if (done == _completedSeen) return;
    _completedSeen = done;
    unawaited(_refresh());
  }

  int _visibleCompletedCount(VideoDownloadManager manager) {
    final visibility = manager.visibleRecords(
      memberId: _memberId,
      isChild: _isChild,
      allowUnowned: widget.allowUnowned,
    );
    return visibility.owned
        .where((record) => record.status == VideoDownloadStatus.completed)
        .length;
  }

  /// 缓存明细按作用域过滤：儿童只看自己保留的条目；成人可看未指定归属
  /// 或自己保留的条目，其他成员保留的条目不展示。
  List<StreamCacheEntryInfo> _visibleCacheEntries(
    List<StreamCacheEntryInfo> entries,
  ) {
    return [
      for (final entry in entries)
        if (!entry.ownerUncertain &&
            (_isChild
                ? entry.owner == _memberId
                : (entry.owner.isEmpty || entry.owner == _memberId)))
          entry,
    ];
  }

  /// 当前实际档案（确认框打开期间可能切档）：注入 manager 的测试/页面按
  /// 构造参数固定，否则读取全局当前成员与儿童标记，执行前重新核对。
  ({String memberId, bool isChild}) _resolveCurrentProfile() {
    if (widget.manager != null) {
      return (memberId: _memberId, isChild: _isChild);
    }
    final app = AppScope.of(context);
    final member = app.activeViewerMember;
    return (
      memberId: widget.memberId ?? member?.id.value ?? app.activeViewerId.value,
      isChild:
          widget.isChild ?? (member != null && member.kind == ViewerKind.child),
    );
  }

  /// 用相邻两次进度回调的字节差估算速度（指数平滑）。
  void _trackSpeed(VideoDownloadRecord record) {
    if (!record.active) {
      _speedSamples.remove(record.id);
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = _speedSamples[record.id];
    if (prev == null) {
      _speedSamples[record.id] = _SpeedSample(
        bytes: record.receivedBytes,
        at: now,
        speed: 0,
      );
      return;
    }
    final elapsed = now - prev.at;
    if (elapsed < 350) return;
    final delta = record.receivedBytes - prev.bytes;
    if (delta < 0) {
      _speedSamples[record.id] = _SpeedSample(
        bytes: record.receivedBytes,
        at: now,
        speed: prev.speed,
      );
      return;
    }
    final instant = delta * 1000 / elapsed;
    _speedSamples[record.id] = _SpeedSample(
      bytes: record.receivedBytes,
      at: now,
      speed: prev.speed <= 0 ? instant : prev.speed * 0.65 + instant * 0.35,
    );
  }

  double _speedOf(String id) => _speedSamples[id]?.speed ?? 0;

  Future<void> _refresh() async {
    // 重启/刷新时重新核验已完成文件；校验失败会标记并显示修复入口。
    try {
      await _manager?.verifyCompletedFiles();
    } catch (_) {}
    final files = await scanVideoDownloadFiles();
    int? remaining;
    try {
      final dir = videoDownloadDir();
      remaining = widget.freeSpaceProvider != null
          ? await widget.freeSpaceProvider!(dir)
          : await _manager?.remainingDiskBytes();
    } catch (_) {}
    final cache = _cache;
    List<StreamCacheEntryInfo> allEntries = const [];
    if (cache != null) {
      try {
        allEntries = await cache.entries();
      } catch (_) {}
    }
    final visibleEntries = _visibleCacheEntries(allEntries);
    final bytes = visibleEntries.fold<int>(
      0,
      (sum, entry) => sum + entry.sizeBytes,
    );
    final count = visibleEntries.length;
    final memberEntries = [
      for (final entry in allEntries)
        if (!entry.ownerUncertain && entry.owner == _memberId) entry,
    ];
    final memberBytes = memberEntries.fold<int>(
      0,
      (sum, entry) => sum + entry.sizeBytes,
    );
    final uncertainCount = allEntries
        .where((entry) => entry.ownerUncertain)
        .length;
    if (!mounted) return;
    setState(() {
      _files = files;
      _cacheItems = allEntries;
      _cacheBytes = bytes;
      _cacheEntries = count;
      _memberCacheBytes = memberBytes;
      _memberCacheEntries = memberEntries.length;
      _uncertainCacheEntries = uncertainCount;
      _remainingBytes = remaining;
    });
  }

  void _toast(String message, {String? actionLabel, VoidCallback? onAction}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: actionLabel == null
            ? null
            : SnackBarAction(label: actionLabel, onPressed: onAction ?? () {}),
      ),
    );
  }

  Future<bool> _confirm(String title, String message, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 记录对应的文件路径（含 `.part`）不算「其他文件」。
  List<LocalDownloadFile> _orphanFiles(VideoDownloadManager manager) {
    final known = <String>{};
    for (final record in manager.records) {
      final path = record.filePath.trim().toLowerCase();
      if (path.isEmpty) continue;
      known
        ..add(path)
        ..add('$path.part');
    }
    return [
      for (final file in _files)
        if (!known.contains(file.path.toLowerCase())) file,
    ];
  }

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _toast('操作失败：$e');
    }
    await _refresh();
  }

  Future<void> _playOffline(VideoDownloadRecord record) async {
    final opener = widget.playbackOpener ?? OfflineDownloadHooks.playbackOpener;
    if (opener == null) {
      _toast('离线播放入口尚未接入，无法打开本地文件');
      return;
    }
    final manager = _manager;
    if (manager == null) {
      _toast('下载管理尚未就绪，无法打开离线播放');
      return;
    }
    if (record.memberId != _memberId) {
      _toast('当前档案无权播放该离线副本');
      return;
    }
    if (!record.offlinePlayable) {
      _toast('文件尚未通过完整性校验，不能离线播放');
      return;
    }
    // 交给播放器前重新确认归属、受控路径与文件完整性（重启后文件可能被
    // 替换、截断、同长度篡改或移动）；失败时给出修复/重新下载入口，不联网。
    final verification = await manager.verifyForOfflinePlayback(
      record.id,
      memberId: _memberId,
    );
    if (!verification.opened) {
      final message = verification.message.trim().isNotEmpty
          ? verification.message
          : '文件未通过完整性校验，请修复或重新下载';
      _toast(message);
      await _refresh();
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    // 按成员、作品、集数与版本找回保存的续播位置（只读；身份不完整时从头，
    // 不借用其他作品/集的进度）。播放入口仍会按自身规则复核。
    final start = manager.resolveOfflinePlaybackStart(
      record,
      memberId: _memberId,
    );
    final request = OfflinePlaybackRequest(
      requestId: 'offline-${record.id}-$now',
      memberId: _memberId,
      scopeKind: record.scopeKind,
      subscriptionId: record.subscriptionId,
      mediaScopeId: record.mediaScopeId,
      workId: record.workId,
      episodeToken: record.episodeToken,
      versionId: record.versionId,
      resourceRef: record.id,
      startPositionMs: start.startPositionMs,
      resumeMode: start.resumeMode,
      allowRecord: true,
      allowReport: true,
      launchedAtMs: now,
    );
    if (!mounted) return;
    OfflinePlaybackOpenResult result;
    try {
      result = await opener(context, request);
    } catch (_) {
      _toast('离线播放打开失败，请稍后重试');
      return;
    }
    if (result.opened) {
      _toast('正在打开离线播放');
      return;
    }
    final message = result.message.trim().isNotEmpty
        ? result.message
        : switch (result.status) {
            OfflinePlaybackStatus.needsPermission => '当前成员没有播放权限',
            OfflinePlaybackStatus.missingMedia => '本地文件缺失，请重新下载',
            OfflinePlaybackStatus.corrupted => '本地文件损坏，请重新下载',
            OfflinePlaybackStatus.needsNetwork => '需要联网刷新来源后才能播放',
            OfflinePlaybackStatus.sourceUnavailable => '来源不可用，请重新授权',
            OfflinePlaybackStatus.needsChoice => '需要选择来源或版本',
            OfflinePlaybackStatus.canceled => '已取消播放',
            OfflinePlaybackStatus.opened => '',
          };
    _toast(message.isEmpty ? '未能打开离线播放' : message);
  }

  Future<void> _deleteManagedCopy(
    VideoDownloadManager manager,
    VideoDownloadRecord record,
  ) async {
    final ok = await _confirm(
      '删除托管副本',
      '将删除「${record.title}」的本地托管副本（保留任务记录，可重新下载）。外部原片与共享文件不会被删除。',
      '删除副本',
    );
    if (!ok) return;
    try {
      final outcome = await manager.deleteManagedCopy(
        record.id,
        actingMemberId: _memberId,
      );
      if (outcome.deleted) {
        _toast('已删除托管副本，回收 ${formatDownloadSize(outcome.reclaimedBytes)}');
      } else {
        _toast(outcome.message.isEmpty ? '未删除文件' : outcome.message);
      }
    } catch (e) {
      _toast('操作失败：$e');
    }
    await _refresh();
  }

  Future<void> _removeRecord(
    VideoDownloadManager manager,
    VideoDownloadRecord record,
  ) async {
    if (record.retained) {
      _toast('已保留的任务需先取消保留再移除记录');
      return;
    }
    try {
      await manager.removeTask(
        record.id,
        actingMemberId: _memberId,
        allowUnowned: true,
      );
      _toast('已移除记录，文件保留并保持保护信息');
    } catch (e) {
      _toast('操作失败：$e');
    }
    await _refresh();
  }

  Future<void> _repairRecord(
    VideoDownloadManager manager,
    VideoDownloadRecord record,
  ) async {
    try {
      final outcome = await manager.repairRecord(
        record.id,
        actingMemberId: _memberId,
      );
      if (outcome.allowed) {
        _toast('已清除损坏副本，正在重新下载');
      } else {
        _toast(outcome.message.isEmpty ? '无法修复该副本' : outcome.message);
      }
    } catch (e) {
      _toast('操作失败：$e');
    }
    await _refresh();
  }

  Future<void> _claimLegacy(
    VideoDownloadManager manager,
    VideoDownloadRecord record,
  ) async {
    if (_isChild) {
      _toast('儿童档案不能认领未归属的旧任务');
      return;
    }
    final ok = manager.claimLegacy(
      record.id,
      memberId: _memberId,
      actingMemberId: _memberId,
      isChild: _isChild,
    );
    _toast(ok ? '已认领到当前成员' : '无法认领该任务');
    await _refresh();
  }

  Future<bool> _confirmScopePlan(DownloadScopePlan plan) async {
    final deleteFiles = plan.deleteFiles;
    final title = deleteFiles ? '删除本档案可清理副本' : '清除本档案记录';
    final lines = <String>[
      '范围：${plan.scope.label}（仅当前档案）',
      deleteFiles
          ? '可清理副本：${plan.actionableCount} 个，预计释放 ${formatDownloadSize(plan.estimatedBytes)}'
          : '可清除记录：${plan.actionableCount} 条，文件保留',
    ];
    if (plan.actionableCount > 0 && deleteFiles) {
      final names = plan.actionableItems
          .take(5)
          .map((item) => item.title)
          .join('、');
      lines.add('包含：$names${plan.actionableCount > 5 ? ' 等' : ''}');
    }
    final skipText = plan.skipSummaryText;
    if (skipText.isNotEmpty) {
      lines.add('将跳过：$skipText');
    }
    lines.add(
      deleteFiles
          ? '仅删除本档案明确确认且可删的托管副本；保留项、在播项、共享项、未归属旧任务和外部原片不会被删除。'
          : '仅移除本档案明确允许的记录；文件保留且保留保护信息，其他档案不受影响。',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(lines.join('\n'))),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('scope-clear-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(deleteFiles ? '删除副本' : '清除记录'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _clearScoped(
    VideoDownloadManager manager, {
    required bool deleteFiles,
  }) async {
    final actor = _memberId;
    final DownloadScopePlan plan;
    try {
      plan = await manager.previewScopeClear(
        memberId: actor,
        isChild: _isChild,
        deleteFiles: deleteFiles,
        actingMemberId: actor,
      );
    } catch (e) {
      _toast('操作失败：$e');
      return;
    }
    if (plan.rejected) {
      _toast(plan.rejectMessage.isEmpty ? '无法执行清理' : plan.rejectMessage);
      return;
    }
    if (plan.actionableCount == 0) {
      final skipText = plan.skipSummaryText;
      _toast(
        deleteFiles
            ? '本档案没有可清理的副本${skipText.isEmpty ? '' : '（跳过：$skipText）'}'
            : '本档案没有可清除的记录${skipText.isEmpty ? '' : '（跳过：$skipText）'}',
      );
      return;
    }
    final ok = await _confirmScopePlan(plan);
    if (!ok) return;
    // 确认框打开期间可能切档：执行前再核对当前页面成员，服务层还会独立复核。
    final currentActor = _memberId;
    DownloadScopeClearResult result;
    try {
      result = await manager.executeScopeClear(
        plan,
        actingMemberId: currentActor == actor ? actor : currentActor,
      );
    } catch (e) {
      _toast('操作失败：$e');
      await _refresh();
      return;
    }
    if (result.rejected) {
      _toast(
        result.rejectMessage.isEmpty ? '清理请求已失效，未执行' : result.rejectMessage,
      );
      await _refresh();
      return;
    }
    final failedCount = result.failed.length;
    final skippedCount = result.skipped.length;
    if (deleteFiles) {
      final parts = <String>[
        '已删除 ${result.deletedFiles} 个本档案副本',
        '实际回收 ${formatDownloadSize(result.reclaimedBytes)}',
        if (skippedCount > 0) '跳过 $skippedCount 个',
        if (failedCount > 0) '$failedCount 个失败可重试',
      ];
      _toast(parts.join('，'));
    } else {
      final parts = <String>[
        '已清除 ${result.removedRecords} 条本档案记录（文件保留）',
        if (skippedCount > 0) '跳过 $skippedCount 条',
        if (failedCount > 0) '$failedCount 条失败可重试',
      ];
      _toast(parts.join('，'));
    }
    await _refresh();
  }

  Future<void> _clearStreamCache() async {
    final cache = _cache;
    if (cache == null) return;
    final preview = await cache.previewMemberClear(
      _memberId,
      isChild: _isChild,
    );
    if (preview.candidateEntries == 0) {
      final extras = <String>[
        if (preview.retainedSkipped > 0) '保留 ${preview.retainedSkipped} 项',
        if (preview.pinnedSkipped > 0) '播放中 ${preview.pinnedSkipped} 项',
        if (preview.sharedEntries > 0) '共享 ${preview.sharedEntries} 项',
        if (preview.otherMemberEntries > 0)
          '其他档案 ${preview.otherMemberEntries} 项',
        if (preview.uncertainSkipped > 0) '归属待确认 ${preview.uncertainSkipped} 项',
      ];
      _toast(
        '本档案没有可清理的缓存条目${extras.isEmpty ? '' : '（未动：${extras.join('、')}）'}',
      );
      return;
    }
    final ok = await _confirm(
      '清理本档案缓存',
      '仅清理当前档案名下未保留、未在播放的缓存条目 ${preview.candidateEntries} 项'
          '（${formatDownloadSize(preview.candidateBytes)}）。\n'
          '不会影响其他档案、共享条目、归属待确认的旧条目、保留项、播放中文件与离线副本。',
      '清理本档案',
    );
    if (!ok) return;
    if (!mounted) return;
    final current = _resolveCurrentProfile();
    if (current.memberId != _memberId || current.isChild != _isChild) {
      _toast('当前档案已变化，清理已取消');
      await _refresh();
      return;
    }
    final result = await cache.clearMemberEntries(
      _memberId,
      isChild: _isChild,
      actingMemberId: current.memberId,
      expected: preview.expectations,
    );
    if (!mounted) return;
    if (result.rejected) {
      _toast(
        result.rejectMessage.isEmpty ? '清理请求已失效，未执行' : result.rejectMessage,
      );
      await _refresh();
      return;
    }
    await _refresh();
    final parts = <String>[
      '已清理本档案 ${result.clearedEntries} 项',
      '实际回收 ${formatDownloadSize(result.reclaimedBytes)}',
      if (result.skippedEntries > 0)
        '跳过 ${result.skippedEntries} 项（保留/播放中/状态已变化）',
      if (result.untouchedOtherEntries > 0)
        '未触碰其他/共享条目 ${result.untouchedOtherEntries} 项',
    ];
    _toast(parts.join('，'));
  }

  Future<void> _compressCache() async {
    final cache = _cache;
    if (cache == null) return;
    if (!mounted) return;
    final current = _resolveCurrentProfile();
    if (current.memberId != _memberId || current.isChild != _isChild) {
      _toast('当前档案已变化，压缩已取消');
      await _refresh();
      return;
    }
    final result = await cache.compressMemberToQuota(
      _memberId,
      quotaMb: _settings.cacheQuotaMb,
      isChild: _isChild,
      actingMemberId: current.memberId,
    );
    if (!mounted) return;
    if (result.rejected) {
      _toast(
        result.rejectMessage.isEmpty ? '压缩请求已失效，未执行' : result.rejectMessage,
      );
      await _refresh();
      return;
    }
    await _refresh();
    if (result.limitBytes <= 0) {
      _toast('缓存配额未启用（0 MB），未执行压缩');
      return;
    }
    final base =
        '已按配额压缩本档案：淘汰 ${result.evictedEntries} 项，实际回收 '
        '${formatDownloadSize(result.reclaimedBytes)}';
    if (result.excessRemainingBytes > 0) {
      _toast(
        '$base；其他档案或保留项仍超出配额 ${formatDownloadSize(result.excessRemainingBytes)}',
      );
    } else if (result.evictedEntries == 0) {
      _toast('本档案缓存已在配额内，无需淘汰');
    } else {
      _toast(base);
    }
  }

  Future<void> _clearDeviceStreamCache() async {
    final cache = _cache;
    if (cache == null) return;
    if (_isChild) {
      _toast('儿童档案不能执行设备级缓存清理');
      return;
    }
    if (!mounted) return;
    final current = _resolveCurrentProfile();
    if (current.isChild) {
      _toast('当前档案为儿童档案，不能执行设备级缓存清理');
      return;
    }
    final preview = await cache.previewDeviceClear(
      actingMemberId: current.memberId,
      isChild: false,
    );
    if (preview.candidateEntries == 0) {
      _toast('设备级范围内没有可清理的缓存条目（保留/播放中/归属待确认未动）');
      return;
    }
    final ok = await _confirm(
      '设备级清理缓存',
      '将清理设备上所有档案未保留、未在播放的缓存条目 ${preview.candidateEntries} 项'
          '（${formatDownloadSize(preview.candidateBytes)}），包含其他档案与共享条目。\n'
          '不会影响已保留、播放中、归属待确认的旧条目、离线副本与外部原片。',
      '设备级清理',
    );
    if (!ok) return;
    if (!mounted) return;
    final after = _resolveCurrentProfile();
    if (after.isChild) {
      _toast('当前档案已切换为儿童档案，设备级清理已取消');
      await _refresh();
      return;
    }
    if (after.memberId != current.memberId) {
      _toast('当前档案已变化，设备级清理已取消');
      await _refresh();
      return;
    }
    final result = await cache.clearDeviceEntries(
      actingMemberId: after.memberId,
      isChild: after.isChild,
      expected: preview.expectations,
    );
    if (!mounted) return;
    if (result.rejected) {
      _toast(
        result.rejectMessage.isEmpty ? '清理请求已失效，未执行' : result.rejectMessage,
      );
      await _refresh();
      return;
    }
    await _refresh();
    final parts = <String>[
      '设备级清理完成：清理 ${result.clearedEntries} 项',
      '实际回收 ${formatDownloadSize(result.reclaimedBytes)}',
      if (result.skippedEntries > 0)
        '跳过 ${result.skippedEntries} 项（保留/播放中/状态已变化）',
    ];
    _toast(parts.join('，'));
  }

  Future<void> _compressDeviceStreamCache() async {
    final cache = _cache;
    if (cache == null) return;
    if (_isChild) {
      _toast('儿童档案不能执行设备级缓存压缩');
      return;
    }
    if (!mounted) return;
    final current = _resolveCurrentProfile();
    if (current.isChild) {
      _toast('当前档案为儿童档案，不能执行设备级缓存压缩');
      return;
    }
    final ok = await _confirm(
      '设备级按配额压缩',
      '将按配额（${_settings.cacheQuotaMb} MB）淘汰设备上所有档案未保留、未在播放的缓存条目'
          '（含其他档案与共享条目）；保留项、播放中、归属待确认旧条目与离线副本不会受影响。',
      '设备级压缩',
    );
    if (!ok) return;
    if (!mounted) return;
    final after = _resolveCurrentProfile();
    if (after.isChild || after.memberId != current.memberId) {
      _toast(after.isChild ? '当前档案已切换为儿童档案，设备级压缩已取消' : '当前档案已变化，设备级压缩已取消');
      await _refresh();
      return;
    }
    final result = await cache.compressDeviceToQuota(
      quotaMb: _settings.cacheQuotaMb,
      actingMemberId: after.memberId,
      isChild: after.isChild,
    );
    if (!mounted) return;
    if (result.rejected) {
      _toast(
        result.rejectMessage.isEmpty ? '压缩请求已失效，未执行' : result.rejectMessage,
      );
      await _refresh();
      return;
    }
    await _refresh();
    if (result.limitBytes <= 0) {
      _toast('缓存配额未启用（0 MB），未执行压缩');
    } else if (result.excessRemainingBytes > 0) {
      _toast(
        '设备级压缩：淘汰 ${result.evictedEntries} 项，回收 '
        '${formatDownloadSize(result.reclaimedBytes)}；仍超出配额 '
        '${formatDownloadSize(result.excessRemainingBytes)}',
      );
    } else {
      _toast(
        '设备级压缩：淘汰 ${result.evictedEntries} 项，实际回收 '
        '${formatDownloadSize(result.reclaimedBytes)}',
      );
    }
  }

  Future<void> _convertCacheEntry(StreamCacheEntryInfo entry) async {
    final cache = _cache;
    final manager = _manager;
    if (cache == null || manager == null) return;
    if (!entry.convertible) {
      _toast(
        entry.notConvertibleReason.isNotEmpty
            ? entry.notConvertibleReason
            : '该缓存条目不完整或不允许转为离线副本',
      );
      return;
    }
    final dir = videoDownloadDir();
    if (dir.trim().isEmpty) {
      _toast('下载目录不可用，无法转为离线副本');
      return;
    }
    final identity = widget.identityForEntry?.call(entry);
    if (identity == null || identity.validate() != null) {
      _toast('缺少可靠的作品/剧集身份，不能将缓存转为离线副本');
      return;
    }
    if (identity.memberId != _memberId) {
      _toast('缓存条目不归属于当前档案，不能转为离线副本');
      return;
    }
    if (entry.ownerUncertain ||
        (entry.owner.isNotEmpty && entry.owner != _memberId)) {
      _toast('缓存条目不归属于当前档案或归属无法确认，不能转为离线副本');
      return;
    }
    if (!mounted) return;
    final current = _resolveCurrentProfile();
    if (current.memberId != _memberId || current.isChild != _isChild) {
      _toast('当前档案已变化，转换已取消');
      await _refresh();
      return;
    }
    final title =
        widget.titleForEntry?.call(entry) ??
        '缓存-${entry.key.substring(0, entry.key.length >= 8 ? 8 : entry.key.length)}';
    final ext = downloadExtensionForContentType(entry.contentType);
    final target = allocateDownloadPathForExtension(dir, title, ext);
    if (target.trim().isEmpty) {
      _toast('无法分配离线副本路径');
      return;
    }
    final result = await cache.convertToOffline(
      key: entry.key,
      targetPath: target,
      memberId: _memberId,
    );
    if (!result.ok) {
      _toast(result.message.isEmpty ? '转换失败' : result.message);
      await _refresh();
      return;
    }
    final record = await manager.registerConvertedCacheCopyVerified(
      title: title,
      targetPath: target,
      bytes: result.bytes,
      sha256: result.sha256,
      identity: identity,
    );
    if (record == null) {
      // 登记失败时清理刚复制的文件，避免留下孤立文件。
      await deleteDownloadFile(target);
      _toast('转换结果未能登记为离线副本，已清理临时文件');
      await _refresh();
      return;
    }
    _toast('已转为离线副本（${formatDownloadSize(result.bytes)}），并保留原缓存');
    await _refresh();
  }

  Future<void> _deleteOrphan(LocalDownloadFile file) async {
    final manager = _manager;
    if (manager == null) return;
    if (_isChild) {
      _toast('儿童档案不能查看或删除未登记文件');
      return;
    }
    final ok = await _confirm(
      file.partial ? '删除未完成的文件' : '删除文件',
      '将删除「${file.name}」，无法恢复。仅未登记且不受保护的受控目录文件可删除。',
      '删除',
    );
    if (!ok) return;
    final outcome = await manager.deleteOrphanFile(
      file.path,
      actingMemberId: _memberId,
    );
    await _refresh();
    if (outcome.deleted) {
      _toast('文件已删除，回收 ${formatDownloadSize(outcome.reclaimedBytes)}');
    } else {
      _toast(outcome.message.isEmpty ? '文件未删除' : outcome.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = _manager;
    if (manager == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final theme = Theme.of(context);
        final visibility = manager.visibleRecords(
          memberId: _memberId,
          isChild: _isChild,
          allowUnowned: widget.allowUnowned,
        );
        final owned = visibility.owned;
        final unowned = visibility.legacyUnowned;
        final offlineRecords = [
          for (final r in owned)
            if (r.resourceKind != DownloadResourceKind.externalOriginal) r,
        ];
        final externalRecords = [
          for (final r in owned)
            if (r.resourceKind == DownloadResourceKind.externalOriginal) r,
        ];
        final visibleCount = offlineRecords.length + externalRecords.length;
        // 儿童档案不展示未登记文件（可能是其他档案或原片残留）。
        final files = _isChild
            ? const <LocalDownloadFile>[]
            : _orphanFiles(manager);
        final done = owned
            .where((r) => r.status == VideoDownloadStatus.completed)
            .length;
        final active = owned
            .where(
              (r) =>
                  r.status == VideoDownloadStatus.downloading ||
                  r.status == VideoDownloadStatus.queued,
            )
            .length;
        final dir = videoDownloadDir();
        final remaining = _remainingBytes;
        return Scaffold(
          appBar: AppBar(
            title: const Text('下载管理'),
            actions: [
              PopupMenuButton<String>(
                key: const ValueKey('downloads-bulk-menu'),
                tooltip: '批量操作',
                onSelected: (value) {
                  if (value == 'clear') {
                    unawaited(_clearScoped(manager, deleteFiles: false));
                  } else if (value == 'delete') {
                    unawaited(_clearScoped(manager, deleteFiles: true));
                  } else if (value == 'compress') {
                    unawaited(_compressCache());
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    key: ValueKey('downloads-bulk-clear'),
                    value: 'clear',
                    child: Text('清除本档案记录（保留文件）'),
                  ),
                  PopupMenuItem(
                    key: ValueKey('downloads-bulk-delete'),
                    value: 'delete',
                    child: Text('删除本档案可清理副本'),
                  ),
                  PopupMenuItem(
                    key: ValueKey('downloads-bulk-compress'),
                    value: 'compress',
                    child: Text('按配额压缩流式缓存'),
                  ),
                ],
              ),
              const WindowChromeButtons(),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                _SummaryCard(
                  records: visibleCount + unowned.length,
                  completed: done,
                  active: active,
                  cacheBytes: _cacheBytes,
                  cacheEntries: _cacheEntries,
                  remainingBytes: remaining,
                  prefetchMode: _settings.prefetch.mode,
                ),
                if (dir.isEmpty) ...[
                  const SizedBox(height: 10),
                  _HintBanner(
                    icon: Icons.warning_amber_rounded,
                    message: '下载目录不可用：边播缓存未启用，暂时无法保存新下载。',
                    color: theme.colorScheme.error,
                  ),
                ],
                const SizedBox(height: 14),
                _SectionHeader(
                  title: '离线副本',
                  trailing: _CountBadge(
                    text: '${offlineRecords.length} 个',
                    visible: offlineRecords.isNotEmpty,
                  ),
                ),
                if (offlineRecords.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: EmptyState(
                      icon: Icons.download_done_rounded,
                      title: '还没有离线副本',
                      message:
                          '在播放器底栏点下载按钮，即可把当前视频保存到边播缓存目录下的 '
                          'downloads 文件夹；校验通过后可断网播放。',
                      compact: true,
                    ),
                  )
                else
                  for (final record in offlineRecords) ...[
                    OfflineRecordTile(
                      key: ValueKey('record-${record.id}'),
                      record: record,
                      speed: _speedOf(record.id),
                      onPause: () {
                        manager.pause(record.id);
                        _toast('已暂停，重启后仍保持暂停');
                      },
                      onResume: () => _act(() => manager.resume(record.id)),
                      onRetry: () => _act(() => manager.retry(record.id)),
                      onRepair: () => unawaited(_repairRecord(manager, record)),
                      onReauthorize: () =>
                          _act(() => manager.reauthorize(record.id)),
                      onPlayOffline: () => unawaited(_playOffline(record)),
                      onOpenFolder: () => openDownloadFolder(
                        record.directory.isEmpty ? dir : record.directory,
                      ),
                      onDeleteManagedCopy: () =>
                          unawaited(_deleteManagedCopy(manager, record)),
                      onRemoveRecord: () =>
                          unawaited(_removeRecord(manager, record)),
                      onToggleRetained: () {
                        manager.setRetained(record.id, !record.retained);
                        _toast(record.retained ? '已取消保留' : '已设为保留');
                      },
                    ),
                    const SizedBox(height: 8),
                  ],
                if (externalRecords.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _SectionHeader(
                    title: '外部原片',
                    trailing: _CountBadge(
                      text: '${externalRecords.length} 个',
                      visible: true,
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 6),
                    child: Text(
                      '外部原片只登记来源与占用，不属于下载缓存，任何清理操作都不会删除它。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  for (final record in externalRecords) ...[
                    OfflineRecordTile(
                      key: ValueKey('external-${record.id}'),
                      record: record,
                      speed: 0,
                      onOpenFolder: record.filePath.isEmpty
                          ? null
                          : () => openDownloadFolder(
                              record.directory.isEmpty ? dir : record.directory,
                            ),
                      onRemoveRecord: () =>
                          unawaited(_removeRecord(manager, record)),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
                if (unowned.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _SectionHeader(
                    title: '未归属的旧任务',
                    trailing: _CountBadge(
                      text: '${unowned.length} 个',
                      visible: true,
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 6),
                    child: Text(
                      '这些旧任务没有可靠的成员归属，不会自动分配给任何成员，也不会被自动清理；'
                      '请由有权用户明确认领或重新授权。',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  for (final record in unowned) ...[
                    OfflineRecordTile(
                      key: ValueKey('legacy-${record.id}'),
                      record: record,
                      speed: _speedOf(record.id),
                      onPause: record.active
                          ? () => manager.pause(record.id)
                          : null,
                      onResume: record.canResume
                          ? () => _act(() => manager.resume(record.id))
                          : null,
                      onRetry: record.status == VideoDownloadStatus.failed
                          ? () => _act(() => manager.retry(record.id))
                          : null,
                      onRepair: record.needsRepair
                          ? () => unawaited(_repairRecord(manager, record))
                          : null,
                      onReauthorize: () =>
                          _act(() => manager.reauthorize(record.id)),
                      onOpenFolder: record.filePath.isEmpty
                          ? null
                          : () => openDownloadFolder(
                              record.directory.isEmpty ? dir : record.directory,
                            ),
                      onRemoveRecord: () =>
                          unawaited(_removeRecord(manager, record)),
                      onClaim: () => unawaited(_claimLegacy(manager, record)),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
                AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: files.isEmpty
                      ? const SizedBox.shrink()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 8),
                            _SectionHeader(
                              title: '下载目录中的其他文件',
                              trailing: _CountBadge(
                                text: '${files.length} 个',
                                visible: true,
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.only(bottom: 6),
                              child: Text(
                                '这些文件没有对应的下载记录（例如已清除记录，或上次中断留下的半截文件）。',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            for (final file in files)
                              _OrphanTile(
                                key: ValueKey('file-${file.path}'),
                                file: file,
                                onDelete: () => unawaited(_deleteOrphan(file)),
                              ),
                          ],
                        ),
                ),
                const SizedBox(height: 10),
                _SectionHeader(
                  title: '流式临时缓存',
                  trailing: _CountBadge(
                    text: '$_cacheEntries 个分片',
                    visible: _cacheEntries > 0,
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.speed_rounded),
                  title: Text('已缓存 ${formatDownloadSize(_cacheBytes)}'),
                  subtitle: Text(
                    '播放时顺手缓存的分片；仅完整且允许保留的缓存可转为离线副本。'
                    '本档案名下可清理 ${formatDownloadSize(_memberCacheBytes)}'
                    '（$_memberCacheEntries 项）；按成员清理不会影响其他档案、共享、'
                    '已保留、播放中与离线副本。',
                  ),
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('compress-stream-cache'),
                        onPressed: _memberCacheEntries > 0
                            ? () => unawaited(_compressCache())
                            : null,
                        child: const Text('本档案按配额压缩'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('clear-stream-cache'),
                        onPressed: _memberCacheEntries > 0
                            ? () => unawaited(_clearStreamCache())
                            : null,
                        child: const Text('清理本档案'),
                      ),
                    ],
                  ),
                ),
                if (!_isChild)
                  ListTile(
                    key: const ValueKey('device-cache-scope'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.storage_rounded),
                    title: const Text('设备级空间管理（所有档案）'),
                    subtitle: Text(
                      '设备级清理/压缩会影响所有档案未保留、未在播放的缓存（含共享条目），'
                      '儿童档案不可用；归属待确认的旧条目默认跳过。'
                      '${_uncertainCacheEntries > 0 ? '当前有 $_uncertainCacheEntries 项归属待确认条目。' : ''}',
                    ),
                    trailing: Wrap(
                      spacing: 4,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('device-compress-stream-cache'),
                          onPressed: () =>
                              unawaited(_compressDeviceStreamCache()),
                          child: const Text('设备级压缩'),
                        ),
                        OutlinedButton(
                          key: const ValueKey('device-clear-stream-cache'),
                          onPressed: () => unawaited(_clearDeviceStreamCache()),
                          child: const Text('设备级清理'),
                        ),
                      ],
                    ),
                  ),
                for (final entry in _visibleCacheEntries(_cacheItems))
                  CacheEntryTile(
                    entry: entry,
                    onRetain: () => unawaited(
                      _actCache(() async {
                        final ok =
                            await _cache?.retainKey(
                              entry.key,
                              owner: _memberId,
                            ) ??
                            false;
                        _toast(ok ? '已保留该缓存条目' : '保留失败');
                      }),
                    ),
                    onRelease: () => unawaited(
                      _actCache(() async {
                        final ok =
                            await _cache?.releaseKey(
                              entry.key,
                              actingMemberId: _memberId,
                              isChild: _isChild,
                            ) ??
                            false;
                        _toast(ok ? '已取消保留' : '取消保留失败（可能已变化或不属于当前档案）');
                      }),
                    ),
                    onConvertToOffline: () =>
                        unawaited(_convertCacheEntry(entry)),
                    onRemove: () => unawaited(
                      _actCache(() async {
                        final reclaimed =
                            await _cache?.removeEntry(
                              entry.key,
                              actingMemberId: _memberId,
                              isChild: _isChild,
                            ) ??
                            0;
                        _toast(
                          reclaimed > 0
                              ? '已删除缓存条目，回收 ${formatDownloadSize(reclaimed)}'
                              : '未删除（可能已保留、播放中、属于其他档案或已变化）',
                        );
                      }),
                    ),
                  ),
                const SizedBox(height: 6),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_open_rounded),
                  title: const Text('下载目录'),
                  subtitle: Text(
                    '${dir.isEmpty ? '未启用（需要先开启边播边缓存）' : dir}'
                    '${remaining == null ? '' : ' · 剩余空间 ${formatDownloadSize(remaining)}'}',
                  ),
                  trailing: dir.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '打开下载目录',
                          onPressed: () => openDownloadFolder(dir),
                          icon: const Icon(Icons.open_in_new_rounded),
                        ),
                ),
                const SizedBox(height: 8),
                ExpansionTile(
                  key: const ValueKey('download-policy-expansion'),
                  tilePadding: EdgeInsets.zero,
                  title: const Text('缓存保留与连播预取策略'),
                  subtitle: Text(
                    '预取：${_settings.prefetch.mode.label} · '
                    '自动看完清理：${_settings.autoCleanWatched ? '开启' : '关闭'}',
                  ),
                  children: [
                    PrefetchControls(
                      settings: _settings.prefetch,
                      onChanged: (next) => unawaited(
                        _saveSettings(_settings.copyWith(prefetch: next)),
                      ),
                    ),
                    const SizedBox(height: 8),
                    DownloadPolicyControls(
                      settings: _settings,
                      onChanged: (next) => unawaited(_saveSettings(next)),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _actCache(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _toast('操作失败：$e');
    }
    await _refresh();
  }
}

class _SpeedSample {
  const _SpeedSample({
    required this.bytes,
    required this.at,
    required this.speed,
  });

  final int bytes;
  final int at;
  final double speed;
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.records,
    required this.completed,
    required this.active,
    required this.cacheBytes,
    required this.cacheEntries,
    required this.remainingBytes,
    required this.prefetchMode,
  });

  final int records;
  final int completed;
  final int active;
  final int cacheBytes;
  final int cacheEntries;
  final int? remainingBytes;
  final PrefetchMode prefetchMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    final title = records == 0 ? '暂无下载' : '已完成 $completed / $records 个任务';
    final remaining = remainingBytes == null
        ? '剩余空间未知'
        : '剩余 ${formatDownloadSize(remainingBytes!)}';
    final subtitle =
        '缓存 ${formatDownloadSize(cacheBytes)} · $cacheEntries 个分片 · $remaining · '
        '预取${prefetchMode.label}';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: active > 0 ? 0.11 : 0.07),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.download_rounded, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  active > 0 ? '$active 个任务下载/排队中 · $subtitle' : subtitle,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HintBanner extends StatelessWidget {
  const _HintBanner({
    required this.icon,
    required this.message,
    required this.color,
  });

  final IconData icon;
  final String message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(fontSize: 12, color: color)),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Row(
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.text, required this.visible});

  final String text;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return visible
        ? Text(text, style: theme.textTheme.labelSmall)
        : const SizedBox.shrink();
  }
}

class _OrphanTile extends StatelessWidget {
  const _OrphanTile({super.key, required this.file, required this.onDelete});

  final LocalDownloadFile file;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(
        file.partial
            ? Icons.pause_circle_outline_rounded
            : Icons.movie_outlined,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              file.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (file.partial) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: theme.colorScheme.tertiary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '未完成',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.tertiary,
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        '${formatDownloadSize(file.size)} · ${_formatTime(file.modified)}',
      ),
      trailing: IconButton(
        tooltip: '删除文件',
        onPressed: onDelete,
        icon: const Icon(Icons.delete_outline_rounded),
      ),
    );
  }
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}
