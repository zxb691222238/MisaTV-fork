// 03B 第一批日常工具的纯状态/持久化层（成员作用域键，可独立测试）。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../../models/vod.dart';
import '../../models/viewer_identity.dart';
import '../local_store.dart';
import '../matching/episode_normalizer.dart';

String playbackWorkKey({
  required String subscriptionKey,
  required String sourceKey,
  required String vodId,
}) => '$subscriptionKey|$sourceKey|$vodId';

String episodeStateKeyFor({
  required String workKey,
  required String episodeName,
  required int episodeIndex,
  String versionId = 'standard',
}) {
  final info = normalizeEpisodeInfo(episodeName);
  String id;
  if (info.isSpecial) {
    id = 'SP${info.episode ?? 0}:${info.season ?? '-'}';
  } else if (info.dateOrdinal != null) {
    id = 'D${info.dateOrdinal}';
  } else if (info.episode != null) {
    id = 'S${info.season ?? '-'}E${info.episode}';
  } else {
    id = 'IDX$episodeIndex';
  }
  return '$workKey|$id|v$versionId';
}

/// 未提供可信剪辑版本时保持独立未知键，不能默认当成 standard 合并。
String normalizedEpisodeVersionId(String? versionId) {
  final trimmed = (versionId ?? '').trim();
  return trimmed.isEmpty ? 'unknown' : trimmed;
}

int _nextStampMs(int previous) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return now > previous ? now : previous + 1;
}

Map<String, int> _intMapOf(Object? raw) {
  final out = <String, int>{};
  if (raw is Map) {
    raw.forEach((k, v) {
      if (v is num) out[k.toString()] = v.toInt();
    });
  }
  return out;
}

/// 下一集倒计时：默认 5 秒；可取消 / 立即播放；只触发一次。
class NextEpisodeCountdown {
  NextEpisodeCountdown({this.defaultSeconds = 5});

  final int defaultSeconds;
  Timer? _timer;
  int _seconds = 0;
  DateTime? _startedAt;
  int? _totalMs;
  bool _fired = false;

  void Function()? onElapsed;
  void Function()? onTick;

  bool get active => _timer?.isActive ?? false;

  int get totalSeconds => _seconds;

  int get remainingSeconds {
    if (!active) return 0;
    final started = _startedAt;
    if (started == null) return 0;
    final elapsed = DateTime.now().difference(started).inMilliseconds;
    final left = (_totalMs ?? 0) - elapsed;
    if (left <= 0) return 0;
    return (left / 1000).ceil();
  }

  void start({int? seconds, Duration? duration}) {
    cancel();
    _fired = false;
    final total = duration ?? Duration(seconds: seconds ?? defaultSeconds);
    if (total <= Duration.zero) return;
    _seconds = total.inSeconds;
    _totalMs = total.inMilliseconds;
    _startedAt = DateTime.now();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_timer == null) {
        t.cancel();
        return;
      }
      onTick?.call();
    });
    _timer = Timer(total, () {
      _timer = null;
      _tickTimer?.cancel();
      _tickTimer = null;
      if (_fired) return;
      _fired = true;
      onElapsed?.call();
    });
  }

  Timer? _tickTimer;

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _tickTimer?.cancel();
    _tickTimer = null;
    _startedAt = null;
    _totalMs = null;
  }

  void playNow() {
    if (_fired) return;
    cancel();
    _fired = true;
    onElapsed?.call();
  }

  void dispose() => cancel();
}

/// 选集观看状态：只按显式成员/作品/季集/版本键记录；完成必须来自可信
/// 播放完成事件，不用最后一条历史反推整季。
enum EpisodeWatchStatus { unknown, unwatched, inProgress, watched }

class EpisodeWatchRecord {
  const EpisodeWatchRecord({
    required this.key,
    required this.status,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAtMs,
    required this.evidence,
    this.manualUnwatchedAtMs = 0,
  });

  final String key;
  final EpisodeWatchStatus status;
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;
  final String evidence;

  /// 用户手工改回未看的时间戳：用于抵抗旧窗口重放的“已看”记录。
  /// 0 = 没有手工撤销；真实播放进度/完成会把该标记清掉。
  final int manualUnwatchedAtMs;

  Map<String, dynamic> toJson() => {
    'key': key,
    'status': status.name,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'updatedAtMs': updatedAtMs,
    'evidence': evidence,
    if (manualUnwatchedAtMs > 0) 'manualUnwatchedAtMs': manualUnwatchedAtMs,
  };

