// 05C 媒体库页面状态：索引持久化、成员门禁、根目录状态、纠错与播放前检查。
// ignore_for_file: prefer_initializing_formals
//
// 规则：
// - 目录元数据（索引/纠错）是库级共享的，但页面内容按当前成员即时判定；
//   切档时取消旧扫描，旧结果不得显示给新成员；
// - 只有完整成功扫描的根才会更新/删除条目；离线、权限撤销、部分失败保留旧索引；
// - 目录从授权列表移除或权限撤销后立即隐藏条目并拒绝播放；
// - 纠错按资源引用精确作用，不会因为相对路径相同串到另一个根；
// - 播放前重新检查成员、目录授权、文件存在性与路径边界。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../models/user_data.dart';
import '../../models/viewer_identity.dart';
import '../local_store.dart';
import '../viewer/member_runtime.dart';
import 'media_library_index.dart';
import 'media_library_platform.dart';

class MediaLibrarySettings {
  const MediaLibrarySettings({this.allowChildMembers = false});

  final bool allowChildMembers;

  Map<String, dynamic> toJson() => {
    'schemaVersion': 1,
    'allowChildMembers': allowChildMembers,
  };

  static MediaLibrarySettings tryFromJson(Object? raw) {
    if (raw is! Map) return const MediaLibrarySettings();
    return MediaLibrarySettings(
      allowChildMembers: raw['allowChildMembers'] == true,
    );
  }
}

bool mediaLibraryAllowsMember(
  MediaLibrarySettings settings,
  ViewerMemberRecord? member,
) {
  if (member == null) return false;
  if (member.kind == ViewerKind.standard) return true;
  return settings.allowChildMembers;
}

String mediaLibraryBlockedReason(
  MediaLibrarySettings settings,
  ViewerMemberRecord? member,
) {
  if (member == null) return '未识别当前成员，私人媒体库不可用';
  if (member.kind == ViewerKind.standard) return '';
  if (!settings.allowChildMembers) {
    return '当前为儿童档案，私人媒体库默认隐藏。可由成人档案在“本地视频”中允许。';
  }
  return '';
}

class MediaLibraryRepository {
  MediaLibraryRepository(this.store, {this.libraryId = 'local'});

  static const String indexKey = 'kniephos.mediaLibrary.index.local';
  static const String settingsKey = 'kniephos.mediaLibrary.settings.local';

  final LocalStore store;
  final String libraryId;

  Future<LocalMediaIndex?> loadIndex() async {
    final raw = store.readRawMeta(indexKey);
    if (raw == null || raw.isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return null;
    }
    final parsed = LocalMediaIndex.tryFromJson(decoded);
    if (parsed == null) return null;
    if (decoded is Map && decoded['schemaVersion'] == 1) {
      // 迁移结果立即写回，重复启动不会反复迁移。
      await store.writeRawMeta(indexKey, jsonEncode(parsed.toJson()));
    }
    return parsed;
  }

  Future<void> saveIndex(LocalMediaIndex index) =>
      store.writeRawMeta(indexKey, jsonEncode(index.toJson()));

  MediaLibrarySettings loadSettings() {
    final raw = store.readRawMeta(settingsKey);
    if (raw == null || raw.isEmpty) return const MediaLibrarySettings();
    try {
      return MediaLibrarySettings.tryFromJson(jsonDecode(raw));
    } catch (_) {
      return const MediaLibrarySettings();
    }
  }

  Future<void> saveSettings(MediaLibrarySettings settings) =>
      store.writeRawMeta(settingsKey, jsonEncode(settings.toJson()));
}

class MediaLibraryResumePoint {
  const MediaLibraryResumePoint({
    required this.positionMs,
    required this.durationMs,
  });

  final int positionMs;
  final int durationMs;
}

/// 读取 A 的历史（只读），按媒体库稳定身份与集 token 精确匹配。
MediaLibraryResumePoint? resolveMediaLibraryResume(
  List<HistoryItem> history, {
  required String workId,
  required String episodeToken,
}) {
  final key = 'media|$workId';
  for (final item in history) {
    if (item.key != key) continue;
    if (item.episodeName != episodeToken) return null;
    if (item.positionMs <= 0 || item.durationMs <= 0) return null;
    if (item.positionMs >= item.durationMs * 0.97) return null;
    return MediaLibraryResumePoint(
      positionMs: item.positionMs,
      durationMs: item.durationMs,
    );
  }
  return null;
}

