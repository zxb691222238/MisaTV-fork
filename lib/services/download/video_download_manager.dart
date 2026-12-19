import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_log.dart';
import '../../models/video_download.dart';
import '../../models/video_download_record.dart';
import '../local_store.dart';
import '../playback/playback_progress.dart';
import '../relay/local_relay.dart';
import 'download_adapters.dart';
import 'download_file_ops.dart';
import 'download_identity.dart';
import 'download_resume.dart';
import 'download_scope.dart';
import 'download_settings.dart';
import 'download_storage_guard.dart';
import 'video_download_service.dart';

/// 批量下载入队项（携带稳定身份，不能只靠标题/地址）。
class DownloadBatchItem {
  const DownloadBatchItem({
    required this.title,
    required this.url,
    this.sourceUrl,
    this.headers = const <String, String>{},
    this.provider = '',
    this.hls = false,
    this.identity,
    this.resourceKind = DownloadResourceKind.offlineCopy,
    this.retained = false,
  });

  final String title;
  final String url;
  final String? sourceUrl;
  final Map<String, String> headers;
  final String provider;
  final bool hls;
  final DownloadRequestIdentity? identity;
  final DownloadResourceKind resourceKind;
  final bool retained;
}

class DownloadBatchItemResult {
  const DownloadBatchItemResult({
    this.record,
    this.created = false,
    this.duplicate = false,
    this.error = '',
  });

  final VideoDownloadRecord? record;
  final bool created;
  final bool duplicate;
  final String error;

  bool get ok => error.isEmpty;
}

class DownloadBatchResult {
  const DownloadBatchResult(this.items);

  final List<DownloadBatchItemResult> items;

  int get added => items.where((item) => item.created).length;
  int get duplicates => items.where((item) => item.duplicate).length;
  int get failed => items.where((item) => !item.ok).length;
}

/// 手动下载的编排：持久化记录、串起下载任务，并提供暂停 / 继续 / 重试 /
/// 删除 / 认领 / 批量入队。
///
/// MISA-05-01 起：
/// - 新任务必须带稳定身份（[DownloadRequestIdentity]），记录保存成员归属、
///   来源范围、作品/集/版本、资源类别与校验状态；
/// - 重启/重试续传时通过 [sourceRefresh] 适配器按原来源重新解析地址，
///   绝不静默换集、换成员或扩大访问权限；
/// - 清缓存、移除任务、删除托管副本是三种不同操作；删除文件必须通过
///   [DownloadStorageGuard] 校验。
/// 单条下载文件重验结果（重启后/打开离线播放前）。
class DownloadFileVerification {
  const DownloadFileVerification({
    required this.recordId,
    required this.ok,
    required this.reason,
    required this.message,
    this.sizeBytes = 0,
  });

  final String recordId;
  final bool ok;
  final DownloadDeleteBlockReason reason;
  final String message;
  final int sizeBytes;

  String get reasonWire => reason.name;

  Map<String, dynamic> toJson() => {
    'recordId': recordId,
    'ok': ok,
    'reason': reason.name,
    'message': message,
    'sizeBytes': sizeBytes,
  };
}

class VideoDownloadManager extends ChangeNotifier {
  VideoDownloadManager(
    this._store, {
    this.sourceRefresh,
    this.storageGuard,
    this.settingsStore,
    this.managedRootsProvider,
    this.inUsePathsProvider,
    this.sharedPathsProvider,
    this.freeSpaceProvider,
    this.currentMemberIdProvider,
    this.allowsDownloadOperationProvider,
    this.maxConcurrent = 2,
  });

  final LocalStore _store;
  final List<VideoDownloadRecord> _records = [];
  final Map<String, VideoDownloadTask> _tasks = {};
  final Map<String, VoidCallback> _listeners = {};
  final Set<String> _preparing = <String>{};
  bool _loaded = false;
  Timer? _saveTimer;
  int _idCounter = 0;
  int _reclaimedBytes = 0;

  /// A 提供的来源刷新适配器；可在构造后赋值。
  OfflineSourceRefresh? sourceRefresh;

  /// 自定义删除守卫；默认使用托管下载目录 + 注入的在用/共享路径。
  DownloadStorageGuard? storageGuard;

  /// 下载设置存储（看完清理默认关闭；按成员隔离）。
  DownloadSettingsStore? settingsStore;

  /// 受控下载目录提供者；为空时使用 [videoDownloadDir]。
  List<String> Function()? managedRootsProvider;

  /// 正在播放/写入/占用的路径（A 的 activePlaybackPaths + 活跃任务）。
  Set<String> Function()? inUsePathsProvider;

  /// 外部共享引用路径（A 的 sharedResourceRefs）。
  Set<String> Function()? sharedPathsProvider;

  Future<int?> Function(String dir)? freeSpaceProvider;

  /// A 提供的当前档案 id；批量/删除/认领/重试执行时复核。
  String? Function()? currentMemberIdProvider;

  /// A 提供的操作权限（surface: downloads / delete / claim / download）。
  bool Function(String surface)? allowsDownloadOperationProvider;

  /// 已清除记录/受保护文件路径（tombstone，持久化在下载目录）。
  final Set<String> _protectedPaths = <String>{};
  bool _protectedLoaded = false;
  Future<void>? _protectedLoading;

  /// 停止任务并等待回调的等待者。
  final Map<String, List<Completer<void>>> _stopWaiters = {};
  final Set<String> _stopRequested = <String>{};

  /// 本会话内已通过文件重验的记录戳（路径|大小|修改时间）。
  final Map<String, String> _verifiedStamps = {};

  /// 完播清理时仍被占用而登记的待复核项（按记录 ID）。
  ///
  /// 只保存原身份（记录 ID、成员、作品、规范集号、版本），不含路径或地址；
  /// 变更时持久化到下载目录 `.misa_watched_holds.json`，重启后加载并保守
  /// 核对（[ensureWatchedCleanupsLoaded]/[resumePendingWatchedCleanupsOnRestart]）。
  /// 重启本身不自动删除任何文件，只有条件全部确认后才按原身份清理一份。
  final Map<String, WatchedCleanupHold> _watchedHolds =
      <String, WatchedCleanupHold>{};
  bool _watchedHoldsLoaded = false;
  Future<void>? _watchedHoldsLoading;

  /// 文件重验进行中的 Future，避免重复并发。
  Future<List<DownloadFileVerification>>? _verifyingFuture;

  /// 同时运行的任务数上限（其余排队）。
  final int maxConcurrent;

  /// 按创建时间倒序的记录（内部可变，对外只读）。
  List<VideoDownloadRecord> get records =>
      UnmodifiableListView<VideoDownloadRecord>(_records);

  bool get hasActive => _tasks.isNotEmpty || _preparing.isNotEmpty;

  /// 累计实际回收字节（删除托管副本 / 清记录并删文件）。
  int get reclaimedBytes => _reclaimedBytes;

  void resetReclaimedBytes() => _reclaimedBytes = 0;

  VideoDownloadRecord? byId(String id) {
    for (final record in _records) {
      if (record.id == id) return record;
    }
    return null;
  }

  /// 当前成员可见的记录（成员隔离；未归属旧任务仅非儿童且明确允许时返回）。
  DownloadVisibility visibleRecords({
    required String memberId,
    required bool isChild,
    bool allowUnowned = false,
  }) => visibleDownloadRecords(
    _records,
    memberId: memberId,
    isChild: isChild,
    allowUnowned: allowUnowned,
  );

  /// 从本地存储恢复记录；上次没下完的任务标记为「已暂停」，不自动启动。
  void loadIfNeeded() {
    if (_loaded) return;
    _loaded = true;
    final raw = _store.loadVideoDownloadRecords();
    final migration = migrateLegacyDownloadRecords(raw);
    _records
      ..clear()
      ..addAll(migration.records);
    var changed = migration.changed;
    for (final record in _records) {
      if (record.status == VideoDownloadStatus.downloading) {
        record
          ..status = VideoDownloadStatus.paused
          ..interrupted = true
          ..stage = '已暂停（上次未完成）';
        changed = true;
      } else if (record.status == VideoDownloadStatus.queued) {
        record
          ..status = VideoDownloadStatus.paused
          ..interrupted = true
          ..stage = '已暂停（上次排队未开始）';
        changed = true;
      }
    }
    if (changed) _saveNow();
    unawaited(_ensureProtectedLoaded());
    unawaited(_ensureWatchedHoldsLoaded());
    // 重启后对已完成记录重新核验文件；失败会标记校验失败并保留修复入口。
    unawaited(verifyCompletedFiles());
  }

  /// 独立播放器窗口关闭后重新读盘：把子窗口新写的记录合并进来。
  ///
  /// 同 id 以内存中的为准（本窗口可能正在下载，不能被打断或回退进度）。
  void mergeFromStore() {
    final persisted = migrateLegacyDownloadRecords(
      _store.loadVideoDownloadRecords(),
    ).records;
    final known = {for (final record in _records) record.id};
    var added = false;
    for (final record in persisted) {
      if (known.contains(record.id)) continue;
      if (record.status == VideoDownloadStatus.downloading) {
        record
          ..status = VideoDownloadStatus.paused
          ..interrupted = true
          ..stage = '已暂停（上次未完成）';
      } else if (record.status == VideoDownloadStatus.queued) {
        record
          ..status = VideoDownloadStatus.paused
          ..interrupted = true
          ..stage = '已暂停（上次排队未开始）';
      }
      _records.add(record);
      added = true;
    }
    if (!added) return;
    _records.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    notifyListeners();
    _saveSoon();
  }

  /// 当前档案是否仍是 [memberId] 且有权执行 [surface]；返回 null 表示允许。
  String? _memberRejection(String memberId, {String surface = 'download'}) {
    final member = memberId.trim();
    if (member.isEmpty) return '缺少发起成员';
    final current = currentMemberIdProvider?.call();
    if (currentMemberIdProvider != null && current != member) {
      return '当前档案已切换，已拒绝为其他成员执行操作';
    }
    final allowed = allowsDownloadOperationProvider?.call(surface);
    if (allowsDownloadOperationProvider != null && allowed != true) {
      return '当前档案没有下载或访问该内容的许可';
    }
    return null;
  }

  String? _recordAccessRejection(VideoDownloadRecord record) {
    if (record.ownership == DownloadOwnership.member) {
      return _memberRejection(record.memberId, surface: 'download');
    }
    if (allowsDownloadOperationProvider != null &&
        allowsDownloadOperationProvider!.call('download') != true) {
      return '当前档案没有下载或访问该内容的许可';
    }
    return null;
  }

  /// 操作者/权限复核（服务层独立校验，不依赖页面先筛选）。
  ({DownloadDeleteBlockReason reason, String message}) _actorRejection({
    String? actingMemberId,
    required String recordMemberId,
    required bool legacyUnowned,
    required String surface,
    bool allowUnowned = false,
  }) {
    final current = currentMemberIdProvider?.call();
    final actor = actingMemberId?.trim();
    if (currentMemberIdProvider != null && current == null) {
      return (
        reason: DownloadDeleteBlockReason.memberChanged,
        message: '无法确认当前档案，已拒绝操作',
      );
    }
    if (currentMemberIdProvider != null &&
        current!.isNotEmpty &&
        actor != null &&
        actor.isNotEmpty &&
        current != actor) {
      return (
        reason: DownloadDeleteBlockReason.memberChanged,
        message: '当前档案已切换，已拒绝操作',
      );
    }
    if (legacyUnowned) {
      if (!allowUnowned) {
        return (
          reason: DownloadDeleteBlockReason.unowned,
          message: '旧任务没有成员归属，请先认领后再操作',
        );
      }
      if (allowsDownloadOperationProvider?.call(surface) != true &&
          allowsDownloadOperationProvider != null) {
        return (
          reason: DownloadDeleteBlockReason.permissionDenied,
          message: '当前档案没有执行该操作的许可',
        );
      }
      return (reason: DownloadDeleteBlockReason.none, message: '');
    }
    if (actor != null && actor.isNotEmpty && actor != recordMemberId) {
      return (
        reason: DownloadDeleteBlockReason.notOwned,
        message: '该任务属于其他档案，已拒绝操作',
      );
    }
    if (current != null && current.isNotEmpty && current != recordMemberId) {
      return (
        reason: DownloadDeleteBlockReason.notOwned,
        message: '该任务属于其他档案，已拒绝操作',
      );
    }
    if (allowsDownloadOperationProvider != null &&
        allowsDownloadOperationProvider!.call(surface) != true) {
      return (
        reason: DownloadDeleteBlockReason.permissionDenied,
        message: '当前档案没有执行该操作的许可',
      );
    }
    return (reason: DownloadDeleteBlockReason.none, message: '');
  }