  static EpisodeWatchRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final key = map['key'];
    if (key is! String || key.isEmpty) return null;
    final status = EpisodeWatchStatus.values.firstWhere(
      (e) => e.name == map['status'],
      orElse: () => EpisodeWatchStatus.unknown,
    );
    return EpisodeWatchRecord(
      key: key,
      status: status,
      positionMs: (map['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      evidence: (map['evidence'] ?? '').toString(),
      manualUnwatchedAtMs: (map['manualUnwatchedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class EpisodeWatchStateStore {
  EpisodeWatchStateStore(this.store, {this.viewerId});
  final LocalStore store;

  /// 异步操作开始时绑定的成员；null = 跟随当前作用域（旧调用兼容）。
  final ViewerId? viewerId;

  String? _readRaw() => viewerId == null
      ? store.readScopedString(LocalStore.kEpisodeWatchStates)
      : store.readScopedStringForViewer(
          LocalStore.kEpisodeWatchStates,
          viewerId!,
        );

  Future<bool> _writeRaw(String value) => viewerId == null
      ? store.writeScopedString(LocalStore.kEpisodeWatchStates, value)
      : store.writeScopedStringForViewer(
          LocalStore.kEpisodeWatchStates,
          viewerId!,
          value,
        );

  ({Map<String, EpisodeWatchRecord> entries, Map<String, int> deleted})
  _loadDoc() {
    final raw = _readRaw();
    if (raw == null || raw.isEmpty) {
      return (
        entries: <String, EpisodeWatchRecord>{},
        deleted: <String, int>{},
      );
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (
          entries: <String, EpisodeWatchRecord>{},
          deleted: <String, int>{},
        );
      }
      final out = <String, EpisodeWatchRecord>{};
      final entries = decoded['entries'];
      if (entries is Map) {
        entries.forEach((k, v) {
          final rec = EpisodeWatchRecord.tryFromJson(v);
          if (rec != null) out[k.toString()] = rec;
        });
      }
      return (entries: out, deleted: _intMapOf(decoded['deleted']));
    } catch (_) {
      return (
        entries: <String, EpisodeWatchRecord>{},
        deleted: <String, int>{},
      );
    }
  }

  Map<String, EpisodeWatchRecord> load() => _loadDoc().entries;

  /// 批量写入前的原始快照（事务回滚用，不解析内容）。
  String? snapshotRaw() => _readRaw();

  /// 回滚到批量写入前的原始文档；空串表示清除。
  Future<bool> restoreRaw(String raw) => _writeRaw(raw);

  /// 成员备份恢复：整表按当前成员落盘（保留既有删除墓碑）。
  Future<bool> saveAll(Map<String, EpisodeWatchRecord> entries) =>
      _save(Map<String, EpisodeWatchRecord>.of(entries), _loadDoc().deleted);

  EpisodeWatchStatus statusOf({
    required String key,
    required bool trustedIdentity,
  }) {
    final rec = load()[key];
    if (rec == null) {
      return trustedIdentity
          ? EpisodeWatchStatus.unwatched
          : EpisodeWatchStatus.unknown;
    }
    return rec.status;
  }

  Future<bool> recordProgress({
    required String key,
    required int positionMs,
    required int durationMs,
    bool incognito = false,
  }) async {
    if (incognito) return false;
    if (durationMs <= 0 || positionMs <= 0) return false;
    final doc = _loadDoc();
    final entries = doc.entries;
    final existing = entries[key];
    if (existing?.status == EpisodeWatchStatus.watched) return true;
    entries[key] = EpisodeWatchRecord(
      key: key,
      status: EpisodeWatchStatus.inProgress,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAtMs: _nextStampMs(existing?.updatedAtMs ?? 0),
      evidence: 'progress',
    );
    final deleted = Map<String, int>.of(doc.deleted)..remove(key);
    return _save(entries, deleted);
  }

  Future<bool> recordWatched({
    required String key,
    required int durationMs,
    bool incognito = false,
  }) async {
    if (incognito) return false;
    if (durationMs <= 0) return false;
    final doc = _loadDoc();
    final entries = doc.entries;
    final existing = entries[key];
    entries[key] = EpisodeWatchRecord(
      key: key,
      status: EpisodeWatchStatus.watched,
      positionMs: durationMs,
      durationMs: durationMs,
      updatedAtMs: _nextStampMs(existing?.updatedAtMs ?? 0),
      evidence: 'completed',
    );
    final deleted = Map<String, int>.of(doc.deleted)..remove(key);
    return _save(entries, deleted);
  }

  /// 用户手工把一集改为未看：写入手工撤销时间戳，旧窗口重放的已看记录
  /// 不能把它冲掉；之后真实播放进度/完成会清掉该标记。
  Future<bool> markUnwatched({
    required String key,
    int durationMs = 0,
    bool incognito = false,
  }) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final entries = doc.entries;
    final existing = entries[key];
    final stamp = _nextStampMs(existing?.updatedAtMs ?? 0);
    entries[key] = EpisodeWatchRecord(
      key: key,
      status: EpisodeWatchStatus.unwatched,
      positionMs: 0,
      durationMs: durationMs > 0 ? durationMs : (existing?.durationMs ?? 0),
      updatedAtMs: stamp,
      evidence: 'manual',
      manualUnwatchedAtMs: stamp,
    );
    final deleted = Map<String, int>.of(doc.deleted)..remove(key);
    return _save(entries, deleted);
  }

  /// 追剧中心手工标记已看：没有真实播放时长也允许写入（duration 0 照记）。
  Future<bool> markWatchedManual({
    required String key,
    int durationMs = 0,
    bool incognito = false,
  }) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final entries = doc.entries;
    final existing = entries[key];
    final duration = durationMs > 0 ? durationMs : (existing?.durationMs ?? 0);
    entries[key] = EpisodeWatchRecord(
      key: key,
      status: EpisodeWatchStatus.watched,
      positionMs: duration,
      durationMs: duration,
      updatedAtMs: _nextStampMs(existing?.updatedAtMs ?? 0),
      evidence: 'manual',
    );
    final deleted = Map<String, int>.of(doc.deleted)..remove(key);
    return _save(entries, deleted);
  }

  /// 撤销到「未知」：写入显式 unknown 记录，避免旧窗口的已看/进度把它当成
  /// 未看后用旧事件复原；后续真实播放仍会覆盖它。
  Future<bool> markUnknown({
    required String key,
    bool incognito = false,
  }) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final entries = doc.entries;
    final existing = entries[key];
    entries[key] = EpisodeWatchRecord(
      key: key,
      status: EpisodeWatchStatus.unknown,
      positionMs: 0,
      durationMs: existing?.durationMs ?? 0,
      updatedAtMs: _nextStampMs(existing?.updatedAtMs ?? 0),
      evidence: 'manual',
    );
    final deleted = Map<String, int>.of(doc.deleted)..remove(key);
    return _save(entries, deleted);
  }

  Future<bool> _save(
    Map<String, EpisodeWatchRecord> entries,
    Map<String, int> deleted,
  ) async {
    // 有界：保留最近 400 条。
    final list = entries.values.toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    final trimmed = list.take(400).toList();
    return _writeRaw(
      jsonEncode({
        'version': 2,
        'entries': {for (final r in trimmed) r.key: r.toJson()},
        if (deleted.isNotEmpty) 'deleted': deleted,
      }),
    );
  }
}

/// 按剧倍速记忆：键包含订阅+来源+作品 ID（未经确认关联的不同作品不共用）。
class PerSeriesSpeedStore {
  PerSeriesSpeedStore(this.store, {this.viewerId});
  final LocalStore store;
  final ViewerId? viewerId;