typedef MediaLibrarySourceFactory = MediaScanSource Function(
  String directory, {
  bool Function()? authorized,
});

class MediaLibraryController extends ChangeNotifier {
  MediaLibraryController({
    required this.repository,
    required this.libraryId,
    required ViewerMemberRecord? Function() memberProvider,
    required List<String> Function() directoriesProvider,
    required MediaLibrarySourceFactory sourceFactory,
    bool Function()? incognitoProvider,
    int Function()? nowMs,
  }) : _memberProvider = memberProvider,
       _directoriesProvider = directoriesProvider,
       _sourceFactory = sourceFactory,
       _incognitoProvider = incognitoProvider ?? (() => false),
       _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _member = _memberProvider();
    _memberId = _member?.id.value ?? '';
    _allowed = mediaLibraryAllowsMember(_settings, _member);
  }

  final MediaLibraryRepository repository;
  final String libraryId;
  final ViewerMemberRecord? Function() _memberProvider;
  final List<String> Function() _directoriesProvider;
  final MediaLibrarySourceFactory _sourceFactory;
  final bool Function() _incognitoProvider;
  final int Function() _now;

  LocalMediaIndex? _index;
  MediaLibrarySettings _settings = const MediaLibrarySettings();
  ViewerMemberRecord? _member;
  String _memberId = '';
  bool _allowed = false;
  String _blockedReason = '';
  bool _scanning = false;
  bool _cancelRequested = false;
  int _scanToken = 0;
  MediaScanReport? _report;
  List<LocalMediaEntry>? _preview;
  String _message = '';
  final Set<String> _resolvedMoves = <String>{};
  bool _disposed = false;

  LocalMediaIndex? get index => _index;
  MediaLibrarySettings get settings => _settings;
  ViewerMemberRecord? get member => _member;
  String get memberId => _memberId;
  bool get allowed => _allowed;
  String get blockedReason => _blockedReason;
  bool get scanning => _scanning;
  MediaScanReport? get report => _report;
  String get message => _message;
  List<LocalMediaEntry>? get previewEntries => _preview;
  List<String> get migrationNotices =>
      _index?.migrationNotices ?? const <String>[];
  bool get incognito => _incognitoProvider();

  List<String> get activeDirectories => _directoriesProvider();

  List<String> get activeRootKeys => [
    for (final directory in activeDirectories) localMediaRootKey(directory),
  ];

  List<MediaRootStatus> get roots {
    final persisted =
        _index?.rootStatusByKey ?? const <String, MediaRootStatus>{};
    final active = activeRootKeys.toSet();
    final out = <MediaRootStatus>[];
    for (final directory in activeDirectories) {
      final key = localMediaRootKey(directory);
      final label = localMediaRootLabel(directory);
      final status = persisted[key];
      if (status == null) {
        out.add(
          MediaRootStatus(
            rootKey: key,
            label: label,
            state: MediaRootState.unknown,
            message: '尚未扫描',
          ),
        );
      } else if (!_allowed) {
        out.add(
          status.copyWith(label: label, state: MediaRootState.notAuthorized),
        );
      } else {
        out.add(status.copyWith(label: label));
      }
    }
    for (final status in persisted.values) {
      if (active.contains(status.rootKey)) continue;
      out.add(
        status.copyWith(
          state: MediaRootState.userRemoved,
          message: '目录已从授权列表移除',
        ),
      );
    }
    return out;
  }

  Map<String, MediaRootState> get rootStates => {
    for (final status in roots) status.rootKey: status.state,
  };

  bool _rootVisible(String rootKey) {
    final state = rootStates[rootKey] ?? MediaRootState.unknown;
    return state != MediaRootState.permissionRevoked &&
        state != MediaRootState.notAuthorized &&
        state != MediaRootState.userRemoved;
  }

  List<LocalMediaEntry> get entries {
    if (!_allowed) return const [];
    final all = _index?.entries ?? const <LocalMediaEntry>[];
    return [
      for (final entry in all)
        if (_rootVisible(entry.rootKey)) entry,
    ];
  }

  List<LocalMediaWork> get works {
    if (!_allowed) return const [];
    final visible = entries;
    final keys = {for (final entry in visible) entry.resourceRef};
    return [
      for (final work in _index?.works ?? const <LocalMediaWork>[])
        if (work.versions.any((entry) => keys.contains(entry.resourceRef)))
          LocalMediaWork(
            workId: work.workId,
            title: work.title,
            year: work.year,
            versions: [
              for (final entry in work.versions)
                if (keys.contains(entry.resourceRef)) entry,
            ],
          ),
    ];
  }

  List<MediaMoveCandidate> get moveCandidates {
    final report = _report;
    if (report == null || !_allowed) return const [];
    final ignored = _index?.ignoredMoves ?? const <String>{};
    return [
      for (final candidate in report.moveCandidates)
        if (!ignored.contains(candidate.key) &&
            !_resolvedMoves.contains(candidate.key))
          candidate,
    ];
  }

  MediaRootState rootStateOf(LocalMediaEntry entry) =>
      rootStates[entry.rootKey] ?? MediaRootState.unknown;

  /// 播放前检查；返回空串表示可播放，否则是给用户看的原因。
  String playBlockedReason(LocalMediaEntry entry) {
    if (!_allowed) {
      return _blockedReason.isEmpty ? '当前档案无权访问私人媒体库' : _blockedReason;
    }
    final state = rootStateOf(entry);
    switch (state) {
      case MediaRootState.permissionRevoked:
        return '目录权限已撤销，已停止播放该条目';
      case MediaRootState.notAuthorized:
        return '当前档案无权访问该目录';
      case MediaRootState.userRemoved:
        return '目录已移除，无法播放';
      case MediaRootState.unreachable:
        return '目录离线（移动硬盘或网络盘未连接）';
      case MediaRootState.partialFailure:
        return '目录上次只完成部分扫描，播放前请确认文件仍可读';
      case MediaRootState.canceled:
      case MediaRootState.unknown:
      case MediaRootState.scanned:
      case MediaRootState.empty:
        break;
    }
    if (entry.path.trim().isEmpty) return '没有可播放的资源';
    final directory = _directoryForRoot(entry.rootKey);
    if (directory != null && !localMediaPathWithin(directory, entry.path)) {
      return '资源路径不在授权目录内，已拒绝播放';
    }
    if (!localMediaFileReadable(entry.path)) return '文件缺失、被移动或暂时不可读';
    return '';
  }

  String? _directoryForRoot(String rootKey) {
    for (final directory in activeDirectories) {
      if (localMediaRootKey(directory) == rootKey) return directory;
    }
    return null;
  }

  Future<void> load() async {
    _index = await repository.loadIndex();
    _settings = repository.loadSettings();
    _refreshMember();
    _notify();
  }

  /// 页面在应用状态变化时调用；切档会取消旧扫描并清空旧结果。
  void refreshMember() {
    final next = _memberProvider();
    final nextId = next?.id.value ?? '';
    if (nextId != _memberId) {
      _scanToken++;
      _cancelRequested = true;
      _scanning = false;
      _preview = null;
      _report = null;
      _message = '';
      _resolvedMoves.clear();
    }
    _member = next;
    _memberId = nextId;
    _refreshMember();
    _notify();
  }

  void _refreshMember() {
    final wasAllowed = _allowed;
    _allowed = mediaLibraryAllowsMember(_settings, _member);
    _blockedReason = mediaLibraryBlockedReason(_settings, _member);
    if (wasAllowed && !_allowed) {
      _preview = null;
      _report = null;
      _cancelRequested = true;
      _scanToken++;
      _scanning = false;
      _message = _blockedReason;
    }
  }

  Future<void> setAllowChildMembers(bool value) async {
    if (_settings.allowChildMembers == value) return;
    _settings = MediaLibrarySettings(allowChildMembers: value);
    await repository.saveSettings(_settings);
    _refreshMember();
    if (!_allowed) _message = _blockedReason;
    _notify();
  }

  Future<void> scan() async {
    if (_scanning || !_allowed) return;
    final directories = activeDirectories;
    if (directories.isEmpty) {
      _message = '先在设置里添加本地媒体目录';
      _notify();
      return;
    }
    final token = ++_scanToken;
    _cancelRequested = false;
    _scanning = true;
    _preview = null;
    _report = null;
    _message = '正在扫描…';
    _notify();
    final previous = _index;
    bool active() =>
        !_disposed &&
        token == _scanToken &&
        _allowed &&
        _memberId == _member?.id.value;
    try {
      final report = await const LocalMediaIndexer().scan(
        libraryId: libraryId,
        sources: [
          for (final directory in directories)
            _sourceFactory(directory, authorized: () => _allowed),
        ],
        previous: previous,
        corrections: previous?.corrections ?? const [],
        isCanceled: () => _cancelRequested || !active(),
        onFirstBatch: (entries) {
          if (!active()) return;
          _preview = entries;
          _notify();
        },
        onProgress: (progress) {
          if (!active()) return;
          _message =
              '已发现 ${progress.discovered} · 解析 ${progress.parsed} · '
              '复用 ${progress.reused}';
          _notify();
        },
        nowMs: _now,
      );
      if (!active()) return;
      _scanning = false;
      if (report.canceled) {
        _preview = null;
        _message = '扫描已取消，保留上一索引';
        _notify();
        return;
      }
      _index = report.index;
      _report = report;
      _preview = null;
      final unavailable = report.unavailableRoots;
      _message = unavailable.isEmpty
          ? (report.complete ? '扫描完成' : '扫描完成（部分目录不可用）')
          : '扫描完成：${unavailable.map((root) => '${root.label} ${root.stateLabel}').join('；')}';
      await repository.saveIndex(report.index);
      if (!active()) return;
      _notify();
    } catch (error) {
      if (!active()) return;
      _scanning = false;
      _preview = null;
      _message = '扫描失败：$error';
      _notify();
    }
  }

  void cancelScan() {
    if (!_scanning) return;
    _cancelRequested = true;
    _message = '正在取消扫描…';
    _notify();
  }

  Future<void> applyCorrection(MediaCorrection correction) async {
    final index = _index;
    if (index == null || !_allowed) return;
    final corrections = [...index.corrections, correction];
    final applied = applyCorrections(
      entries: index.entries,
      corrections: corrections,
      libraryId: libraryId,
      aliases: index.aliases,
      retired: index.retired,
      ignoredMoves: index.ignoredMoves,
    );
    _index = index.copyWith(
      entries: List<LocalMediaEntry>.unmodifiable(applied.entries),
      corrections: List<MediaCorrection>.unmodifiable(corrections),
      aliases: Map<String, String>.unmodifiable(applied.aliases),
      retired: Map<String, RetiredMediaIdentity>.unmodifiable(applied.retired),
      updatedAtMs: _now(),
    );
    await repository.saveIndex(_index!);
    _notify();
  }

  Future<void> renameWork(String workId, String title, {int year = 0}) =>
      applyCorrection(
        MediaCorrection.renameWork(
          workId: workId,
          title: title,
          year: year,
          memberId: _memberId,
        ),
      );

  Future<void> splitVersion(LocalMediaEntry entry) => applyCorrection(
    MediaCorrection.splitVersion(
      resourceRef: entry.resourceRef,
      workId: '',
      title: '${entry.title} (${entry.versionLabel})',
      year: entry.year,
      season: entry.season,
      episode: entry.episode,
      memberId: _memberId,
    ),
  );

  Future<void> unlinkVersion(LocalMediaEntry entry) => applyCorrection(
    MediaCorrection.unlinkVersion(
      resourceRef: entry.resourceRef,
      workId: entry.workId,
      memberId: _memberId,
    ),
  );

  Future<void> confirmMove(MediaMoveCandidate candidate) async {
    await applyCorrection(
      MediaCorrection.confirmMove(
        resourceRef: candidate.newResourceRef,
        sourceResourceRef: candidate.oldResourceRef,
        memberId: _memberId,
      ),
    );
    _resolvedMoves.add(candidate.key);
    _notify();
  }

  Future<void> ignoreMove(MediaMoveCandidate candidate) async {
    final index = _index;
    if (index == null) return;
    _index = index.copyWith(
      ignoredMoves: {...index.ignoredMoves, candidate.key},
      updatedAtMs: _now(),
    );
    await repository.saveIndex(_index!);
    _resolvedMoves.add(candidate.key);
    _notify();
  }

  void setMessage(String message) {
    _message = message;
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _scanToken++;
    super.dispose();
  }
}