  List<String> _managedRoots() {
    final roots = <String>[];
    final override = managedRootsProvider?.call();
    if (override != null) roots.addAll(override);
    if (roots.isEmpty) {
      final dir = videoDownloadDir();
      if (dir.trim().isNotEmpty) roots.add(dir);
    }
    return roots;
  }

  Set<String> _protectedPathsForGuard() => Set<String>.unmodifiable(
    _protectedPaths.map((path) => normalizeDownloadPath(path)),
  );

  String _protectedFilePath() {
    final dir = videoDownloadDir();
    if (dir.trim().isEmpty) return '';
    return p.join(dir, '.misa_download_protected.json');
  }

  Future<void> _ensureProtectedLoaded() {
    if (_protectedLoaded) return Future<void>.value();
    final pending = _protectedLoading;
    if (pending != null) return pending;
    final task = _loadProtectedPaths();
    _protectedLoading = task;
    return task;
  }

  Future<void> _loadProtectedPaths() async {
    try {
      final file = _protectedFilePath();
      if (file.isNotEmpty) {
        final raw = await readDownloadText(file);
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map && decoded['paths'] is List) {
            for (final item in decoded['paths'] as List) {
              final value = item?.toString().trim() ?? '';
              if (value.isNotEmpty) _protectedPaths.add(value);
            }
          }
        }
      }
    } catch (_) {
    } finally {
      _protectedLoaded = true;
      _protectedLoading = null;
    }
  }

  Future<void> _saveProtectedPaths() async {
    final file = _protectedFilePath();
    if (file.isEmpty) return;
    try {
      await writeDownloadText(
        file,
        jsonEncode({'version': 1, 'paths': _protectedPaths.toList()..sort()}),
      );
    } catch (_) {}
  }

  Future<void> _protectPath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    await _ensureProtectedLoaded();
    final normalized = normalizeDownloadPath(trimmed);
    if (_protectedPaths.add(normalized)) {
      await _saveProtectedPaths();
    }
  }

  Future<void> _unprotectPath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    await _ensureProtectedLoaded();
    final normalized = normalizeDownloadPath(trimmed);
    final lower = normalized.toLowerCase();
    final removed = _protectedPaths
        .where((item) => item.toLowerCase() == lower)
        .toList();
    if (removed.isEmpty) return;
    _protectedPaths.removeAll(removed);
    await _saveProtectedPaths();
  }

  /// 当前受保护路径（只读，供证据/测试）。
  Set<String> get protectedPaths => Set<String>.unmodifiable(_protectedPaths);

  // ---- 完播清理待复核项的持久化与重启恢复 ----

  /// 待复核登记文件：优先使用受控下载目录，其次边播缓存下的 downloads。
  /// 只写身份字段（无路径、无地址、无凭据）。
  String _watchedHoldsFilePath() {
    final roots = _managedRoots();
    final dir = roots.isNotEmpty ? roots.first : videoDownloadDir();
    if (dir.trim().isEmpty) return '';
    return p.join(dir, '.misa_watched_holds.json');
  }

  Future<void> _ensureWatchedHoldsLoaded() {
    if (_watchedHoldsLoaded) return Future<void>.value();
    final pending = _watchedHoldsLoading;
    if (pending != null) return pending;
    final task = _loadWatchedHolds();
    _watchedHoldsLoading = task;
    return task;
  }

  Future<void> _loadWatchedHolds() async {
    try {
      final file = _watchedHoldsFilePath();
      if (file.isNotEmpty) {
        final raw = await readDownloadText(file);
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map && decoded['holds'] is List) {
            for (final item in decoded['holds'] as List) {
              final hold = WatchedCleanupHold.tryFromJson(item);
              if (hold != null) _watchedHolds[hold.recordId] = hold;
            }
          }
        }
      }
    } catch (_) {
    } finally {
      _watchedHoldsLoaded = true;
      _watchedHoldsLoading = null;
    }
    // 加载后只做保守核对：记录缺失/身份变化/保留/外部原片/未完成/非离线副本
    // 的登记直接移除（不删除文件）；其余保留，等待释放或显式恢复复核。
    if (_reconcileWatchedHolds()) {
      await _saveWatchedHolds();
    }
  }

  bool _reconcileWatchedHolds() {
    var changed = false;
    for (final hold in _watchedHolds.values.toList()) {
      final record = byId(hold.recordId);
      final matches =
          record != null &&
          record.ownership == DownloadOwnership.member &&
          record.memberId == hold.memberId &&
          record.workId == hold.workId &&
          canonicalEpisodeToken(record.episodeToken) == hold.episodeToken &&
          (record.versionId ?? '').trim() == hold.versionId &&
          !record.retained &&
          record.resourceKind == DownloadResourceKind.offlineCopy &&
          record.status == VideoDownloadStatus.completed &&
          record.verification == DownloadVerification.verified;
      if (!matches) {
        _watchedHolds.remove(hold.recordId);
        changed = true;
      }
    }
    return changed;
  }

  Future<void> _saveWatchedHolds() async {
    final file = _watchedHoldsFilePath();
    if (file.isEmpty) return;
    try {
      await writeDownloadText(
        file,
        jsonEncode(<String, dynamic>{
          'version': 1,
          'holds': <Map<String, dynamic>>[
            for (final hold in _watchedHolds.values) hold.toJson(),
          ],
        }),
      );
    } catch (_) {}
  }

  /// 等待持久化的待复核登记加载并完成保守核对（供宿主启动时/测试调用）。
  Future<void> ensureWatchedCleanupsLoaded() async {
    loadIfNeeded();
    await _ensureWatchedHoldsLoaded();
  }

  String _newId() {
    final base = DateTime.now().microsecondsSinceEpoch;
    var id = base.toString();
    while (byId(id) != null) {
      _idCounter++;
      id = '${base}_$_idCounter';
    }
    return id;
  }

  VideoDownloadRecord _createRecord({
    required String title,
    required String url,
    required String sourceUrl,
    required Map<String, String> headers,
    required String provider,
    required bool hls,
    required DownloadRequestIdentity? identity,
    required DownloadResourceKind resourceKind,
    required bool retained,
    required bool queued,
  }) {
    final dir = videoDownloadDir();
    final now = DateTime.now().millisecondsSinceEpoch;
    final fileName = sanitizeDownloadFileName(title);
    final owned = identity != null;
    return VideoDownloadRecord(
      id: _newId(),
      title: fileName,
      url: url,
      sourceUrl: sourceUrl,
      headers: headers,
      provider: provider,
      hls: hls,
      directory: dir,
      filePath: hls ? '' : allocateDownloadPath(dir, fileName, sourceUrl),
      stage: queued ? '排队中…' : '准备中…',
      status: queued
          ? VideoDownloadStatus.queued
          : VideoDownloadStatus.downloading,
      createdAt: now,
      updatedAt: now,
      ownership: owned
          ? DownloadOwnership.member
          : DownloadOwnership.legacyUnowned,
      memberId: identity?.memberId ?? '',
      scopeKind: identity?.scopeKind ?? '',
      subscriptionId: identity?.subscriptionId ?? '',
      mediaScopeId: identity?.mediaScopeId ?? '',
      workId: identity?.workId ?? '',
      episodeToken: identity == null
          ? ''
          : canonicalEpisodeToken(identity.episodeToken),
      versionId: identity?.versionId,
      sourceKey: identity?.sourceKey ?? '',
      vodId: identity?.vodId ?? '',
      resourceKind: owned ? resourceKind : DownloadResourceKind.legacyUnknown,
      retained: retained,
      persistSource: !owned,
    );
  }

  /// 开始下载当前视频；返回的任务可交给进度弹窗展示。
  ///
  /// 新调用应传入 [identity]（发起成员/范围/作品/集/版本）。旧调用不传身份时
  /// 仍可工作，但记录归为「无可靠归属的旧任务」，不会分配给任何成员。
  VideoDownloadTask start({
    required String title,
    required String url,
    String? sourceUrl,
    Map<String, String> headers = const {},
    String provider = '',
    bool hls = false,
    DownloadRequestIdentity? identity,
    DownloadResourceKind resourceKind = DownloadResourceKind.offlineCopy,
    bool retained = false,
  }) {
    loadIfNeeded();
    if (kIsWeb) throw StateError('浏览器版不支持下载视频，请使用桌面版');
    final dir = videoDownloadDir();
    if (dir.trim().isEmpty) {
      throw StateError('还没有可用的下载目录（边播缓存未启用）');
    }
    if (identity == null) {
      throw StateError('缺少稳定身份，无法开始下载（不会落成无主旧任务）');
    }
    final invalid = identity.validate();
    if (invalid != null) {
      throw ArgumentError.value(identity, 'identity', invalid);
    }
    final memberRejection = _memberRejection(identity.memberId);
    if (memberRejection != null) {
      throw StateError(memberRejection);
    }
    final record = _createRecord(
      title: title,
      url: url,
      sourceUrl: sourceUrl ?? url,
      headers: headers,
      provider: provider,
      hls: hls,
      identity: identity,
      resourceKind: resourceKind,
      retained: retained,
      queued: false,
    );
    _records.insert(0, record);
    notifyListeners();
    _saveSoon();
    return _spawn(record);
  }

  /// 批量选集：按稳定身份去重，超过并发上限的任务进入队列。
  DownloadBatchResult enqueueBatch(List<DownloadBatchItem> items) {
    loadIfNeeded();
    final results = <DownloadBatchItemResult>[];
    var changed = false;
    if (kIsWeb) {
      for (final _ in items) {
        results.add(const DownloadBatchItemResult(error: '浏览器版不支持下载视频，请使用桌面版'));
      }
      return DownloadBatchResult(results);
    }
    final dir = videoDownloadDir();
    for (final item in items) {
      final identity = item.identity;
      if (identity == null) {
        results.add(const DownloadBatchItemResult(error: '缺少稳定身份，无法加入批量下载'));
        continue;
      }
      final invalid = identity.validate();
      if (invalid != null) {
        results.add(DownloadBatchItemResult(error: invalid));
        continue;
      }
      if (dir.trim().isEmpty) {
        results.add(
          const DownloadBatchItemResult(error: '还没有可用的下载目录（边播缓存未启用）'),
        );
        continue;
      }
      if (item.url.trim().isEmpty && sourceRefresh == null) {
        results.add(const DownloadBatchItemResult(error: '缺少下载地址，且没有来源刷新适配器'));
        continue;
      }
      final memberRejection = _memberRejection(identity.memberId);
      if (memberRejection != null) {
        results.add(DownloadBatchItemResult(error: memberRejection));
        continue;
      }
      final canonicalToken = canonicalEpisodeToken(identity.episodeToken);
      final key =
          '${identity.memberId}|${identity.scopeKind}|'
          '${identity.subscriptionId}|${identity.mediaScopeId}|'
          '${identity.workId}|$canonicalToken|${identity.versionId ?? ''}';
      VideoDownloadRecord? existing;
      for (final record in _records) {
        if (record.identityKey == key) {
          existing = record;
          break;
        }
      }
      if (existing != null) {
        results.add(DownloadBatchItemResult(record: existing, duplicate: true));
        continue;
      }
      final record = _createRecord(
        title: item.title,
        url: item.url,
        sourceUrl: item.sourceUrl ?? item.url,
        headers: item.headers,
        provider: item.provider,
        hls: item.hls,
        identity: identity,
        resourceKind: item.resourceKind,
        retained: item.retained,
        queued: true,
      );
      _records.insert(0, record);
      results.add(DownloadBatchItemResult(record: record, created: true));
      changed = true;
    }
    if (changed) {
      notifyListeners();
      _saveSoon();
      _pumpQueue();
    }
    return DownloadBatchResult(results);
  }

  /// 用户手动暂停：重启后保持暂停，不会被自动恢复。
  void pause(String id) {
    loadIfNeeded();
    final record = byId(id);
    if (record == null) return;
    final task = _tasks[id];
    if (task != null) {
      record
        ..pausedByUser = true
        ..updatedAt = DateTime.now().millisecondsSinceEpoch;
      task.pause();
      notifyListeners();
      _saveSoon();
      return;
    }
    if (record.status == VideoDownloadStatus.queued ||
        record.status == VideoDownloadStatus.downloading) {
      record
        ..status = VideoDownloadStatus.paused
        ..pausedByUser = true
        ..interrupted = false
        ..stage = '已暂停'
        ..updatedAt = DateTime.now().millisecondsSinceEpoch;
      notifyListeners();
      _saveNow();
    }
  }

  /// 重新开始一个暂停 / 失败 / 被取消的任务。
  Future<void> resume(String id, {String reason = 'resume'}) async {
    loadIfNeeded();
    final record = byId(id);
    if (record == null || _tasks.containsKey(id) || _preparing.contains(id)) {
      return;
    }
    if (record.status == VideoDownloadStatus.completed) return;
    if (record.status == VideoDownloadStatus.queued) return;
    final rejection = _recordAccessRejection(record);
    if (rejection != null) {
      _markRefreshFailure(
        record,
        DownloadFailureCode.permissionDenied,
        rejection,
      );
      return;
    }
    _stopRequested.remove(record.id);
    if (record.directory.trim().isEmpty) {
      record.directory = videoDownloadDir();
    }
    if (!record.hls && record.filePath.trim().isEmpty) {
      record.filePath = allocateDownloadPath(
        record.directory,
        record.title,
        record.sourceUrl.isNotEmpty ? record.sourceUrl : record.url,
      );
    }
    record
      ..pausedByUser = false
      ..interrupted = false
      ..error = ''
      ..failureCode = DownloadFailureCode.none
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    final active = _tasks.length + _preparing.length;
    if (maxConcurrent > 0 && active >= maxConcurrent) {
      record
        ..status = VideoDownloadStatus.queued
        ..stage = '排队中…';
      notifyListeners();
      _saveSoon();
      return;
    }
    record
      ..status = VideoDownloadStatus.downloading
      ..stage = '准备中…';
    notifyListeners();
    _saveSoon();
    _preparing.add(record.id);
    try {
      await _startRecord(record, reason: reason, refreshUrl: true);
    } finally {
      _preparing.remove(record.id);
      _completeStopWaiters(record.id);
      if (!_disposed) _pumpQueue();
    }
  }

  /// 失败 / 取消任务的重试（与 resume 相同，但刷新原因记为 retry）。
  Future<void> retry(String id) => resume(id, reason: 'retry');

  /// 旧任务重新授权 / 重新解析来源。
  Future<void> reauthorize(String id) => resume(id, reason: 'expired');

  /// 把已校验的缓存转换结果登记为离线副本记录（已完成 + 已校验）。
  ///
  /// 仅接受有可靠身份、位于受控下载目录、非链接且大小与摘要匹配的文件；
  /// 校验失败不登记，并清理本次产生的目标文件，避免留下孤立文件。
  VideoDownloadRecord? registerConvertedCacheCopy({
    required String title,
    required String targetPath,
    required int bytes,
    required String sha256,
    DownloadRequestIdentity? identity,
    bool retained = true,
  }) {
    loadIfNeeded();
    final dir = videoDownloadDir();
    final target = targetPath.trim();
    if (dir.trim().isEmpty || target.isEmpty) return null;
    if (bytes <= 0 || sha256.trim().isEmpty) return null;
    if (identity == null) return null;
    final invalid = identity.validate();
    if (invalid != null) return null;
    final rejection = _memberRejection(identity.memberId, surface: 'download');
    if (rejection != null) return null;
    final normalized = normalizeDownloadPath(target);
    if (!isPathInsideRoot(dir, normalized)) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final record = VideoDownloadRecord(
      id: _newId(),
      title: sanitizeDownloadFileName(title),
      url: '',
      sourceUrl: '',
      hls: false,
      directory: dir,
      filePath: target,
      receivedBytes: bytes,
      totalBytes: bytes,
      stage: '已转为离线副本',
      status: VideoDownloadStatus.completed,
      createdAt: now,
      updatedAt: now,
      ownership: DownloadOwnership.member,
      memberId: identity.memberId,
      scopeKind: identity.scopeKind,
      subscriptionId: identity.subscriptionId,
      mediaScopeId: identity.mediaScopeId,
      workId: identity.workId,
      episodeToken: canonicalEpisodeToken(identity.episodeToken),
      versionId: identity.versionId,
      sourceKey: identity.sourceKey,
      vodId: identity.vodId,
      resourceKind: DownloadResourceKind.offlineCopy,
      retained: retained,
      verification: DownloadVerification.verified,
      contentSha256: sha256.trim().toLowerCase(),
      verifiedAt: now,
      verifiedBytes: bytes,
      persistSource: false,
    );
    _records.insert(0, record);
    notifyListeners();
    _saveNow();
    return record;
  }

  /// 登记前校验转换出的文件（异步；页面转换成功后调用）。
  Future<VideoDownloadRecord?> registerConvertedCacheCopyVerified({
    required String title,
    required String targetPath,
    required int bytes,
    required String sha256,
    DownloadRequestIdentity? identity,
    bool retained = true,
  }) async {
    loadIfNeeded();
    final dir = videoDownloadDir();
    final target = targetPath.trim();
    if (dir.trim().isEmpty || target.isEmpty) return null;
    // 身份缺失/不属于当前成员时直接拒绝，不删除目标文件（可能属于他人）；
    // 页面只会在自己刚转换出的目标文件上调用并负责清理。
    if (identity == null || identity.validate() != null) {
      return null;
    }
    final rejection = _memberRejection(identity.memberId, surface: 'download');
    if (rejection != null) {
      return null;
    }
    final info = await inspectDownloadPath(target);
    final normalized = normalizeDownloadPath(target);
    final inside = isPathInsideRoot(dir, normalized);
    final safe =
        info.exists &&
        !info.isDirectory &&
        !info.isLink &&
        inside &&
        (info.realPath.isEmpty || isPathInsideRoot(dir, info.realPath));
    if (!safe || info.size != bytes) {
      if (inside && !info.isLink && !info.isDirectory) {
        await deleteFileIfExists(target);
      }
      return null;
    }
    String actualSha = '';
    try {
      actualSha = await sha256OfFile(target);
    } catch (_) {
      actualSha = '';
    }
    if (actualSha.toLowerCase() != sha256.trim().toLowerCase()) {
      if (inside && !info.isLink && !info.isDirectory) {
        await deleteFileIfExists(target);
      }
      return null;
    }
    return registerConvertedCacheCopy(
      title: title,
      targetPath: target,
      bytes: bytes,
      sha256: actualSha,
      identity: identity,
      retained: retained,
    );
  }

  /// 仅认领一个无归属旧任务给指定成员（不改变文件、不复制任务）。
  bool claimLegacy(
    String id, {
    required String memberId,
    String? actingMemberId,
    bool isChild = false,
  }) {
    loadIfNeeded();
    final member = memberId.trim();
    if (member.isEmpty) return false;
    if (isChild) return false;
    final actor = actingMemberId?.trim();
    if (actor != null && actor.isNotEmpty && actor != member) return false;
    final rejection = _memberRejection(member, surface: 'claim');
    if (rejection != null) return false;
    final record = byId(id);
    if (record == null) return false;
    if (record.ownership != DownloadOwnership.legacyUnowned) return false;
    record
      ..ownership = DownloadOwnership.member
      ..memberId = member
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _saveNow();
    return true;
  }

  /// 设置 / 取消「保留」标记（保留项不会被自动清理）。
  bool setRetained(String id, bool retained) {
    loadIfNeeded();
    final record = byId(id);
    if (record == null) return false;
    if (record.retained == retained) return true;
    record
      ..retained = retained
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _saveNow();
    return true;
  }

  /// 当前可用的剩余磁盘空间；无法判断时返回 null。
  Future<int?> remainingDiskBytes() async {
    final dir = videoDownloadDir();
    final provider = freeSpaceProvider;
    if (provider != null) return provider(dir);
    if (dir.trim().isEmpty) return null;
    return freeDiskBytes(dir);
  }

  void _pumpQueue() {
    if (kIsWeb) return;
    if (_disposed) return;
    while (maxConcurrent <= 0 ||
        _tasks.length + _preparing.length < maxConcurrent) {
      VideoDownloadRecord? next;
      for (final record in _records.reversed) {
        if (record.status == VideoDownloadStatus.queued &&
            !_preparing.contains(record.id) &&
            !_stopRequested.contains(record.id)) {
          next = record;
          break;
        }
      }
      if (next == null) break;
      final record = next;
      _preparing.add(record.id);
      record
        ..status = VideoDownloadStatus.downloading
        ..stage = '准备中…'
        ..updatedAt = DateTime.now().millisecondsSinceEpoch;
      notifyListeners();
      _saveSoon();
      unawaited(
        _startRecord(
          record,
          reason: 'batch',
          refreshUrl: record.url.isEmpty,
        ).whenComplete(() {
          _preparing.remove(record.id);
          _completeStopWaiters(record.id);
          if (!_disposed) _pumpQueue();
        }),
      );
    }
  }

  /// 解析来源并启动任务。[refreshUrl] = true 时先经适配器（或旧中继重写）
  /// 刷新地址；失败明确记录原因，不换集、不换成员。
  Future<void> _startRecord(
    VideoDownloadRecord record, {
    required String reason,
    required bool refreshUrl,
  }) async {
    if (_disposed) {
      _preparing.remove(record.id);
      return;
    }
    if (_stopRequested.contains(record.id)) return;
    final preRejection = _recordAccessRejection(record);
    if (preRejection != null) {
      _markRefreshFailure(
        record,
        DownloadFailureCode.permissionDenied,
        preRejection,
      );
      return;
    }
    if (refreshUrl) {
      final failure = await _resolveUrl(record, reason: reason);
      if (_disposed) return;
      if (_stopRequested.contains(record.id)) return;
      if (failure != null) {
        _markRefreshFailure(record, failure.$1, failure.$2);
        return;
      }
    }
    if (_disposed) return;
    if (_stopRequested.contains(record.id)) return;
    final postRejection = _recordAccessRejection(record);
    if (postRejection != null) {
      _markRefreshFailure(
        record,
        DownloadFailureCode.permissionDenied,
        postRejection,
      );
      return;
    }
    if (_tasks.containsKey(record.id)) return;
    if (record.status != VideoDownloadStatus.downloading) return;
    if (record.url.trim().isEmpty) {
      _markRefreshFailure(
        record,
        DownloadFailureCode.sourceUnavailable,
        '缺少可用的下载地址（需要来源刷新适配器）',
      );
      return;
    }
    _spawn(record);
  }

  void _markRefreshFailure(
    VideoDownloadRecord record,
    DownloadFailureCode code,
    String message,
  ) {
    record
      ..status = VideoDownloadStatus.failed
      ..failureCode = code
      ..error = message
      ..stage = '无法刷新下载地址'
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _saveNow();
  }

  /// 返回 null 表示成功；否则返回 (失败码, 说明)。
  Future<(DownloadFailureCode, String)?> _resolveUrl(
    VideoDownloadRecord record, {
    required String reason,
  }) async {
    final preRejection = _recordAccessRejection(record);
    if (preRejection != null) {
      return (DownloadFailureCode.permissionDenied, preRejection);
    }
    final refresh = sourceRefresh;
    if (refresh == null) {
      // 没有适配器：旧行为，只重写本地中继前缀（保留旧记录地址）。
      record.url = _refreshUrl(record);
      if (record.url.trim().isEmpty) {
        return (DownloadFailureCode.sourceUnavailable, '缺少可用的下载地址（需要来源刷新适配器）');
      }
      return null;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final request = OfflineSourceRefreshRequest(
      requestId: 'refresh-${record.id}-$now',
      memberId: record.memberId,
      scopeKind: record.scopeKind,
      subscriptionId: record.subscriptionId,
      mediaScopeId: record.mediaScopeId,
      workId: record.workId,
      episodeToken: record.episodeToken,
      versionId: record.versionId,
      provider: record.provider,
      reason: reason,
      requestedAtMs: now,
      sourceUrl: record.sourceUrl,
    );
    OfflineSourceRefreshResult? result;
    try {
      result = await refresh(request);
    } catch (_) {
      return (DownloadFailureCode.sourceUnavailable, '来源刷新失败，请稍后重试');
    }
    if (result == null) {
      record.url = _refreshUrl(record);
      if (record.url.trim().isEmpty) {
        return (DownloadFailureCode.sourceUnavailable, '来源未返回可用地址，请重新授权后再试');
      }
      return null;
    }
    final postRejection = _recordAccessRejection(record);
    if (postRejection != null) {
      return (DownloadFailureCode.permissionDenied, postRejection);
    }
    if (!result.ok) {
      final code = DownloadFailureCode.fromWire(result.failureCode);
      return (
        code == DownloadFailureCode.none
            ? DownloadFailureCode.sourceUnavailable
            : code,
        result.message.trim().isNotEmpty ? result.message : code.message,
      );
    }
    // 身份复核：来源返回的身份必须与原任务一致，否则拒绝替换。
    if (result.workId.trim().isNotEmpty &&
        result.workId.trim() != record.workId) {
      return (DownloadFailureCode.sourceChanged, '来源返回的作品与原任务不一致，已拒绝续传');
    }
    if (result.episodeToken.trim().isNotEmpty &&
        result.episodeToken.trim() != record.episodeToken) {
      return (DownloadFailureCode.sourceChanged, '来源返回的剧集与原任务不一致，已拒绝续传');
    }
    if (result.versionId != null && result.versionId != record.versionId) {
      return (DownloadFailureCode.sourceChanged, '来源返回的版本与原任务不一致，已拒绝续传');
    }
    record.url = result.url.trim();
    if (result.headers.isNotEmpty) {
      record.headers.addAll(result.headers);
    }
    return null;
  }

  /// 按创建的记录实际执行下载并接上进度监听。
  VideoDownloadTask _spawn(VideoDownloadRecord record) {
    final task = VideoDownloadTask.start(
      url: record.url,
      sourceUrl: record.sourceUrl,
      headers: record.headers,
      fileName: record.title,
      hls: record.hls,
      outputDir: record.directory.isEmpty ? null : record.directory,
      targetPath: record.hls ? null : record.filePath,
      resume: DownloadResumeState(
        localBytes: record.receivedBytes,
        expectedTotal: record.totalBytes,
        etag: record.etag,
        lastModified: record.lastModified,
        hlsFingerprint: record.hlsFingerprint,
        hlsCompletedSegments: record.completedSegments,
        hlsCompletedBytes: record.receivedBytes,
      ),
    );
    _attach(record.id, task);
    return task;
  }

  /// 用原始线路地址重新生成中继下载地址；拿不到就沿用记录里的地址。
  String _refreshUrl(VideoDownloadRecord record) {
    final relay = LocalRelay.instance;
    if (!relay.running) return record.url;
    if (!record.url.startsWith('${relay.baseUrl}/play')) return record.url;
    final source = record.sourceUrl.trim();
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(source)) {
      return record.url;
    }
    final rewritten = relay.playUrl(
      source,
      headers: record.headers,
      provider: record.provider,
    );
    return rewritten.isEmpty ? record.url : rewritten;
  }

  Set<String> _inUsePathsNow({String? excludeRecordId}) {
    final out = <String>{};
    final injected = inUsePathsProvider?.call();
    if (injected != null) out.addAll(injected);
    for (final record in _records) {
      if (record.id == excludeRecordId) continue;
      if (_tasks.containsKey(record.id) || _preparing.contains(record.id)) {
        final path = record.filePath.trim();
        if (path.isNotEmpty) out.add(path);
      }
    }
    return out;
  }

  DownloadStorageGuard _guard() =>
      storageGuard ??
      DownloadStorageGuard(
        managedRootsProvider: _managedRoots,
        inUsePathsProvider: _inUsePathsNow,
        sharedPathsProvider: sharedPathsProvider ?? (() => const <String>{}),
        protectedPathsProvider: _protectedPathsForGuard,
      );

  /// 删除该任务的托管文件（经守卫）；返回实际结果与回收字节。
  Future<DownloadDeleteOutcome> deleteRecordFile(
    VideoDownloadRecord record, {
    bool allowUnowned = false,
    bool allowRetained = false,
    List<VideoDownloadRecord>? allRecords,
  }) async {
    await _ensureProtectedLoaded();
    final outcome = await _guard().deleteRecordFile(
      record: record,
      allRecords: allRecords ?? List<VideoDownloadRecord>.from(_records),
      allowUnowned: allowUnowned,
      allowRetained: allowRetained,
    );
    if (outcome.deleted) {
      _reclaimedBytes += outcome.reclaimedBytes;
      await _unprotectPath(record.filePath);
    }
    return outcome;
  }

  /// 删除明确选择的托管离线副本（保留任务记录，可重新下载）。
  Future<DownloadDeleteOutcome> deleteManagedCopy(
    String id, {
    bool allowUnowned = false,
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final record = byId(id);
    if (record == null) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.missing,
        message: '任务不存在',
      );
    }
    final rejection = _actorRejection(
      actingMemberId: actingMemberId,
      recordMemberId: record.memberId,
      legacyUnowned: record.ownership == DownloadOwnership.legacyUnowned,
      surface: 'delete',
      allowUnowned: allowUnowned,
    );
    if (rejection.reason != DownloadDeleteBlockReason.none) {
      return DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: rejection.reason,
        message: rejection.message,
      );
    }
    if (_tasks.containsKey(id) || _preparing.contains(id)) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.inUse,
        message: '任务正在下载，请先暂停或取消',
      );
    }
    final outcome = await deleteRecordFile(record, allowUnowned: allowUnowned);
    if (outcome.deleted) {
      record
        ..status = VideoDownloadStatus.paused
        ..pausedByUser = true
        ..stage = '本地副本已删除'
        ..filePath = ''
        ..receivedBytes = 0
        ..totalBytes = 0
        ..completedSegments = 0
        ..totalSegments = 0
        ..verification = DownloadVerification.unverified
        ..contentSha256 = ''
        ..verifiedAt = 0
        ..verifiedBytes = 0
        ..failureCode = DownloadFailureCode.none
        ..error = ''
        ..updatedAt = DateTime.now().millisecondsSinceEpoch;
      _verifiedStamps.remove(id);
      notifyListeners();
      _saveNow();
    }
    return outcome;
  }

  /// 移除任务记录并返回结果；[deleteFile] = true 时按守卫删除该任务自己的
  /// 托管文件。保留项、外部原片、在播/占用、共享文件、未归属旧任务不会被
  /// 删除或失去保护信息。
  Future<DownloadDeleteOutcome> removeWithResult(
    String id, {
    bool deleteFile = true,
    bool allowRetained = false,
    bool allowUnowned = false,
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final record = byId(id);
    if (record == null) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.missing,
        message: '任务不存在',
      );
    }
    final rejection = _actorRejection(
      actingMemberId: actingMemberId,
      recordMemberId: record.memberId,
      legacyUnowned: record.ownership == DownloadOwnership.legacyUnowned,
      surface: deleteFile ? 'delete' : 'removeRecord',
      allowUnowned: allowUnowned,
    );
    if (rejection.reason != DownloadDeleteBlockReason.none) {
      return DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: rejection.reason,
        message: rejection.message,
      );
    }
    if (record.retained && !allowRetained) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.protectedRetained,
        message: '该下载已设为保留，请先取消保留再清理',
      );
    }
    final stopped = await _stopTaskAndWait(id);
    if (!stopped) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.taskStopFailed,
        message: '任务仍在写入，未能安全停止，请稍后重试',
      );
    }
    if (deleteFile) {
      final outcome = await deleteRecordFile(
        record,
        allowUnowned: allowUnowned,
        allowRetained: allowRetained,
      );
      if (!outcome.allowed) {
        _pumpQueue();
        return outcome;
      }
      if (!outcome.deleted) {
        record
          ..status = VideoDownloadStatus.paused
          ..pausedByUser = true
          ..stage = '删除失败，可重试'
          ..updatedAt = DateTime.now().millisecondsSinceEpoch;
        notifyListeners();
        _saveNow();
        _pumpQueue();
        return outcome;
      }
      _records.remove(record);
      _verifiedStamps.remove(id);
      notifyListeners();
      _saveNow();
      _pumpQueue();
      return outcome;
    }
    _records.remove(record);
    _verifiedStamps.remove(id);
    if (record.filePath.trim().isNotEmpty) {
      await _protectPath(record.filePath);
    }
    notifyListeners();
    _saveNow();
    _pumpQueue();
    return DownloadDeleteOutcome(
      allowed: true,
      deleted: false,
      reclaimedBytes: 0,
      reason: DownloadDeleteBlockReason.none,
      message: '',
    );
  }

  /// 移除任务记录；[deleteFile] = true 时按守卫删除该任务自己的托管文件。
  Future<void> remove(
    String id, {
    bool deleteFile = true,
    bool allowRetained = false,
    String? actingMemberId,
  }) async {
    await removeWithResult(
      id,
      deleteFile: deleteFile,
      allowRetained: allowRetained,
      actingMemberId: actingMemberId,
    );
  }

  /// 只移除任务记录，不触碰任何文件（用户明确选择「移除记录」）。
  ///
  /// 文件会保留保护信息（tombstone），不会因为记录被撤销就变成可随手删除
  /// 的孤立文件。
  Future<void> removeTask(
    String id, {
    String? actingMemberId,
    bool allowUnowned = true,
  }) async {
    await removeWithResult(
      id,
      deleteFile: false,
      allowUnowned: allowUnowned,
      actingMemberId: actingMemberId,
    );
  }

  /// 兼容旧调用的全局清记录；页面批量操作已改为按成员作用域执行
  /// （[previewScopeClear] / [executeScopeClear]），不会跨档案清除。
  Future<void> clearRecords({bool deleteFiles = false}) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final pending = List<VideoDownloadRecord>.from(_records);
    for (final id in List<String>.from(_tasks.keys)) {
      _tasks[id]?.cancel();
      _detach(id);
    }
    _preparing.clear();
    _stopRequested.clear();
    _records.clear();
    notifyListeners();
    _saveNow();
    if (deleteFiles) {
      for (final record in pending) {
        final outcome = await deleteRecordFile(record, allRecords: pending);
        if (!outcome.deleted && record.filePath.trim().isNotEmpty) {
          await _protectPath(record.filePath);
        }
      }
    } else {
      for (final record in pending) {
        if (record.filePath.trim().isNotEmpty) {
          await _protectPath(record.filePath);
        }
      }
    }
  }

  // ---- 作用域清理（B0） ----

  bool _pathMatchesSet(String path, Set<String> values) {
    final target = normalizeDownloadPath(path).toLowerCase();
    final base = target.endsWith('.part')
        ? target.substring(0, target.length - 5)
        : target;
    for (final raw in values) {
      final value = raw.trim();
      if (value.isEmpty) continue;
      final normalized = normalizeDownloadPath(value).toLowerCase();
      final otherBase = normalized.endsWith('.part')
          ? normalized.substring(0, normalized.length - 5)
          : normalized;
      if (normalized == target || otherBase == base || normalized == base) {
        return true;
      }
    }
    return false;
  }

  DownloadDeleteBlockReason _sharedRecordReason(
    VideoDownloadRecord record,
    List<VideoDownloadRecord> allRecords,
  ) {
    final path = record.filePath.trim();
    if (path.isEmpty) return DownloadDeleteBlockReason.none;
    final target = normalizeDownloadPath(path).toLowerCase();
    for (final other in allRecords) {
      if (identical(other, record) || other.id == record.id) continue;
      final otherPath = other.filePath.trim();
      if (otherPath.isEmpty) continue;
      if (normalizeDownloadPath(otherPath).toLowerCase() == target) {
        return DownloadDeleteBlockReason.sharedReference;
      }
    }
    return DownloadDeleteBlockReason.none;
  }

  Future<DownloadPathSnapshot?> _snapshotOfPath(String path) async {
    if (path.trim().isEmpty) return null;
    try {
      final info = await inspectDownloadPath(path);
      return DownloadPathSnapshot(
        normalizedPath: info.path,
        exists: info.exists,
        isDirectory: info.isDirectory,
        isLink: info.isLink,
        realPath: info.realPath,
        size: info.size,
        modifiedMs: info.modifiedMs,
      );
    } catch (_) {
      return null;
    }
  }

  bool _sameSnapshot(DownloadPathSnapshot? a, DownloadPathSnapshot? b) {
    if (a == null || b == null) return false;
    return a.exists == b.exists &&
        a.isDirectory == b.isDirectory &&
        a.isLink == b.isLink &&
        a.size == b.size &&
        a.modifiedMs == b.modifiedMs &&
        normalizeDownloadPath(a.normalizedPath).toLowerCase() ==
            normalizeDownloadPath(b.normalizedPath).toLowerCase() &&
        normalizeDownloadPath(a.realPath).toLowerCase() ==
            normalizeDownloadPath(b.realPath).toLowerCase();
  }

  /// 作用域清理预览：数量、范围、预计字节、逐项跳过原因。
  Future<DownloadScopePlan> previewScopeClear({
    required String memberId,
    bool isChild = false,
    bool deleteFiles = false,
    String scopeKind = '',
    String subscriptionId = '',
    String mediaScopeId = '',
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final scope = DownloadScope(
      memberId: memberId,
      isChild: isChild,
      scopeKind: scopeKind,
      subscriptionId: subscriptionId,
      mediaScopeId: mediaScopeId,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final current = currentMemberIdProvider?.call();
    final actor = actingMemberId?.trim();
    if (memberId.trim().isEmpty ||
        (actor != null && actor.isNotEmpty && actor != memberId) ||
        (currentMemberIdProvider != null && current != memberId) ||
        (allowsDownloadOperationProvider != null &&
            allowsDownloadOperationProvider!.call('delete') != true)) {
      final reason = currentMemberIdProvider != null && current != memberId
          ? DownloadDeleteBlockReason.memberChanged
          : (allowsDownloadOperationProvider != null &&
                    allowsDownloadOperationProvider!.call('delete') != true
                ? DownloadDeleteBlockReason.permissionDenied
                : DownloadDeleteBlockReason.notOwned);
      return DownloadScopePlan(
        scope: scope,
        deleteFiles: deleteFiles,
        items: const [],
        createdAtMs: now,
        rejected: true,
        rejectReason: reason,
        rejectMessage: reason == DownloadDeleteBlockReason.memberChanged
            ? '当前档案已切换，已拒绝清理请求'
            : (reason == DownloadDeleteBlockReason.permissionDenied
                  ? '当前档案没有清理下载的许可'
                  : '缺少有效的档案作用域'),
      );
    }
    final roots = _managedRoots();
    final shared = sharedPathsProvider?.call() ?? const <String>{};
    final allRecords = List<VideoDownloadRecord>.from(_records);
    final items = <DownloadScopePlanItem>[];
    var otherMemberCount = 0;
    var unownedCount = 0;
    for (final record in allRecords) {
      if (record.ownership == DownloadOwnership.legacyUnowned) {
        unownedCount++;
        continue;
      }
      if (!scope.matchesRecord(record)) {
        if (record.ownership == DownloadOwnership.member) otherMemberCount++;
        continue;
      }
      final activeTask =
          _tasks.containsKey(record.id) ||
          _preparing.contains(record.id) ||
          record.status == VideoDownloadStatus.downloading;
      var reason = DownloadDeleteBlockReason.none;
      var message = '';
      var estimated = 0;
      DownloadPathSnapshot? snapshot;
      var previewSha = '';
      void skip(DownloadDeleteBlockReason value, String text) {
        if (reason == DownloadDeleteBlockReason.none) {
          reason = value;
          message = text;
        }
      }

      if (record.resourceKind == DownloadResourceKind.externalOriginal) {
        skip(DownloadDeleteBlockReason.externalOriginal, '外部原片不属于下载缓存，不会被删除');
      } else if (record.resourceKind != DownloadResourceKind.offlineCopy &&
          record.resourceKind != DownloadResourceKind.legacyUnknown) {
        skip(
          DownloadDeleteBlockReason.notManagedCopy,
          '该资源不是托管离线副本，不能作为下载文件清理',
        );
      }
      if (record.retained) {
        skip(DownloadDeleteBlockReason.protectedRetained, '该下载已设为保留，请先取消保留再清理');
      }
      final filePath = record.filePath.trim();
      if (deleteFiles) {
        if (filePath.isEmpty) {
          skip(DownloadDeleteBlockReason.emptyPath, '任务没有关联的本地文件');
        } else {
          snapshot = await _snapshotOfPath(filePath);
          final normalized = normalizeDownloadPath(filePath);
          DownloadPathSnapshot? activePart;
          if (activeTask &&
              (snapshot == null || !snapshot.exists) &&
              roots.isNotEmpty &&
              roots.any((root) => isPathInsideRoot(root, normalized))) {
            final part = await _snapshotOfPath('$filePath.part');
            if (part != null &&
                part.exists &&
                !part.isDirectory &&
                !part.isLink &&
                (part.realPath.isEmpty ||
                    roots.any(
                      (root) => isPathInsideRoot(root, part.realPath),
                    ))) {
              activePart = part;
            }
          }
          if (roots.isEmpty) {
            skip(DownloadDeleteBlockReason.outsideManagedRoot, '没有可用的受控下载目录');
          } else if (!roots.any((root) => isPathInsideRoot(root, normalized))) {
            skip(
              DownloadDeleteBlockReason.outsideManagedRoot,
              '文件不在受控下载目录内，拒绝删除',
            );
          } else if ((snapshot == null || !snapshot.exists) &&
              activePart == null) {
            skip(DownloadDeleteBlockReason.missing, '文件不存在，无需删除');
          } else if (snapshot != null &&
              snapshot.exists &&
              snapshot.isDirectory) {
            skip(DownloadDeleteBlockReason.notAFile, '目标是目录而不是下载文件，拒绝删除');
          } else if (snapshot != null &&
              snapshot.exists &&
              (snapshot.isLink ||
                  (snapshot.realPath.isNotEmpty &&
                      normalizeDownloadPath(snapshot.realPath).toLowerCase() !=
                          normalized.toLowerCase()))) {
            skip(
              DownloadDeleteBlockReason.symlinkOrJunction,
              '文件是符号链接或目录联接，拒绝删除',
            );
          } else if (snapshot != null &&
              snapshot.exists &&
              snapshot.realPath.isNotEmpty &&
              !roots.any(
                (root) => isPathInsideRoot(root, snapshot!.realPath),
              )) {
            skip(
              DownloadDeleteBlockReason.outsideManagedRoot,
              '链接指向受控下载目录之外，拒绝删除',
            );
          } else {
            estimated = (snapshot != null && snapshot.exists)
                ? snapshot.size
                : activePart!.size;
          }
          if (reason == DownloadDeleteBlockReason.none &&
              _pathMatchesSet(
                filePath,
                _inUsePathsNow(excludeRecordId: record.id),
              )) {
            skip(DownloadDeleteBlockReason.inUse, '文件正在播放或被占用，暂不删除');
          }
          if (reason == DownloadDeleteBlockReason.none &&
              _pathMatchesSet(filePath, shared)) {
            skip(
              DownloadDeleteBlockReason.sharedReference,
              '文件被其他任务或共享引用，不能单独删除',
            );
          }
          if (reason == DownloadDeleteBlockReason.none &&
              _sharedRecordReason(record, allRecords) !=
                  DownloadDeleteBlockReason.none) {
            skip(
              DownloadDeleteBlockReason.sharedReference,
              '文件被其他下载任务引用，不能单独删除',
            );
          }
          if (reason == DownloadDeleteBlockReason.none &&
              snapshot != null &&
              snapshot.exists &&
              !snapshot.isDirectory &&
              !snapshot.isLink) {
            // 记录已验证副本的当前摘要，执行时比对，检测文件被替换/篡改。
            final recordedSha = record.contentSha256.trim();
            if (recordedSha.isNotEmpty ||
                record.verification == DownloadVerification.verified) {
              try {
                previewSha = await sha256OfFile(filePath);
              } catch (_) {
                previewSha = '';
              }
            }
          }
        }
      } else {
        if (reason == DownloadDeleteBlockReason.none) {
          if (filePath.isNotEmpty &&
              _pathMatchesSet(
                filePath,
                _inUsePathsNow(excludeRecordId: record.id),
              )) {
            skip(DownloadDeleteBlockReason.inUse, '文件正在播放或被占用，暂不清除记录');
          } else if (filePath.isNotEmpty &&
              _sharedRecordReason(record, allRecords) !=
                  DownloadDeleteBlockReason.none) {
            skip(
              DownloadDeleteBlockReason.sharedReference,
              '文件被其他下载任务引用，不能单独清除记录',
            );
          } else if (filePath.isNotEmpty && _pathMatchesSet(filePath, shared)) {
            skip(
              DownloadDeleteBlockReason.sharedReference,
              '文件被其他任务或共享引用，不能单独清除记录',
            );
          }
        }
      }
      items.add(
        DownloadScopePlanItem(
          recordId: record.id,
          title: record.title,
          filePath: filePath,
          estimatedBytes: estimated,
          skipReason: reason,
          skipMessage: message,
          willDeleteFile:
              deleteFiles && reason == DownloadDeleteBlockReason.none,
          snapshot: snapshot,
          expectedSha256: previewSha,
          activeTask: activeTask,
        ),
      );
    }
    return DownloadScopePlan(
      scope: scope,
      deleteFiles: deleteFiles,
      items: items,
      createdAtMs: now,
      otherMemberCount: otherMemberCount,
      unownedCount: unownedCount,
    );
  }

  /// 执行作用域清理：确认框打开后切档/撤权/文件被替换/占用变化都会在
  /// 执行时重新校验；失效请求拒绝，单项失效跳过；回收字节只计实际删除。
  Future<DownloadScopeClearResult> executeScopeClear(
    DownloadScopePlan plan, {
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final scope = plan.scope;
    final current = currentMemberIdProvider?.call();
    final actor = actingMemberId?.trim();
    DownloadScopeClearResult reject(
      DownloadDeleteBlockReason reason,
      String message,
    ) => DownloadScopeClearResult(
      scope: scope,
      deleteFiles: plan.deleteFiles,
      outcomes: const [],
      reclaimedBytes: 0,
      rejected: true,
      rejectReason: reason,
      rejectMessage: message,
    );
    if (plan.rejected) {
      return reject(plan.rejectReason, plan.rejectMessage);
    }
    if (scope.memberId.trim().isEmpty) {
      return reject(DownloadDeleteBlockReason.notOwned, '缺少有效的档案作用域');
    }
    if ((actor != null && actor.isNotEmpty && actor != scope.memberId) ||
        (currentMemberIdProvider != null && current != scope.memberId)) {
      return reject(
        DownloadDeleteBlockReason.memberChanged,
        '确认期间档案已切换，已拒绝本次清理请求',
      );
    }
    if (allowsDownloadOperationProvider != null &&
        allowsDownloadOperationProvider!.call('delete') != true) {
      return reject(
        DownloadDeleteBlockReason.permissionDenied,
        '当前档案没有清理下载的许可，已拒绝本次清理请求',
      );
    }
    final outcomes = <DownloadScopeItemOutcome>[];
    var reclaimed = 0;
    var changed = false;
    for (final item in plan.items) {
      final record = byId(item.recordId);
      if (!item.actionable) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: item.recordId,
            title: item.title,
            reason: item.skipReason,
            message: item.skipMessage,
          ),
        );
        continue;
      }
      if (record == null) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: item.recordId,
            title: item.title,
            reason: DownloadDeleteBlockReason.recordMissing,
            message: '记录已不存在，无需清理',
          ),
        );
        continue;
      }
      if (!scope.matchesRecord(record)) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.notOwned,
            message: '该任务不属于当前档案作用域，已跳过',
          ),
        );
        continue;
      }
      if (record.resourceKind == DownloadResourceKind.externalOriginal) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.externalOriginal,
            message: '外部原片不属于下载缓存，不会被删除',
          ),
        );
        continue;
      }
      if (record.retained) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.protectedRetained,
            message: '该下载已设为保留，请先取消保留再清理',
          ),
        );
        continue;
      }
      // 任务仍在写入：先安全停止并等待回调，防止删完又写回。
      final stopped = await _stopTaskAndWait(record.id);
      if (!stopped) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.taskStopFailed,
            message: '任务仍在写入，未能安全停止，请稍后重试',
            retryable: true,
          ),
        );
        continue;
      }
      if (plan.deleteFiles) {
        final fresh = await _snapshotOfPath(record.filePath);
        final preview = item.snapshot;
        if (fresh == null || !fresh.exists) {
          if (item.activeTask) {
            // 仍在写入的任务通常只落了 `.part`；已安全停止并等待回调后，
            // 只清理属于该任务的 `.part`（不碰兄弟文件）。
            final partPath = '${record.filePath}.part';
            final partSnap = await _snapshotOfPath(partPath);
            if (partSnap != null &&
                partSnap.exists &&
                !partSnap.isDirectory &&
                !partSnap.isLink) {
              final others = _records
                  .where((r) => r.id != record.id)
                  .toList(growable: false);
              final partOutcome = await _guard().deleteOrphanFile(
                path: partPath,
                allRecords: others,
              );
              if (partOutcome.deleted) {
                _records.remove(record);
                _verifiedStamps.remove(record.id);
                reclaimed += partOutcome.reclaimedBytes;
                changed = true;
                outcomes.add(
                  DownloadScopeItemOutcome(
                    recordId: record.id,
                    title: record.title,
                    reason: DownloadDeleteBlockReason.none,
                    message: '',
                    removedRecord: true,
                    deletedFile: true,
                    reclaimedBytes: partOutcome.reclaimedBytes,
                  ),
                );
              } else if (!partOutcome.allowed) {
                outcomes.add(
                  DownloadScopeItemOutcome(
                    recordId: record.id,
                    title: record.title,
                    reason: partOutcome.reason,
                    message: partOutcome.message,
                  ),
                );
              } else {
                record
                  ..status = VideoDownloadStatus.paused
                  ..pausedByUser = true
                  ..stage = '删除失败，可重试'
                  ..updatedAt = DateTime.now().millisecondsSinceEpoch;
                changed = true;
                outcomes.add(
                  DownloadScopeItemOutcome(
                    recordId: record.id,
                    title: record.title,
                    reason: DownloadDeleteBlockReason.other,
                    message: partOutcome.message.isEmpty
                        ? '临时文件删除失败，可重试'
                        : partOutcome.message,
                    retryable: true,
                  ),
                );
              }
              continue;
            }
            // 任务已停止且没有残留文件：移除记录，不虚报回收字节。
            _records.remove(record);
            _verifiedStamps.remove(record.id);
            changed = true;
            outcomes.add(
              DownloadScopeItemOutcome(
                recordId: record.id,
                title: record.title,
                reason: DownloadDeleteBlockReason.none,
                message: '已停止写入任务，文件已不存在',
                removedRecord: true,
              ),
            );
            continue;
          }
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: DownloadDeleteBlockReason.missing,
              message: '文件已不存在，未删除；记录保留',
            ),
          );
          continue;
        }
        if (!item.activeTask && !_sameSnapshot(preview, fresh)) {
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: DownloadDeleteBlockReason.fileChanged,
              message: '确认期间文件已变化（可能被替换），已拒绝删除',
            ),
          );
          continue;
        }
        if (!item.activeTask && item.expectedSha256.isNotEmpty) {
          String actualSha = '';
          try {
            actualSha = await sha256OfFile(record.filePath);
          } catch (_) {
            actualSha = '';
          }
          if (actualSha.isEmpty || actualSha != item.expectedSha256) {
            outcomes.add(
              DownloadScopeItemOutcome(
                recordId: record.id,
                title: record.title,
                reason: DownloadDeleteBlockReason.fileChanged,
                message: '确认期间文件内容已变化（可能被替换），已拒绝删除',
              ),
            );
            continue;
          }
        }
        final outcome = await deleteRecordFile(record);
        if (!outcome.allowed) {
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: outcome.reason,
              message: outcome.message,
            ),
          );
          continue;
        }
        if (!outcome.deleted) {
          record
            ..status = VideoDownloadStatus.paused
            ..pausedByUser = true
            ..stage = '删除失败，可重试'
            ..updatedAt = DateTime.now().millisecondsSinceEpoch;
          changed = true;
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: DownloadDeleteBlockReason.other,
              message: outcome.message.isEmpty ? '文件删除失败，可重试' : outcome.message,
              retryable: true,
            ),
          );
          continue;
        }
        _records.remove(record);
        _verifiedStamps.remove(record.id);
        reclaimed += outcome.reclaimedBytes;
        changed = true;
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.none,
            message: '',
            removedRecord: true,
            deletedFile: true,
            reclaimedBytes: outcome.reclaimedBytes,
          ),
        );
      } else {
        // 仅清除记录：再次校验占用/共享/保留等保护条件。
        final inUse = _inUsePathsNow(excludeRecordId: record.id);
        final shared = sharedPathsProvider?.call() ?? const <String>{};
        final allRecords = List<VideoDownloadRecord>.from(_records);
        DownloadDeleteBlockReason block = DownloadDeleteBlockReason.none;
        var message = '';
        final path = record.filePath.trim();
        if (path.isNotEmpty && _pathMatchesSet(path, inUse)) {
          block = DownloadDeleteBlockReason.inUse;
          message = '文件正在播放或被占用，暂不清除记录';
        } else if (path.isNotEmpty &&
            _sharedRecordReason(record, allRecords) !=
                DownloadDeleteBlockReason.none) {
          block = DownloadDeleteBlockReason.sharedReference;
          message = '文件被其他下载任务引用，不能单独清除记录';
        } else if (path.isNotEmpty && _pathMatchesSet(path, shared)) {
          block = DownloadDeleteBlockReason.sharedReference;
          message = '文件被其他任务或共享引用，不能单独清除记录';
        }
        if (block != DownloadDeleteBlockReason.none) {
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: block,
              message: message,
            ),
          );
          continue;
        }
        _records.remove(record);
        _verifiedStamps.remove(record.id);
        if (path.isNotEmpty) await _protectPath(path);
        changed = true;
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.none,
            message: '',
            removedRecord: true,
          ),
        );
      }
    }
    if (changed) {
      notifyListeners();
      _saveNow();
      if (!_disposed) _pumpQueue();
    }
    return DownloadScopeClearResult(
      scope: scope,
      deleteFiles: plan.deleteFiles,
      outcomes: outcomes,
      reclaimedBytes: reclaimed,
    );
  }

  /// 删除孤立文件（未登记文件 / 遗留 `.part`）：走统一守卫；曾登记过但
  /// 记录已清除的文件受 tombstone 保护，不会被当作孤立文件删除。
  Future<DownloadDeleteOutcome> deleteOrphanFile(
    String path, {
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    if (actingMemberId != null &&
        currentMemberIdProvider != null &&
        currentMemberIdProvider!.call() != actingMemberId) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.memberChanged,
        message: '当前档案已切换，已拒绝删除',
      );
    }
    if (allowsDownloadOperationProvider != null &&
        allowsDownloadOperationProvider!.call('delete') != true) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.permissionDenied,
        message: '当前档案没有清理下载的许可',
      );
    }
    final outcome = await _guard().deleteOrphanFile(
      path: path,
      allRecords: List<VideoDownloadRecord>.from(_records),
    );
    if (outcome.deleted) {
      _reclaimedBytes += outcome.reclaimedBytes;
      await _unprotectPath(path);
    }
    return outcome;
  }

  // ---- 文件重验 / 修复 / 看完清理（B1/B2） ----

  Future<({DownloadDeleteBlockReason reason, String message})>
  _verifyRecordFile(
    VideoDownloadRecord record, {
    List<String>? rootsOverride,
  }) async {
    final roots = rootsOverride ?? _managedRoots();
    final raw = record.filePath.trim();
    if (raw.isEmpty) {
      return (
        reason: DownloadDeleteBlockReason.emptyPath,
        message: '任务没有关联的本地文件',
      );
    }
    if (roots.isEmpty) {
      return (
        reason: DownloadDeleteBlockReason.outsideManagedRoot,
        message: '没有可用的受控下载目录',
      );
    }
    final normalized = normalizeDownloadPath(raw);
    if (!roots.any((root) => isPathInsideRoot(root, normalized))) {
      return (
        reason: DownloadDeleteBlockReason.outsideManagedRoot,
        message: '文件不在受控下载目录内，拒绝离线播放',
      );
    }
    final info = await inspectDownloadPath(raw);
    if (!info.exists) {
      return (
        reason: DownloadDeleteBlockReason.missing,
        message: '本地文件已缺失（可能被移动或删除），请重新下载',
      );
    }
    if (info.isDirectory) {
      return (
        reason: DownloadDeleteBlockReason.notAFile,
        message: '本地路径不是文件，请重新下载',
      );
    }
    if (info.isLink ||
        (info.realPath.isNotEmpty &&
            normalizeDownloadPath(info.realPath).toLowerCase() !=
                normalized.toLowerCase())) {
      return (
        reason: DownloadDeleteBlockReason.symlinkOrJunction,
        message: '本地文件是符号链接或目录联接，拒绝离线播放',
      );
    }
    if (info.realPath.isNotEmpty &&
        !roots.any((root) => isPathInsideRoot(root, info.realPath))) {
      return (
        reason: DownloadDeleteBlockReason.outsideManagedRoot,
        message: '文件真实路径不在受控下载目录内，拒绝离线播放',
      );
    }
    final expectedSize = record.verifiedBytes > 0
        ? record.verifiedBytes
        : record.totalBytes;
    if (expectedSize > 0 && info.size != expectedSize) {
      return (
        reason: DownloadDeleteBlockReason.fileChanged,
        message: '文件大小与校验记录不一致（可能被截断或替换），请修复或重新下载',
      );
    }
    final expectedSha = record.contentSha256.trim().toLowerCase();
    if (expectedSha.isEmpty) {
      return (
        reason: DownloadDeleteBlockReason.other,
        message: '缺少校验摘要，无法确认文件完整性',
      );
    }
    String actualSha = '';
    try {
      actualSha = (await sha256OfFile(raw)).toLowerCase();
    } catch (_) {
      return (
        reason: DownloadDeleteBlockReason.fileChanged,
        message: '无法读取本地文件以校验完整性',
      );
    }
    if (actualSha != expectedSha) {
      return (
        reason: DownloadDeleteBlockReason.fileChanged,
        message: '文件内容与校验摘要不一致（可能被替换或篡改），请修复或重新下载',
      );
    }
    return (reason: DownloadDeleteBlockReason.none, message: '');
  }

  /// 重新核验已完成记录的文件（重启后/刷新时）：被替换、截断、同长度篡改、
  /// 移动或越界都会标记为校验失败，并保留修复/重新下载入口；不联网。
  Future<List<DownloadFileVerification>> verifyCompletedFiles({
    bool force = false,
  }) {
    final pending = _verifyingFuture;
    if (pending != null) return pending;
    if (!_loaded) loadIfNeeded();
    final afterLoad = _verifyingFuture;
    if (afterLoad != null) return afterLoad;
    final task = _doVerifyCompletedFiles(force: force);
    _verifyingFuture = task;
    return task.whenComplete(() {
      if (identical(_verifyingFuture, task)) _verifyingFuture = null;
    });
  }

  Future<List<DownloadFileVerification>> _doVerifyCompletedFiles({
    required bool force,
  }) async {
    final roots = _managedRoots();
    final results = <DownloadFileVerification>[];
    var changed = false;
    final snapshot = List<VideoDownloadRecord>.from(_records);
    for (final record in snapshot) {
      if (record.status != VideoDownloadStatus.completed ||
          record.verification != DownloadVerification.verified ||
          record.filePath.trim().isEmpty) {
        continue;
      }
      final info = await inspectDownloadPath(record.filePath);
      final stamp =
          '${record.filePath}|${info.exists ? info.size : -1}|${info.modifiedMs}';
      if (!force && _verifiedStamps[record.id] == stamp) continue;
      final check = await _verifyRecordFile(record, rootsOverride: roots);
      results.add(
        DownloadFileVerification(
          recordId: record.id,
          ok: check.reason == DownloadDeleteBlockReason.none,
          reason: check.reason,
          message: check.message,
          sizeBytes: info.exists ? info.size : 0,
        ),
      );
      if (check.reason == DownloadDeleteBlockReason.none) {
        _verifiedStamps[record.id] = stamp;
        continue;
      }
      record
        ..status = VideoDownloadStatus.failed
        ..verification = DownloadVerification.failed
        ..failureCode = DownloadFailureCode.verificationFailed
        ..error = check.message
        ..stage = '校验失败'
        ..updatedAt = DateTime.now().millisecondsSinceEpoch;
      _verifiedStamps.remove(record.id);
      changed = true;
    }
    if (_disposed) return results;
    if (changed) {
      notifyListeners();
      _saveNow();
    }
    return results;
  }

  /// 离线副本按成员、作品、集数与版本找回续播位置（只读，不写历史）。
  ///
  /// - 身份完整可信（归属当前成员、范围合法、workId 完整、episodeToken 可信）：
  ///   用与在线播放相同的进度键查询；命中未看完的位置时返回该位置，
  ///   否则返回 0 并保持 `resume`（由播放入口按无进度/已看完/版本时长不一致
  ///   继续判定，不在这里猜测）。
  /// - 身份缺失或不可信（旧任务、未归属、作品/集 token 不完整）：返回
  ///   `fromStart`，宁可从 0 播放也不借用其他作品/集的保存进度。
  ({int startPositionMs, String resumeMode}) resolveOfflinePlaybackStart(
    VideoDownloadRecord record, {
    required String memberId,
  }) {
    final member = memberId.trim();
    final trusted =
        member.isNotEmpty &&
        record.ownership == DownloadOwnership.member &&
        record.memberId == member &&
        _offlineResumeIdentityComplete(record);
    if (!trusted) return (startPositionMs: 0, resumeMode: 'fromStart');
    final query = PlaybackProgressQuery(
      memberId: member,
      scopeKind: record.scopeKind,
      subscriptionId: record.subscriptionId,
      mediaScopeId: record.mediaScopeId,
      workId: record.workId,
      episodeToken: record.episodeToken,
      versionId: record.versionId,
      allowRecord: true,
    );
    final progress = lookupPlaybackProgress(_store, query);
    if (progress.allowed && !progress.needsChoice && progress.positionMs > 0) {
      return (startPositionMs: progress.positionMs, resumeMode: 'resume');
    }
    return (startPositionMs: 0, resumeMode: 'resume');
  }

  bool _offlineResumeIdentityComplete(VideoDownloadRecord record) {
    final scope = record.scopeKind.trim();
    if (scope != 'subscription' &&
        scope != 'mediaLibrary' &&
        scope != 'mediaServer') {
      return false;
    }
    final work = record.workId.trim();
    if (work.isEmpty) return false;
    if (scope == 'subscription') {
      final parts = work.split('|');
      if (parts.length < 2 ||
          parts[parts.length - 1].trim().isEmpty ||
          parts[parts.length - 2].trim().isEmpty) {
        return false;
      }
    }
    if (!isTrustedEpisodeToken(record.episodeToken)) return false;
    return canonicalEpisodeToken(record.episodeToken).isNotEmpty;
  }

  /// 打开离线播放前复核归属、受控路径与文件完整性；不通过时不交给播放器。
  Future<OfflinePlaybackOpenResult> verifyForOfflinePlayback(
    String id, {
    required String memberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final record = byId(id);
    if (record == null) {
      return const OfflinePlaybackOpenResult(
        status: OfflinePlaybackStatus.missingMedia,
        message: '下载任务不存在',
      );
    }
    if (record.ownership != DownloadOwnership.member ||
        record.memberId != memberId ||
        (currentMemberIdProvider != null &&
            currentMemberIdProvider!.call() != memberId)) {
      return const OfflinePlaybackOpenResult(
        status: OfflinePlaybackStatus.needsPermission,
        message: '当前档案无权播放该离线副本',
      );
    }
    if (record.resourceKind != DownloadResourceKind.offlineCopy) {
      return const OfflinePlaybackOpenResult(
        status: OfflinePlaybackStatus.sourceUnavailable,
        message: '该资源不是托管离线副本',
      );
    }
    if (record.status != VideoDownloadStatus.completed ||
        record.verification != DownloadVerification.verified) {
      final path = record.filePath.trim();
      if (path.isEmpty) {
        return const OfflinePlaybackOpenResult(
          status: OfflinePlaybackStatus.missingMedia,
          message: '本地文件已缺失（可能被移动或删除），请重新下载',
        );
      }
      final info = await inspectDownloadPath(path);
      if (!info.exists) {
        return const OfflinePlaybackOpenResult(
          status: OfflinePlaybackStatus.missingMedia,
          message: '本地文件已缺失（可能被移动或删除），请重新下载',
        );
      }
      return const OfflinePlaybackOpenResult(
        status: OfflinePlaybackStatus.corrupted,
        message: '文件尚未通过完整性校验，请修复或重新下载',
      );
    }
    final check = await _verifyRecordFile(record);
    if (check.reason == DownloadDeleteBlockReason.none) {
      return const OfflinePlaybackOpenResult(
        status: OfflinePlaybackStatus.opened,
      );
    }
    if (_disposed) {
      return OfflinePlaybackOpenResult(
        status: check.reason == DownloadDeleteBlockReason.missing
            ? OfflinePlaybackStatus.missingMedia
            : OfflinePlaybackStatus.corrupted,
        message: check.message,
      );
    }
    record
      ..status = VideoDownloadStatus.failed
      ..verification = DownloadVerification.failed
      ..failureCode = DownloadFailureCode.verificationFailed
      ..error = check.message
      ..stage = '校验失败'
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    _verifiedStamps.remove(record.id);
    notifyListeners();
    _saveNow();
    return OfflinePlaybackOpenResult(
      status: check.reason == DownloadDeleteBlockReason.missing
          ? OfflinePlaybackStatus.missingMedia
          : OfflinePlaybackStatus.corrupted,
      message: check.message,
    );
  }

  /// 修复/重新下载：安全清除损坏的旧副本并重置记录，再按来源重新解析下载。
  Future<DownloadDeleteOutcome> repairRecord(
    String id, {
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final record = byId(id);
    if (record == null) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.missing,
        message: '任务不存在',
      );
    }
    final rejection = _actorRejection(
      actingMemberId: actingMemberId,
      recordMemberId: record.memberId,
      legacyUnowned: record.ownership == DownloadOwnership.legacyUnowned,
      surface: 'delete',
    );
    if (rejection.reason != DownloadDeleteBlockReason.none) {
      return DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: rejection.reason,
        message: rejection.message,
      );
    }
    if (_tasks.containsKey(id) || _preparing.contains(id)) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.inUse,
        message: '任务正在下载，请先暂停或取消',
      );
    }
    final oldPath = record.filePath.trim();
    if (oldPath.isNotEmpty) {
      final outcome = await deleteRecordFile(
        record,
        allowUnowned: record.ownership == DownloadOwnership.legacyUnowned,
        allowRetained: true,
      );
      if (!outcome.allowed &&
          outcome.reason != DownloadDeleteBlockReason.missing &&
          outcome.reason != DownloadDeleteBlockReason.emptyPath) {
        return outcome;
      }
    }
    final dir = record.directory.trim().isEmpty
        ? videoDownloadDir()
        : record.directory.trim();
    if (!record.hls) {
      record.filePath = allocateDownloadPath(
        dir,
        record.title,
        record.sourceUrl.isNotEmpty ? record.sourceUrl : record.url,
      );
    } else {
      record.filePath = '';
    }
    record
      ..status = VideoDownloadStatus.paused
      ..pausedByUser = false
      ..interrupted = false
      ..receivedBytes = 0
      ..totalBytes = 0
      ..completedSegments = 0
      ..totalSegments = 0
      ..verification = DownloadVerification.unverified
      ..contentSha256 = ''
      ..verifiedAt = 0
      ..verifiedBytes = 0
      ..etag = ''
      ..lastModified = ''
      ..hlsFingerprint = ''
      ..failureCode = DownloadFailureCode.none
      ..error = ''
      ..stage = '准备重新下载'
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    _verifiedStamps.remove(id);
    notifyListeners();
    _saveNow();
    await resume(id, reason: 'retry');
    return const DownloadDeleteOutcome(
      allowed: true,
      deleted: true,
      reclaimedBytes: 0,
      reason: DownloadDeleteBlockReason.none,
      message: '',
    );
  }

  /// 当前登记的完播清理待复核项（可按成员过滤；只读副本）。
  List<WatchedCleanupHold> pendingWatchedCleanups({String? memberId}) {
    final member = memberId?.trim() ?? '';
    return [
      for (final hold in _watchedHolds.values)
        if (member.isEmpty || hold.memberId == member) hold,
    ];
  }

  /// 重启后恢复完播延迟清理：加载持久化登记并核对记录身份，再按原条件
  /// 复核（设置开启、当前成员一致且有权限、身份未变、未保留/非外部原片/
  /// 仍是已校验离线副本、文件未被占用）后才清理；任何一项无法确认都保留
  /// 文件与登记，不自动删除。
  Future<WatchedCleanupResult> resumePendingWatchedCleanupsOnRestart({
    required String memberId,
    bool isChild = false,
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureWatchedHoldsLoaded();
    return retryPendingWatchedCleanups(
      memberId: memberId,
      isChild: isChild,
      actingMemberId: actingMemberId,
    );
  }

  /// 看完清理（默认关闭）：由 A 在播放器完播事件中调用；按成员执行，
  /// 跳过保留/未完成/在播/共享/外部原片/未归属；同剧同集存在多个版本
  /// 且未指定版本时无法确定目标，不自动删除；占用时登记待释放后复核。
  Future<WatchedCleanupResult> cleanWatchedForMember({
    required String memberId,
    bool isChild = false,
    required String workId,
    required String episodeToken,
    String scopeKind = '',
    String subscriptionId = '',
    String mediaScopeId = '',
    String? versionId,
    List<String> cacheKeys = const <String>[],
    Future<int> Function(String key)? removeCacheKey,
    String? actingMemberId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    // 等待后台文件重验结束，避免 Windows 上并发读句柄导致删除失败。
    try {
      await verifyCompletedFiles();
    } catch (_) {}
    final settings = await (settingsStore ?? DownloadSettingsStore()).load(
      memberId,
    );
    if (!settings.autoCleanWatched) {
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: false,
        skippedReason: 'disabled',
      );
    }
    final current = currentMemberIdProvider?.call();
    final actor = actingMemberId?.trim();
    if ((actor != null && actor.isNotEmpty && actor != memberId) ||
        (currentMemberIdProvider != null && current != memberId)) {
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: true,
        skippedReason: 'memberChanged',
      );
    }
    if (allowsDownloadOperationProvider != null &&
        allowsDownloadOperationProvider!.call('delete') != true) {
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: true,
        skippedReason: 'permissionDenied',
      );
    }
    final canonicalToken = canonicalEpisodeToken(episodeToken);
    final matched = _records
        .where((record) {
          if (record.ownership != DownloadOwnership.member) return false;
          if (record.memberId != memberId) return false;
          if (record.workId != workId) return false;
          if (canonicalEpisodeToken(record.episodeToken) != canonicalToken) {
            return false;
          }
          if (scopeKind.trim().isNotEmpty &&
              record.scopeKind != scopeKind.trim()) {
            return false;
          }
          if (subscriptionId.trim().isNotEmpty &&
              record.subscriptionId != subscriptionId.trim()) {
            return false;
          }
          if (mediaScopeId.trim().isNotEmpty &&
              record.mediaScopeId != mediaScopeId.trim()) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
    final versionFilter = (versionId ?? '').trim();
    List<VideoDownloadRecord> candidates;
    if (versionFilter.isNotEmpty) {
      candidates = [
        for (final record in matched)
          if ((record.versionId ?? '').trim() == versionFilter) record,
      ];
    } else {
      final versions = <String>{
        for (final record in matched) (record.versionId ?? '').trim(),
      };
      if (versions.length > 1) {
        // 未指定版本且存在多个版本：无法确定清理目标，全部不删。
        final outcomes = [
          for (final record in matched)
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: DownloadDeleteBlockReason.ambiguousTarget,
              message: '同剧同集存在多个下载版本，无法确定清理目标，未自动删除',
            ),
        ];
        return WatchedCleanupResult(
          memberId: memberId,
          enabled: true,
          skippedReason: 'ambiguousTarget',
          outcomes: outcomes,
        );
      }
      candidates = matched;
    }
    // 同一版本存在多份可清理副本时同样无法确定“预期一份”。
    final deletableCount = candidates.where((record) {
      if (record.retained) return false;
      if (record.resourceKind != DownloadResourceKind.offlineCopy) return false;
      return record.status == VideoDownloadStatus.completed &&
          record.verification == DownloadVerification.verified;
    }).length;
    if (deletableCount > 1) {
      final outcomes = [
        for (final record in candidates)
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.ambiguousTarget,
            message: '同剧同集存在多份可清理副本，无法确定清理目标，未自动删除',
          ),
      ];
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: true,
        skippedReason: 'ambiguousTarget',
        outcomes: outcomes,
      );
    }
    final outcomes = <DownloadScopeItemOutcome>[];
    final holds = <WatchedCleanupHold>[];
    var reclaimed = 0;
    var deletedRecords = 0;
    var deletedFiles = 0;
    var changed = false;
    var holdsChanged = false;
    for (final record in candidates) {
      if (record.retained) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.protectedRetained,
            message: '已保留的下载不会被看完清理',
          ),
        );
        continue;
      }
      if (record.resourceKind == DownloadResourceKind.externalOriginal) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.externalOriginal,
            message: '外部原片不会被自动清理',
          ),
        );
        continue;
      }
      if (record.resourceKind != DownloadResourceKind.offlineCopy) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.notManagedCopy,
            message: '仅托管离线副本参与完播自动清理',
          ),
        );
        continue;
      }
      if (record.status != VideoDownloadStatus.completed ||
          record.verification != DownloadVerification.verified) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.notCompleted,
            message: '下载未完成或未通过校验，不自动清理',
          ),
        );
        continue;
      }
      final stopped = await _stopTaskAndWait(record.id);
      if (!stopped) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.taskStopFailed,
            message: '任务仍在写入，未能安全停止',
            retryable: true,
          ),
        );
        continue;
      }
      final outcome = await deleteRecordFile(record);
      if (!outcome.allowed) {
        if (outcome.reason == DownloadDeleteBlockReason.inUse) {
          // 完播时仍被播放/写入占用：登记原身份，退出或释放后再复核。
          final existing = _watchedHolds[record.id];
          final hold = WatchedCleanupHold(
            recordId: record.id,
            memberId: memberId,
            workId: workId,
            episodeToken: canonicalToken,
            versionId: (record.versionId ?? '').trim(),
            title: record.title,
            createdAtMs:
                existing?.createdAtMs ?? DateTime.now().millisecondsSinceEpoch,
            reason: 'inUse',
            attempts: existing?.attempts ?? 0,
          );
          _watchedHolds[record.id] = hold;
          holdsChanged = true;
          holds.add(hold);
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: DownloadDeleteBlockReason.inUse,
              message: '文件正在播放或被占用，已登记待释放后复核清理',
              retryable: true,
            ),
          );
          continue;
        }
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: outcome.reason,
            message: outcome.message,
          ),
        );
        continue;
      }
      if (!outcome.deleted) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.other,
            message: outcome.message.isEmpty ? '文件删除失败，可重试' : outcome.message,
            retryable: true,
          ),
        );
        continue;
      }
      _records.remove(record);
      if (_watchedHolds.remove(record.id) != null) holdsChanged = true;
      _verifiedStamps.remove(record.id);
      deletedRecords++;
      deletedFiles++;
      reclaimed += outcome.reclaimedBytes;
      changed = true;
      outcomes.add(
        DownloadScopeItemOutcome(
          recordId: record.id,
          title: record.title,
          reason: DownloadDeleteBlockReason.none,
          message: '',
          removedRecord: true,
          deletedFile: true,
          reclaimedBytes: outcome.reclaimedBytes,
        ),
      );
    }
    var cacheReclaimed = 0;
    if (removeCacheKey != null) {
      for (final key in cacheKeys) {
        try {
          cacheReclaimed += await removeCacheKey(key);
        } catch (_) {}
      }
    }
    if (changed) {
      notifyListeners();
      _saveNow();
      if (!_disposed) _pumpQueue();
    }
    if (holdsChanged || changed) await _saveWatchedHolds();
    return WatchedCleanupResult(
      memberId: memberId,
      enabled: true,
      deletedRecords: deletedRecords,
      deletedFiles: deletedFiles,
      reclaimedBytes: reclaimed,
      cacheReclaimedBytes: cacheReclaimed,
      outcomes: outcomes,
      holds: holds,
    );
  }

  /// 释放/退出后复核完播清理的占用待复核项：按原身份（记录 ID、成员、
  /// 作品、规范集号、版本）逐项重新核对，只清理仍然匹配且已释放的那一份。
  /// 仍被占用则保留登记并返回可重试；设置关闭/切档/撤权/身份变化时不执行。
  Future<WatchedCleanupResult> retryPendingWatchedCleanups({
    required String memberId,
    bool isChild = false,
    String? actingMemberId,
    String? recordId,
  }) async {
    loadIfNeeded();
    await _ensureProtectedLoaded();
    final settings = await (settingsStore ?? DownloadSettingsStore()).load(
      memberId,
    );
    if (!settings.autoCleanWatched) {
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: false,
        skippedReason: 'disabled',
        holds: pendingWatchedCleanups(memberId: memberId),
      );
    }
    final current = currentMemberIdProvider?.call();
    final actor = actingMemberId?.trim();
    if ((actor != null && actor.isNotEmpty && actor != memberId) ||
        (currentMemberIdProvider != null && current != memberId)) {
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: true,
        skippedReason: 'memberChanged',
        holds: pendingWatchedCleanups(memberId: memberId),
      );
    }
    if (allowsDownloadOperationProvider != null &&
        allowsDownloadOperationProvider!.call('delete') != true) {
      return WatchedCleanupResult(
        memberId: memberId,
        enabled: true,
        skippedReason: 'permissionDenied',
        holds: pendingWatchedCleanups(memberId: memberId),
      );
    }
    final filterId = recordId?.trim() ?? '';
    final targetHolds = [
      for (final hold in _watchedHolds.values.toList())
        if (hold.memberId == memberId &&
            (filterId.isEmpty || hold.recordId == filterId))
          hold,
    ];
    final outcomes = <DownloadScopeItemOutcome>[];
    final remainingHolds = <WatchedCleanupHold>[];
    var reclaimed = 0;
    var deletedRecords = 0;
    var deletedFiles = 0;
    var changed = false;
    for (final hold in targetHolds) {
      final record = byId(hold.recordId);
      if (record == null) {
        _watchedHolds.remove(hold.recordId);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: hold.recordId,
            title: hold.title,
            reason: DownloadDeleteBlockReason.recordMissing,
            message: '原任务记录已不存在，待复核项已移除',
          ),
        );
        continue;
      }
      final identityMatches =
          record.ownership == DownloadOwnership.member &&
          record.memberId == memberId &&
          record.workId == hold.workId &&
          canonicalEpisodeToken(record.episodeToken) == hold.episodeToken &&
          (record.versionId ?? '').trim() == hold.versionId;
      if (!identityMatches) {
        _watchedHolds.remove(hold.recordId);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.fileChanged,
            message: '任务身份或归属已变化，未按旧登记清理',
          ),
        );
        continue;
      }
      if (record.retained) {
        _watchedHolds.remove(hold.recordId);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.protectedRetained,
            message: '已保留的下载不会被看完清理',
          ),
        );
        continue;
      }
      if (record.resourceKind == DownloadResourceKind.externalOriginal) {
        _watchedHolds.remove(hold.recordId);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.externalOriginal,
            message: '外部原片不会被自动清理',
          ),
        );
        continue;
      }
      if (record.resourceKind != DownloadResourceKind.offlineCopy) {
        _watchedHolds.remove(hold.recordId);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.notManagedCopy,
            message: '仅托管离线副本参与完播自动清理',
          ),
        );
        continue;
      }
      if (record.status != VideoDownloadStatus.completed ||
          record.verification != DownloadVerification.verified) {
        _watchedHolds.remove(hold.recordId);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.notCompleted,
            message: '下载未完成或未通过校验，不自动清理',
          ),
        );
        continue;
      }
      final stopped = await _stopTaskAndWait(record.id);
      if (!stopped) {
        final updated = hold.copyWith(attempts: hold.attempts + 1);
        _watchedHolds[record.id] = updated;
        remainingHolds.add(updated);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.taskStopFailed,
            message: '任务仍在写入，未能安全停止',
            retryable: true,
          ),
        );
        continue;
      }
      final outcome = await deleteRecordFile(record);
      if (!outcome.allowed) {
        if (outcome.reason == DownloadDeleteBlockReason.inUse) {
          final updated = hold.copyWith(attempts: hold.attempts + 1);
          _watchedHolds[record.id] = updated;
          remainingHolds.add(updated);
          outcomes.add(
            DownloadScopeItemOutcome(
              recordId: record.id,
              title: record.title,
              reason: DownloadDeleteBlockReason.inUse,
              message: '文件仍被占用，保留待复核登记',
              retryable: true,
            ),
          );
          continue;
        }
        _watchedHolds.remove(record.id);
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: outcome.reason,
            message: outcome.message,
          ),
        );
        continue;
      }
      if (!outcome.deleted) {
        outcomes.add(
          DownloadScopeItemOutcome(
            recordId: record.id,
            title: record.title,
            reason: DownloadDeleteBlockReason.other,
            message: outcome.message.isEmpty ? '文件删除失败，可重试' : outcome.message,
            retryable: true,
          ),
        );
        continue;
      }
      _records.remove(record);
      _watchedHolds.remove(record.id);
      _verifiedStamps.remove(record.id);
      deletedRecords++;
      deletedFiles++;
      reclaimed += outcome.reclaimedBytes;
      changed = true;
      outcomes.add(
        DownloadScopeItemOutcome(
          recordId: record.id,
          title: record.title,
          reason: DownloadDeleteBlockReason.none,
          message: '',
          removedRecord: true,
          deletedFile: true,
          reclaimedBytes: outcome.reclaimedBytes,
        ),
      );
    }
    if (changed) {
      notifyListeners();
      _saveNow();
      if (!_disposed) _pumpQueue();
    }
    if (targetHolds.isNotEmpty) await _saveWatchedHolds();
    return WatchedCleanupResult(
      memberId: memberId,
      enabled: true,
      deletedRecords: deletedRecords,
      deletedFiles: deletedFiles,
      reclaimedBytes: reclaimed,
      outcomes: outcomes,
      holds: remainingHolds,
    );
  }

  // ---- 任务停止与等待回调 ----

  Future<bool> _stopTaskAndWait(
    String id, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final record = byId(id);
    final hasActive = _tasks.containsKey(id) || _preparing.contains(id);
    if (!hasActive) {
      if (record != null &&
          (record.status == VideoDownloadStatus.queued ||
              record.status == VideoDownloadStatus.downloading)) {
        record
          ..status = VideoDownloadStatus.paused
          ..pausedByUser = true
          ..stage = '已暂停'
          ..updatedAt = DateTime.now().millisecondsSinceEpoch;
        _saveNow();
      }
      return true;
    }
    _stopRequested.add(id);
    // 先登记等待者再取消，避免任务同步完成时回调先于等待者到达导致超时。
    final completer = Completer<void>();
    _stopWaiters.putIfAbsent(id, () => []).add(completer);
    final task = _tasks[id];
    if (task != null) task.cancel();
    if (_tasks.containsKey(id) || _preparing.contains(id)) {
      try {
        await completer.future.timeout(timeout);
      } catch (_) {
        return false;
      }
    } else if (!completer.isCompleted) {
      completer.complete();
    }
    return !_tasks.containsKey(id) && !_preparing.contains(id);
  }

  void _completeStopWaiters(String id) {
    if (_tasks.containsKey(id) || _preparing.contains(id)) return;
    final waiters = _stopWaiters.remove(id);
    if (waiters == null) {
      _stopRequested.remove(id);
      return;
    }
    for (final completer in waiters) {
      if (!completer.isCompleted) completer.complete();
    }
    _stopRequested.remove(id);
  }

  void _attach(String id, VideoDownloadTask task) {
    _tasks[id] = task;
    void listener() => _onProgress(id, task);
    _listeners[id] = listener;
    task.progress.addListener(listener);
    _onProgress(id, task);
  }

  void _detach(String id) {
    final listener = _listeners.remove(id);
    final task = _tasks.remove(id);
    if (listener != null && task != null) {
      task.progress.removeListener(listener);
    }
    _completeStopWaiters(id);
  }

  void _onProgress(String id, VideoDownloadTask task) {
    // 迟到回调：任务已被替换/移除/取消时忽略，避免恢复已取消任务。
    if (!identical(_tasks[id], task)) return;
    final record = byId(id);
    if (record == null) {
      _detach(id);
      return;
    }
    final progress = task.progress.value;
    if (record.directory.isEmpty && task.directory.isNotEmpty) {
      record.directory = task.directory;
    }
    record
      ..receivedBytes = progress.receivedBytes
      ..totalBytes = progress.totalBytes
      ..completedSegments = progress.completedSegments
      ..totalSegments = progress.totalSegments
      ..stage = progress.stage
      ..updatedAt = DateTime.now().millisecondsSinceEpoch;
    if (progress.targetPath.isNotEmpty) record.filePath = progress.targetPath;
    if (progress.etag.isNotEmpty) record.etag = progress.etag;
    if (progress.lastModified.isNotEmpty) {
      record.lastModified = progress.lastModified;
    }
    if (progress.hlsFingerprint.isNotEmpty) {
      record.hlsFingerprint = progress.hlsFingerprint;
    }
    if (progress.error.isNotEmpty) {
      record
        ..status = VideoDownloadStatus.failed
        ..error = progress.error
        ..failureCode = progress.failureCode != DownloadFailureCode.none
            ? progress.failureCode
            : DownloadFailureCode.other;
    } else if (progress.done) {
      if (progress.verified) {
        record
          ..status = VideoDownloadStatus.completed
          ..error = ''
          ..failureCode = DownloadFailureCode.none
          ..verification = DownloadVerification.verified
          ..contentSha256 = progress.sha256
          ..verifiedAt = DateTime.now().millisecondsSinceEpoch
          ..verifiedBytes = progress.receivedBytes
          ..pausedByUser = false
          ..interrupted = false
          ..stage = '已完成';
        if (progress.path.isNotEmpty) record.filePath = progress.path;
      } else {
        record
          ..status = VideoDownloadStatus.failed
          ..verification = DownloadVerification.failed
          ..failureCode = DownloadFailureCode.verificationFailed
          ..error = DownloadFailureCode.verificationFailed.message;
      }
    } else if (progress.paused) {
      record.status = VideoDownloadStatus.paused;
    } else if (progress.cancelled) {
      record
        ..status = VideoDownloadStatus.cancelled
        ..stage = '已取消'
        ..failureCode = DownloadFailureCode.none
        ..error = '';
    } else {
      record
        ..status = VideoDownloadStatus.downloading
        ..failureCode = DownloadFailureCode.none
        ..error = ''
        ..interrupted = false;
    }
    notifyListeners();
    final terminal = !progress.active;
    if (terminal) {
      _detach(id);
      _saveNow();
      if (progress.done && progress.verified) {
        AppLog.i('download', '视频下载完成：${record.filePath}');
      }
      _pumpQueue();
    } else {
      _saveSoon();
    }
  }

  /// 进度回调很密集，磁盘只按 800ms 节流写一次。
  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), _saveNow);
  }

  void _saveNow() {
    _saveTimer?.cancel();
    _saveTimer = null;
    unawaited(_store.saveVideoDownloadRecords(_records));
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _saveTimer?.cancel();
    for (final id in List<String>.from(_tasks.keys)) {
      _tasks[id]?.cancel();
      _detach(id);
    }
    _preparing.clear();
    _watchedHolds.clear();
    super.dispose();
  }
}