  String? _readRaw() => viewerId == null
      ? store.readScopedString(LocalStore.kPerSeriesSpeed)
      : store.readScopedStringForViewer(LocalStore.kPerSeriesSpeed, viewerId!);

  Future<bool> _writeRaw(String value) => viewerId == null
      ? store.writeScopedString(LocalStore.kPerSeriesSpeed, value)
      : store.writeScopedStringForViewer(
          LocalStore.kPerSeriesSpeed,
          viewerId!,
          value,
        );

  ({
    Map<String, double> entries,
    Map<String, int> updatedAt,
    Map<String, int> deleted,
  })
  _loadDoc() {
    final raw = _readRaw();
    if (raw == null || raw.isEmpty) {
      return (
        entries: <String, double>{},
        updatedAt: <String, int>{},
        deleted: <String, int>{},
      );
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (
          entries: <String, double>{},
          updatedAt: <String, int>{},
          deleted: <String, int>{},
        );
      }
      final entries = decoded['entries'];
      final out = <String, double>{};
      if (entries is Map) {
        entries.forEach((k, v) {
          if (v is num && v > 0) out[k.toString()] = v.toDouble();
        });
      }
      return (
        entries: out,
        updatedAt: _intMapOf(decoded['updatedAt']),
        deleted: _intMapOf(decoded['deleted']),
      );
    } catch (_) {
      return (
        entries: <String, double>{},
        updatedAt: <String, int>{},
        deleted: <String, int>{},
      );
    }
  }

  Map<String, double> load() => _loadDoc().entries;

  double? speedFor(String workKey) => load()[workKey];

  Future<bool> remember(
    String workKey,
    double speed, {
    bool incognito = false,
  }) async {
    if (incognito) return false;
    if (speed <= 0) return false;
    final doc = _loadDoc();
    final entries = doc.entries..[workKey] = speed;
    final updatedAt = Map<String, int>.of(doc.updatedAt)
      ..[workKey] = _nextStampMs(doc.updatedAt[workKey] ?? 0);
    final deleted = Map<String, int>.of(doc.deleted)..remove(workKey);
    return _writeRaw(
      jsonEncode({
        'version': 2,
        'entries': entries,
        'updatedAt': updatedAt,
        if (deleted.isNotEmpty) 'deleted': deleted,
      }),
    );
  }

  Future<bool> reset(String workKey, {bool incognito = false}) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final hadEntry = doc.entries.containsKey(workKey);
    final entries = doc.entries..remove(workKey);
    final updatedAt = Map<String, int>.of(doc.updatedAt)..remove(workKey);
    final deleted = Map<String, int>.of(doc.deleted);
    if (hadEntry || (doc.updatedAt[workKey] ?? 0) > 0) {
      deleted[workKey] = _nextStampMs(doc.updatedAt[workKey] ?? 0);
    }
    return _writeRaw(
      jsonEncode({
        'version': 2,
        'entries': entries,
        'updatedAt': updatedAt,
        if (deleted.isNotEmpty) 'deleted': deleted,
      }),
    );
  }
}

class VideoBookmark {
  const VideoBookmark({
    required this.id,
    required this.workKey,
    required this.episodeKey,
    required this.episodeName,
    required this.positionMs,
    required this.durationMs,
    required this.label,
    required this.createdAtMs,
    int? updatedAtMs,
  }) : updatedAtMs = updatedAtMs ?? createdAtMs;

  final String id;
  final String workKey;
  final String episodeKey;
  final String episodeName;
  final int positionMs;
  final int durationMs;
  final String label;
  final int createdAtMs;
  final int updatedAtMs;

  VideoBookmark copyWith({String? label, int? updatedAtMs}) => VideoBookmark(
    id: id,
    workKey: workKey,
    episodeKey: episodeKey,
    episodeName: episodeName,
    positionMs: positionMs,
    durationMs: durationMs,
    label: label ?? this.label,
    createdAtMs: createdAtMs,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'workKey': workKey,
    'episodeKey': episodeKey,
    'episodeName': episodeName,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'label': label,
    'createdAtMs': createdAtMs,
    'updatedAtMs': updatedAtMs,
  };

  static VideoBookmark? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    final workKey = map['workKey'];
    if (id is! String || id.isEmpty) return null;
    if (workKey is! String || workKey.isEmpty) return null;
    final createdAt = (map['createdAtMs'] as num?)?.toInt() ?? 0;
    return VideoBookmark(
      id: id,
      workKey: workKey,
      episodeKey: (map['episodeKey'] ?? '').toString(),
      episodeName: (map['episodeName'] ?? '').toString(),
      positionMs: (map['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      label: (map['label'] ?? '').toString(),
      createdAtMs: createdAt,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? createdAt,
    );
  }
}

class VideoBookmarkStore {
  VideoBookmarkStore(this.store, {this.viewerId});
  final LocalStore store;
  final ViewerId? viewerId;

  String? _readRaw() => viewerId == null
      ? store.readScopedString(LocalStore.kVideoBookmarks)
      : store.readScopedStringForViewer(LocalStore.kVideoBookmarks, viewerId!);

  Future<bool> _writeRaw(String value) => viewerId == null
      ? store.writeScopedString(LocalStore.kVideoBookmarks, value)
      : store.writeScopedStringForViewer(
          LocalStore.kVideoBookmarks,
          viewerId!,
          value,
        );

  ({List<VideoBookmark> items, Map<String, int> deleted}) _loadDoc() {
    final raw = _readRaw();
    if (raw == null || raw.isEmpty) {
      return (items: <VideoBookmark>[], deleted: <String, int>{});
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (items: <VideoBookmark>[], deleted: <String, int>{});
      }
      final list = decoded['items'];
      final items = <VideoBookmark>[
        if (list is List)
          for (final item in list)
            if (VideoBookmark.tryFromJson(item) != null)
              VideoBookmark.tryFromJson(item)!,
      ];
      return (items: items, deleted: _intMapOf(decoded['deleted']));
    } catch (_) {
      return (items: <VideoBookmark>[], deleted: <String, int>{});
    }
  }

  List<VideoBookmark> loadAll() => _loadDoc().items;

  /// 成员备份恢复：整表写回（按 id 去重后的结果由调用方提供）。
  Future<bool> saveAll(List<VideoBookmark> items) {
    final byId = <String, VideoBookmark>{};
    for (final item in items) {
      byId[item.id] = item;
    }
    return _saveDoc(byId.values.toList(), _loadDoc().deleted);
  }

  static String _episodeBaseKey(String key) {
    final i = key.lastIndexOf('|v');
    return i < 0 ? key : key.substring(0, i);
  }

  List<VideoBookmark> forEpisode(String workKey, String episodeKey) {
    final all = loadAll().where((b) => b.workKey == workKey).toList();
    var list = all.where((b) => b.episodeKey == episodeKey).toList();
    if (list.isEmpty) {
      // 旧/其他剪辑版本的书签仍可见（跳转前会要求跨版本确认），不静默丢失。
      final base = _episodeBaseKey(episodeKey);
      list = all.where((b) => _episodeBaseKey(b.episodeKey) == base).toList();
    }
    list.sort((a, b) => a.positionMs.compareTo(b.positionMs));
    return list;
  }

  Future<bool> add(VideoBookmark bookmark, {bool incognito = false}) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final list = List<VideoBookmark>.of(doc.items);
    if (list.any((b) => b.id == bookmark.id)) {
      return false;
    }
    list.add(bookmark);
    final deleted = Map<String, int>.of(doc.deleted)..remove(bookmark.id);
    return _saveDoc(list, deleted);
  }

  Future<bool> rename(String id, String label, {bool incognito = false}) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final list = List<VideoBookmark>.of(doc.items);
    final idx = list.indexWhere((b) => b.id == id);
    if (idx < 0) return false;
    final old = list[idx];
    list[idx] = old.copyWith(
      label: label.trim(),
      updatedAtMs: _nextStampMs(old.updatedAtMs),
    );
    return _saveDoc(list, doc.deleted);
  }

  Future<bool> remove(String id, {bool incognito = false}) async {
    if (incognito) return false;
    final doc = _loadDoc();
    final list = List<VideoBookmark>.of(doc.items);
    final idx = list.indexWhere((b) => b.id == id);
    if (idx < 0) return false;
    final old = list.removeAt(idx);
    final deleted = Map<String, int>.of(doc.deleted)
      ..[id] = _nextStampMs(old.updatedAtMs);
    return _saveDoc(list, deleted);
  }

  Future<bool> _saveDoc(List<VideoBookmark> list, Map<String, int> deleted) =>
      _writeRaw(
        jsonEncode({
          'version': 2,
          'items': list.map((e) => e.toJson()).toList(),
          if (deleted.isNotEmpty) 'deleted': deleted,
        }),
      );
}

/// 03B 播放器私人偏好（暂停简介开关、是否显示下一集倒计时等），按成员隔离。
class PlaybackAssistantPrefs {
  const PlaybackAssistantPrefs({
    this.pauseIntro = false,
    this.pauseIntroDismissed = false,
    this.countdownEnabled = true,
    this.countdownSeconds = 5,
    this.timelinePreview = true,
    this.updatedAtMs = 0,
  });

  final bool pauseIntro;
  final bool pauseIntroDismissed;
  final bool countdownEnabled;
  final int countdownSeconds;

  /// 进度条时间轴缩略图预览（可关闭，关闭后保留原时间提示与定位）。
  final bool timelinePreview;
  final int updatedAtMs;

  PlaybackAssistantPrefs copyWith({
    bool? pauseIntro,
    bool? pauseIntroDismissed,
    bool? countdownEnabled,
    int? countdownSeconds,
    bool? timelinePreview,
  }) => PlaybackAssistantPrefs(
    pauseIntro: pauseIntro ?? this.pauseIntro,
    pauseIntroDismissed: pauseIntroDismissed ?? this.pauseIntroDismissed,
    countdownEnabled: countdownEnabled ?? this.countdownEnabled,
    countdownSeconds: countdownSeconds ?? this.countdownSeconds,
    timelinePreview: timelinePreview ?? this.timelinePreview,
    updatedAtMs: updatedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'pauseIntro': pauseIntro,
    'pauseIntroDismissed': pauseIntroDismissed,
    'countdownEnabled': countdownEnabled,
    'countdownSeconds': countdownSeconds,
    'timelinePreview': timelinePreview,
    if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
  };

  static PlaybackAssistantPrefs load(LocalStore store) {
    final raw = store.readScopedString(LocalStore.kPlaybackAssistantPrefs);
    if (raw == null || raw.isEmpty) return const PlaybackAssistantPrefs();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const PlaybackAssistantPrefs();
      final map = Map<String, dynamic>.from(decoded);
      return PlaybackAssistantPrefs(
        pauseIntro: map['pauseIntro'] == true,
        pauseIntroDismissed: map['pauseIntroDismissed'] == true,
        countdownEnabled: map['countdownEnabled'] != false,
        countdownSeconds: ((map['countdownSeconds'] as num?)?.toInt() ?? 5)
            .clamp(1, 30),
        timelinePreview: map['timelinePreview'] != false,
        updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return const PlaybackAssistantPrefs();
    }
  }

  Future<bool> save(LocalStore store) => store.writeScopedString(
    LocalStore.kPlaybackAssistantPrefs,
    jsonEncode({...toJson(), 'updatedAtMs': _nextStampMs(updatedAtMs)}),
  );
}

/// 03A 可配置控制栏按钮：顺序 + 显隐；设置入口与返回/解锁不可移除。
enum ChromeActionId {
  episodes,
  lines,
  danmaku,
  subtitles,
  audio,
  skip,
  details,
  diagnosis,
  settings,
  speed,
  refresh,
  volume,
}

const List<ChromeActionId> kDefaultChromeOrder = [
  ChromeActionId.episodes,
  ChromeActionId.lines,
  ChromeActionId.danmaku,
  ChromeActionId.subtitles,
  ChromeActionId.audio,
  ChromeActionId.skip,
  ChromeActionId.details,
  ChromeActionId.diagnosis,
  ChromeActionId.speed,
  ChromeActionId.settings,
  ChromeActionId.refresh,
  ChromeActionId.volume,
];

class PlayerChromePrefs {
  const PlayerChromePrefs({
    this.order = kDefaultChromeOrder,
    this.hidden = const {},
  });

  final List<ChromeActionId> order;
  final Set<ChromeActionId> hidden;

  /// 有效顺序：保证设置入口永不被移除，未列出的动作补在末尾。
  List<ChromeActionId> get effectiveOrder {
    final out = <ChromeActionId>[];
    for (final id in order) {
      if (!out.contains(id)) out.add(id);
    }
    for (final id in kDefaultChromeOrder) {
      if (!out.contains(id)) out.add(id);
    }
    return out;
  }

  bool isVisible(ChromeActionId id) {
    if (id == ChromeActionId.settings) return true;
    return !hidden.contains(id);
  }

  List<ChromeActionId> get visibleOrder => [
    for (final id in effectiveOrder)
      if (isVisible(id)) id,
  ];

  PlayerChromePrefs copyWith({
    List<ChromeActionId>? order,
    Set<ChromeActionId>? hidden,
  }) => PlayerChromePrefs(
    order: order ?? this.order,
    hidden: hidden ?? this.hidden,
  );

  /// 上移 / 下移；越界忽略。
  PlayerChromePrefs move(ChromeActionId id, int delta) {
    final list = List<ChromeActionId>.of(effectiveOrder);
    final idx = list.indexOf(id);
    final next = idx + delta;
    if (idx < 0 || next < 0 || next >= list.length) return this;
    list.removeAt(idx);
    list.insert(next, id);
    return copyWith(order: list);
  }

  PlayerChromePrefs setVisible(ChromeActionId id, bool visible) {
    if (id == ChromeActionId.settings) return this;
    final next = Set<ChromeActionId>.of(hidden);
    if (visible) {
      next.remove(id);
    } else {
      next.add(id);
    }
    return copyWith(hidden: next);
  }

  Map<String, dynamic> toJson() => {
    'order': [for (final id in effectiveOrder) id.name],
    'hidden': [for (final id in hidden) id.name],
  };

  static PlayerChromePrefs load(LocalStore store) {
    final raw = store.readScopedString(LocalStore.kPlayerChromePrefs);
    if (raw == null || raw.isEmpty) return const PlayerChromePrefs();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const PlayerChromePrefs();
      final map = Map<String, dynamic>.from(decoded);
      final order = <ChromeActionId>[];
      final rawOrder = map['order'];
      if (rawOrder is List) {
        for (final item in rawOrder) {
          final id = ChromeActionId.values.where((e) => e.name == item);
          if (id.isNotEmpty && !order.contains(id.first)) order.add(id.first);
        }
      }
      final hidden = <ChromeActionId>{};
      final rawHidden = map['hidden'];
      if (rawHidden is List) {
        for (final item in rawHidden) {
          final id = ChromeActionId.values.where((e) => e.name == item);
          if (id.isNotEmpty && id.first != ChromeActionId.settings) {
            hidden.add(id.first);
          }
        }
      }
      return PlayerChromePrefs(
        order: order.isEmpty ? kDefaultChromeOrder : order,
        hidden: hidden,
      );
    } catch (_) {
      return const PlayerChromePrefs();
    }
  }

  Future<bool> save(LocalStore store) => store.writeScopedString(
    LocalStore.kPlayerChromePrefs,
    jsonEncode({
      ...toJson(),
      'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
    }),
  );
}

/// 03A 可配置快捷键：默认行为保持旧版；冲突检测；恢复默认。
enum PlayerShortcutId {
  togglePlay,
  seekBackward,
  seekForward,
  volumeUp,
  volumeDown,
  toggleMute,
  toggleFullscreen,
  showHelp,
  back,
  nextEpisode,
  previousEpisode,
}

Map<PlayerShortcutId, int> defaultPlayerShortcutKeyIds() => {
  PlayerShortcutId.togglePlay: LogicalKeyboardKey.space.keyId,
  PlayerShortcutId.seekBackward: LogicalKeyboardKey.arrowLeft.keyId,
  PlayerShortcutId.seekForward: LogicalKeyboardKey.arrowRight.keyId,
  PlayerShortcutId.volumeUp: LogicalKeyboardKey.arrowUp.keyId,
  PlayerShortcutId.volumeDown: LogicalKeyboardKey.arrowDown.keyId,
  PlayerShortcutId.toggleMute: LogicalKeyboardKey.keyM.keyId,
  PlayerShortcutId.toggleFullscreen: LogicalKeyboardKey.keyF.keyId,
  PlayerShortcutId.showHelp: LogicalKeyboardKey.keyH.keyId,
  PlayerShortcutId.back: LogicalKeyboardKey.escape.keyId,
  // 默认不新增旧版没有的快捷键；用户可在设置中自行绑定。
  PlayerShortcutId.nextEpisode: 0,
  PlayerShortcutId.previousEpisode: 0,
};

bool isShortcutBound(int keyId) => keyId > 0;

String playerShortcutLabel(PlayerShortcutId id) => switch (id) {
  PlayerShortcutId.togglePlay => '播放/暂停',
  PlayerShortcutId.seekBackward => '快退 10 秒',
  PlayerShortcutId.seekForward => '快进 10 秒',
  PlayerShortcutId.volumeUp => '音量增大',
  PlayerShortcutId.volumeDown => '音量减小',
  PlayerShortcutId.toggleMute => '静音切换',
  PlayerShortcutId.toggleFullscreen => '全屏切换',
  PlayerShortcutId.showHelp => '快捷键帮助',
  PlayerShortcutId.back => '返回 / 退出全屏',
  PlayerShortcutId.nextEpisode => '下一集',
  PlayerShortcutId.previousEpisode => '上一集',
};

String logicalKeyDisplayName(int keyId) {
  if (keyId <= 0) return '未绑定';
  final key = LogicalKeyboardKey.findKeyByKeyId(keyId);
  if (key == null) return 'Key#$keyId';
  final label = key.keyLabel.trim();
  if (label.isNotEmpty) return label;
  return key.debugName ?? 'Key#$keyId';
}

class PlayerShortcuts {
  const PlayerShortcuts(this.bindings);

  final Map<PlayerShortcutId, int> bindings;

  factory PlayerShortcuts.defaults() =>
      PlayerShortcuts(defaultPlayerShortcutKeyIds());

  static PlayerShortcuts load(LocalStore store) {
    final raw = store.readScopedString(LocalStore.kPlayerShortcuts);
    if (raw == null || raw.isEmpty) return PlayerShortcuts.defaults();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return PlayerShortcuts.defaults();
      final map = Map<String, dynamic>.from(decoded['bindings'] ?? const {});
      final out = Map<PlayerShortcutId, int>.of(defaultPlayerShortcutKeyIds());
      map.forEach((k, v) {
        if (v is! int) return;
        for (final id in PlayerShortcutId.values) {
          if (id.name == k && v > 0) out[id] = v;
        }
      });
      // 返回键永不可空缺/被移除。
      if (!out.containsKey(PlayerShortcutId.back)) {
        out[PlayerShortcutId.back] =
            defaultPlayerShortcutKeyIds()[PlayerShortcutId.back]!;
      }
      return PlayerShortcuts(out);
    } catch (_) {
      return PlayerShortcuts.defaults();
    }
  }

  /// 返回与 [id] 冲突的其他动作（null 表示不冲突）。
  PlayerShortcutId? conflictOf(PlayerShortcutId id, int keyId) {
    if (keyId <= 0) return null;
    for (final entry in bindings.entries) {
      if (entry.key != id && entry.value == keyId) return entry.key;
    }
    return null;
  }

  PlayerShortcuts rebind(PlayerShortcutId id, int keyId, {int? swap}) {
    final out = Map<PlayerShortcutId, int>.of(bindings);
    final conflict = conflictOf(id, keyId);
    final previous = out[id]!;
    out[id] = keyId;
    if (conflict != null) {
      // 冲突明确处理：把旧键让给新动作，原动作退回默认键或保留原键。
      final fallback = swap ?? defaultPlayerShortcutKeyIds()[conflict]!;
      out[conflict] = fallback == keyId ? previous : fallback;
      if (out[conflict] == keyId) out[conflict] = previous;
    }
    return PlayerShortcuts(out);
  }

  PlayerShortcutId? actionForKeyId(int keyId) {
    if (keyId <= 0) return null;
    for (final entry in bindings.entries) {
      if (entry.value == keyId) return entry.key;
    }
    return null;
  }

  Future<bool> save(LocalStore store) => store.writeScopedString(
    LocalStore.kPlayerShortcuts,
    jsonEncode({
      'version': 1,
      'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
      'bindings': {for (final e in bindings.entries) e.key.name: e.value},
    }),
  );

  static Future<bool> restoreDefaults(LocalStore store) =>
      PlayerShortcuts.defaults().save(store);
}

/// 字幕毫秒偏移记忆：按成员 + 作品/集/可信版本键；正值=字幕推迟。
/// 只记录偏移量，绝不改写源字幕文件；无痕不写入；归零用新时间戳覆盖旧值。
class SubtitleOffsetStore {
  SubtitleOffsetStore(this.store, {this.viewerId});
  final LocalStore store;
  final ViewerId? viewerId;

  static String keyFor({
    required String resource,
    required String episode,
    String? versionId,
  }) => '$resource|$episode|v${normalizedEpisodeVersionId(versionId)}';

  String? _readRaw() => viewerId == null
      ? store.readScopedString(LocalStore.kSubtitleOffset)
      : store.readScopedStringForViewer(LocalStore.kSubtitleOffset, viewerId!);

  Future<bool> _writeRaw(String value) => viewerId == null
      ? store.writeScopedString(LocalStore.kSubtitleOffset, value)
      : store.writeScopedStringForViewer(
          LocalStore.kSubtitleOffset,
          viewerId!,
          value,
        );

  ({
    Map<String, int> offsets,
    Map<String, int> updatedAt,
    Map<String, int> deleted,
  })
  _loadDoc() {
    final raw = _readRaw();
    if (raw == null || raw.isEmpty) {
      return (
        offsets: <String, int>{},
        updatedAt: <String, int>{},
        deleted: <String, int>{},
      );
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (
          offsets: <String, int>{},
          updatedAt: <String, int>{},
          deleted: <String, int>{},
        );
      }
      final offsets = <String, int>{};
      final updatedAt = <String, int>{};
      final entries = decoded['entries'];
      if (entries is Map) {
        entries.forEach((k, v) {
          final key = k.toString();
          if (v is Map) {
            offsets[key] = (v['offsetMs'] as num?)?.toInt() ?? 0;
            updatedAt[key] = (v['updatedAtMs'] as num?)?.toInt() ?? 0;
          } else if (v is num) {
            offsets[key] = v.toInt();
            updatedAt[key] = 0;
          }
        });
      }
      return (
        offsets: offsets,
        updatedAt: updatedAt,
        deleted: _intMapOf(decoded['deleted']),
      );
    } catch (_) {
      return (
        offsets: <String, int>{},
        updatedAt: <String, int>{},
        deleted: <String, int>{},
      );
    }
  }

  int offsetMsFor(String key) {
    final doc = _loadDoc();
    final tomb = doc.deleted[key];
    if (tomb != null && (doc.updatedAt[key] ?? 0) <= tomb) return 0;
    return doc.offsets[key] ?? 0;
  }

  Future<bool> setOffset(
    String key,
    int offsetMs, {
    bool incognito = false,
  }) async {
    if (incognito) return false;
    final clamped = offsetMs.clamp(-60000, 60000);
    final doc = _loadDoc();
    final offsets = Map<String, int>.of(doc.offsets)..[key] = clamped;
    final updatedAt = Map<String, int>.of(doc.updatedAt)
      ..[key] = _nextStampMs(doc.updatedAt[key] ?? 0);
    final deleted = Map<String, int>.of(doc.deleted)..remove(key);
    return _writeRaw(
      jsonEncode({
        'version': 2,
        'entries': {
          for (final e in offsets.entries)
            e.key: {'offsetMs': e.value, 'updatedAtMs': updatedAt[e.key] ?? 0},
        },
        if (deleted.isNotEmpty) 'deleted': deleted,
      }),
    );
  }
}

/// 剧集展示用：把详情/剧集身份归一成稳定键（供选集面板状态徽标使用）。
///
/// [versionId] 必须由生产入口明确传入可信剪辑版本；缺失时使用独立未知键，
/// 且视为身份不可信（保持未知，不默认合并到 standard）。
({String key, bool trusted}) episodeWatchKeyFor({
  required String workKey,
  required Episode episode,
  required int index,
  String? versionId,
}) {
  final info = normalizeEpisodeInfo(episode.name);
  final versionTrusted = (versionId ?? '').trim().isNotEmpty;
  final trusted =
      versionTrusted &&
      (info.episode != null || info.isSpecial || info.dateOrdinal != null);
  return (
    key: episodeStateKeyFor(
      workKey: workKey,
      episodeName: episode.name,
      episodeIndex: index,
      versionId: normalizedEpisodeVersionId(versionId),
    ),
    trusted: trusted,
  );
}
