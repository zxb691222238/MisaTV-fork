// 主窗口专用的历史增量应用：按目标/成员只更新对应条目，绝不整表覆盖。
//
// - 进度事件只带目标/位置/时长；历史条目键与脱敏元数据来自主窗口登记的
//   目标映射（不进入子窗口队列）。
// - 删除/清空墓碑优先：事件版本不晚于墓碑时不复活记录。
// - 子窗口旧的整表快照（个人集合队列）按 LWW 合并，绝不覆盖主窗口更新值。
import 'dart:convert';

import '../../models/user_data.dart';
import '../../models/viewer_identity.dart';
import '../follow_center/follow_book.dart';
import '../local_store.dart';
import '../sync/history_sync.dart';

class HistoryTargetInfo {
  const HistoryTargetInfo({
    required this.historyKey,
    this.meta = const {},
    this.registeredAtMs = 0,
  });

  final String historyKey;
  final Map<String, String> meta;
  final int registeredAtMs;

  Map<String, dynamic> toJson() => {
    'historyKey': historyKey,
    if (meta.isNotEmpty) 'meta': meta,
    'at': registeredAtMs,
  };

  static HistoryTargetInfo? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['historyKey'];
    if (key is! String || key.isEmpty) return null;
    final meta = <String, String>{};
    final rawMeta = raw['meta'];
    if (rawMeta is Map) {
      rawMeta.forEach((k, v) {
        if (v != null) meta[k.toString()] = v.toString();
      });
    }
    return HistoryTargetInfo(
      historyKey: key,
      meta: meta,
      registeredAtMs: (raw['at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 把一条进度事件按目标增量写入指定成员的历史。
///
/// 返回 false 表示存储写入失败（调用方不得确认/清理队列）。
Future<bool> applyProgressToHistory({
  required LocalStore store,
  required ViewerId viewerId,
  required String targetKey,
  required int positionMs,
  required int durationMs,
  required int updatedAtMs,
  required String eventId,
  HistoryTargetInfo? target,
  HistoryItem? fullItem,
  int keepLimit = 200,
}) async {
  final historyKey = fullItem?.key ?? target?.historyKey ?? '';
  if (historyKey.isEmpty) return true;
  final version = HistorySyncVersion.of(
    updatedAt: updatedAtMs,
    eventId: 'event:$eventId',
  );
  final tombstones = store.loadHistoryTombstonesForViewer(viewerId);
  final tomb = tombstones.deletedVersions[historyKey];
  if (tomb != null && HistorySyncVersion.compare(version, tomb) <= 0) {
    return true;
  }
  final clear = tombstones.clearVersion;
  if (clear != null && HistorySyncVersion.compare(version, clear) <= 0) {
    return true;
  }
  final items = List<HistoryItem>.of(store.loadHistoryForViewer(viewerId));
  final index = items.indexWhere((e) => e.key == historyKey);
  final meta = target?.meta ?? const <String, String>{};
  HistoryItem next;
  if (fullItem != null) {
    next = fullItem;
  } else if (index >= 0) {
    final old = items[index];
    next = old.copyWith(
      flag: meta['flag'],
      episodeName: meta['episodeName'],
      episodeIndex: int.tryParse(meta['episodeIndex'] ?? ''),
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: updatedAtMs,
    );
  } else {
    final sep = historyKey.indexOf('|');
    final sourceKey = sep < 0 ? historyKey : historyKey.substring(0, sep);
    final vodId = sep < 0 ? '' : historyKey.substring(sep + 1);
    next = HistoryItem(
      key: historyKey,
      name: meta['name'] ?? sourceKey,
      updatedAt: updatedAtMs,
      sourceKey: sourceKey,
      sourceName: meta['sourceName'] ?? '',
      vodId: vodId,
      detailRequestId: meta['detailRequestId'] ?? '',
      remarks: meta['remarks'] ?? '',
      flag: meta['flag'] ?? '',
      episodeName: meta['episodeName'] ?? '',
      episodeIndex: int.tryParse(meta['episodeIndex'] ?? '') ?? 0,
      positionMs: positionMs,
      durationMs: durationMs,
    );
  }
  if (index >= 0) {
    items[index] = next;
  } else {
    items.add(next);
  }
  items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  final limited = items.length > keepLimit
      ? items.take(keepLimit).toList()
      : items;
  return store.writeHistoryRawForViewer(viewerId, limited);
}

/// 主窗口/无运行时环境：按条目键原地更新进度（不整表覆盖，不复活已删除项）。
Future<bool> updateHistoryProgressInStore({
  required LocalStore store,
  required ViewerId viewerId,
  required String historyKey,
  required int positionMs,
  required int durationMs,
  required int updatedAtMs,
  required String eventId,
  int keepLimit = 200,
  String? expectedEpisodeToken,
}) async {
  final items = List<HistoryItem>.of(store.loadHistoryForViewer(viewerId));
  final index = items.indexWhere((e) => e.key == historyKey);
  if (index < 0) return true;
  if (expectedEpisodeToken != null) {
    final existing = items[index];
    final token =
        '${existing.flag}|${existing.episodeName}|${existing.episodeIndex}';
    if (token != expectedEpisodeToken) return true;
  }
  final tombstones = store.loadHistoryTombstonesForViewer(viewerId);
  final version = HistorySyncVersion.of(
    updatedAt: updatedAtMs,
    eventId: 'event:$eventId',
  );
  final tomb = tombstones.deletedVersions[historyKey];
  if (tomb != null && HistorySyncVersion.compare(version, tomb) <= 0) {
    return true;
  }
  final clear = tombstones.clearVersion;
  if (clear != null && HistorySyncVersion.compare(version, clear) <= 0) {
    return true;
  }
  items[index] = items[index].copyWith(
    positionMs: positionMs,
    durationMs: durationMs,
    updatedAt: updatedAtMs,
  );
  items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  final limited = items.length > keepLimit
      ? items.take(keepLimit).toList()
      : items;
  return store.writeHistoryRawForViewer(viewerId, limited);
}

/// 子窗口个人历史快照合并：按 LWW 合并已有条目与墓碑，不做「缺项即删除」。
Future<bool> mergeHistorySnapshotForViewer({
  required LocalStore store,
  required ViewerId viewerId,
  required String snapshotJson,
  int keepLimit = 200,
}) async {
  List<HistoryItem> incoming = const [];
  try {
    final decoded = jsonDecodeSafeList(snapshotJson);
    if (decoded == null) return false;
    incoming = decoded
        .map((e) => HistoryItem.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.key.isNotEmpty)
        .toList();
  } catch (_) {
    return false;
  }
  final current = store.loadHistoryForViewer(viewerId);
  final tombstones = store.loadHistoryTombstonesForViewer(viewerId);
  final result = mergeHistory(
    current: current,
    incoming: [
      for (final item in incoming)
        HistorySyncEvent(
          op: HistorySyncOp.upsert,
          eventId: 'child:${item.key}:${item.updatedAt}',
          updatedAt: item.updatedAt,
          key: item.key,
          item: item,
        ),
    ],
    deletedVersions: tombstones.deletedVersions,
    clearVersion: tombstones.clearVersion,
    keepLimit: keepLimit,
  );
  return store.writeHistoryRawForViewer(viewerId, result.items);
}

List<Map<String, dynamic>>? jsonDecodeSafeList(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return null;
    return [
      for (final item in decoded)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  } catch (_) {
    return null;
  }
}

/// 按成员作用域键解析原始成员 ID（默认键空间归默认成员）。
ViewerId? viewerIdFromScopedKey(String key) {
  if (key == LocalStore.kHistory ||
      key == LocalStore.kHistoryTombstones ||
      LocalStore.personalKeyBases.contains(key)) {
    return ViewerId.defaultMember;
  }
  const prefix = 'kniephos.viewer.';
  if (!key.startsWith(prefix)) return null;
  final rest = key.substring(prefix.length);
  final dot = rest.indexOf('.');
  if (dot <= 0) return null;
  final scope = rest.substring(0, dot);
  if (scope == 'viewer-default') return ViewerId.defaultMember;
  return ViewerId(scope);
}

/// 个人集合旧快照的合并写入：历史用 LWW+墓碑，其他集合按 key 合并并保留较新项。
Future<bool> mergePersonalSnapshot({
  required LocalStore store,
  required String key,
  required String? value,
  int keepLimit = 200,
}) async {
  final viewer = viewerIdFromScopedKey(key);
  if (viewer == null) return false;
  if (value == null) return await store.writePersonalRaw(key, null);
  final suffix = _personalKeySuffix(key);
  if (suffix == 'history') {
    return await mergeHistorySnapshotForViewer(
      store: store,
      viewerId: viewer,
      snapshotJson: value,
      keepLimit: keepLimit,
    );
  }
  final rawCurrent = store.readRawMeta(key);
  if (rawCurrent == null || rawCurrent.isEmpty) {
    return await store.writePersonalRaw(key, value);
  }
  try {
    final current = jsonDecode(rawCurrent);
    final incoming = jsonDecode(value);
    switch (suffix) {
      case 'historyTombstones':
        if (current is! Map || incoming is! Map) {
          return await store.writePersonalRaw(key, value);
        }
        final deleted = <String, String>{
          for (final e
              in (current['deleted'] is Map
                      ? current['deleted'] as Map
                      : const {})
                  .entries)
            e.key.toString(): e.value.toString(),
        };
        if (incoming['deleted'] is Map) {
          for (final e in (incoming['deleted'] as Map).entries) {
            final k = e.key.toString();
            final v = e.value.toString();
            final old = deleted[k];
            if (old == null || v.compareTo(old) > 0) deleted[k] = v;
          }
        }
        String? pickClear(Object? a, Object? b) {
          final sa = a?.toString() ?? '';
          final sb = b?.toString() ?? '';
          if (sa.isEmpty) return sb.isEmpty ? null : sb;
          if (sb.isEmpty) return sa;
          return sa.compareTo(sb) >= 0 ? sa : sb;
        }

        final clear = pickClear(current['clear'], incoming['clear']);
        if (deleted.isEmpty && clear == null) {
          return await store.writePersonalRaw(key, null);
        }
        return await store.writePersonalRaw(
          key,
          jsonEncode({'deleted': deleted, 'clear': ?clear}),
        );
      case 'favorites':
        if (current is! List || incoming is! List) {
          return await store.writePersonalRaw(key, value);
        }
        final byKey = <String, Map<String, dynamic>>{};
        for (final item in [...current, ...incoming]) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final k = (map['key'] ?? '').toString();
          if (k.isEmpty) continue;
          final old = byKey[k];
          if (old == null ||
              ((map['updatedAt'] as num?)?.toInt() ?? 0) >=
                  ((old['updatedAt'] as num?)?.toInt() ?? 0)) {
            byKey[k] = map;
          }
        }
        return await store.writePersonalRaw(
          key,
          jsonEncode(byKey.values.toList()),
        );
      case 'searchHistory':
        if (current is! List || incoming is! List) {
          return await store.writePersonalRaw(key, value);
        }
        final merged = <String>[];
        for (final item in incoming) {
          final s = item.toString();
          if (s.isNotEmpty && !merged.contains(s)) merged.add(s);
        }
        for (final item in current) {
          final s = item.toString();
          if (s.isNotEmpty && !merged.contains(s)) merged.add(s);
        }
        return await store.writePersonalRaw(
          key,
          jsonEncode(merged.take(30).toList()),
        );
      case 'skipSegments':
      case 'subtitleChoice':
        if (current is! Map || incoming is! Map) {
          return await store.writePersonalRaw(key, value);
        }
        final merged = <String, dynamic>{};
        for (final e in current.entries) {
          merged[e.key.toString()] = e.value;
        }
        for (final e in incoming.entries) {
          final k = e.key.toString();
          final old = merged[k];
          final next = e.value;
          if (old is Map && next is Map) {
            final oldAt = (old['at'] as num?)?.toInt() ?? 0;
            final nextAt = (next['at'] as num?)?.toInt() ?? 0;
            if (suffix == 'skipSegments' && nextAt < oldAt) continue;
            final nested = <String, dynamic>{
              for (final x in old.entries) x.key.toString(): x.value,
            };
            for (final x in next.entries) {
              nested[x.key.toString()] = x.value;
            }
            merged[k] = nested;
          } else if (old == null || next != null) {
            merged[k] = next;
          }
        }
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'episodeWatchStates':
        final merged = _mergeEpisodeWatchStates(current, incoming);
        if (merged == null) return true;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'perSeriesSpeed':
        final merged = _mergePerSeriesSpeed(current, incoming);
        if (merged == null) return true;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'videoBookmarks':
        final merged = _mergeVideoBookmarks(current, incoming);
        if (merged == null) return true;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'subtitleOffset':
        final merged = _mergeSubtitleOffsets(current, incoming);
        if (merged == null) return true;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'associations':
        final merged = _mergeAssociations(current, incoming);
        if (merged == null) return true;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'playbackAssistantPrefs':
      case 'playerShortcuts':
      case 'playerChromePrefs':
        final merged = _mergeStampedObject(current, incoming);
        if (merged == null) return true;
        if (merged.isEmpty) return true;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'viewingEvents':
        final merged = _mergeViewingEvents(current, incoming);
        if (merged == null) return false;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'followBooks':
        final merged = _mergeFollowBooks(current, incoming);
        if (merged == null) return false;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      case 'followCatalogs':
        final merged = _mergeFollowCatalogs(current, incoming);
        if (merged == null) return false;
        return await store.writePersonalRaw(key, jsonEncode(merged));
      default:
        // 未知键不能直接判成功：保留队列与现有数据，交给诊断/后续版本处理。
        return false;
    }
  } catch (_) {
    // 损坏快照不覆盖现有数据。
    return false;
  }
}

/// 观看事件：同一 id 的累计快照按结束时刻/有效毫秒取新，绝不把多次累计相加。
Map<String, dynamic>? _mergeViewingEvents(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  final byId = <String, Map<String, dynamic>>{};
  void addAll(Object? raw) {
    if (raw is! List) return;
    for (final item in raw) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final id = (map['id'] ?? '').toString();
      final memberId = (map['memberId'] ?? '').toString();
      final workId = (map['workId'] ?? '').toString();
      final activeMs = (map['activeMs'] as num?)?.toInt() ?? 0;
      final startedAtMs = (map['startedAtMs'] as num?)?.toInt() ?? 0;
      final endedAtMs = (map['endedAtMs'] as num?)?.toInt() ?? 0;
      if (id.isEmpty ||
          memberId.isEmpty ||
          workId.isEmpty ||
          activeMs <= 0 ||
          startedAtMs <= 0 ||
          endedAtMs < startedAtMs) {
        continue;
      }
      final old = byId[id];
      if (old == null) {
        byId[id] = map;
        continue;
      }
      final oldEnded = (old['endedAtMs'] as num?)?.toInt() ?? 0;
      final oldActive = (old['activeMs'] as num?)?.toInt() ?? 0;
      if (endedAtMs > oldEnded ||
          (endedAtMs == oldEnded && activeMs > oldActive)) {
        byId[id] = map;
      }
    }
  }

  addAll(current['events']);
  addAll(incoming['events']);
  final list = byId.values.toList()
    ..sort(
      (a, b) => ((a['startedAtMs'] as num?)?.toInt() ?? 0).compareTo(
        (b['startedAtMs'] as num?)?.toInt() ?? 0,
      ),
    );
  const maxEvents = 20000;
  final capped = list.length > maxEvents
      ? list.sublist(list.length - maxEvents)
      : list;
  return {'version': 1, 'events': capped};
}

/// FollowBook：按订阅槽位分别合并，保留各订阅自己的分组/退订/删除语义。
Map<String, dynamic>? _mergeFollowBooks(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  final out = <String, dynamic>{};
  current.forEach((k, v) {
    if (v is String && v.isNotEmpty) out[k.toString()] = v;
  });
  for (final entry in incoming.entries) {
    final key = entry.key.toString();
    final nextRaw = entry.value;
    if (nextRaw is! String || nextRaw.isEmpty) return null;
    final oldRaw = out[key];
    if (oldRaw is! String || oldRaw.isEmpty) {
      out[key] = nextRaw;
      continue;
    }
    try {
      final oldBook = FollowBook.fromJson(
        Map<String, dynamic>.from(jsonDecode(oldRaw) as Map),
      );
      final nextBook = FollowBook.fromJson(
        Map<String, dynamic>.from(jsonDecode(nextRaw) as Map),
      );
      out[key] = jsonEncode(oldBook.merge(nextBook).toJson());
    } catch (_) {
      return null;
    }
  }
  return out;
}

/// 剧集目录缓存：按 workId 的 updatedAt 取新，损坏时拒绝覆盖。
Map<String, dynamic>? _mergeFollowCatalogs(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  final out = <String, dynamic>{...current};
  for (final entry in incoming.entries) {
    final key = entry.key.toString();
    final next = entry.value;
    final old = out[key];
    if (old is Map && next is Map) {
      final oldAt = (old['updatedAt'] as num?)?.toInt() ?? 0;
      final nextAt = (next['updatedAt'] as num?)?.toInt() ?? 0;
      if (nextAt >= oldAt) out[key] = next;
    } else if (next != null) {
      out[key] = next;
    }
  }
  return out;
}

String _personalKeySuffix(String key) {
  const bases = <String, String>{
    LocalStore.kHistory: 'history',
    LocalStore.kHistoryTombstones: 'historyTombstones',
    LocalStore.kFavorites: 'favorites',
    LocalStore.kSearchHistory: 'searchHistory',
    LocalStore.kSkipSegments: 'skipSegments',
    LocalStore.kSubtitleChoice: 'subtitleChoice',
    LocalStore.kEpisodeWatchStates: 'episodeWatchStates',
    LocalStore.kPerSeriesSpeed: 'perSeriesSpeed',
    LocalStore.kVideoBookmarks: 'videoBookmarks',
    LocalStore.kSubtitleOffset: 'subtitleOffset',
    LocalStore.kAssociations: 'associations',
    LocalStore.kPlaybackAssistantPrefs: 'playbackAssistantPrefs',
    LocalStore.kPlayerShortcuts: 'playerShortcuts',
    LocalStore.kPlayerChromePrefs: 'playerChromePrefs',
    LocalStore.kViewingEvents: 'viewingEvents',
    LocalStore.kFollowBooks: 'followBooks',
    LocalStore.kFollowCatalogs: 'followCatalogs',
  };
  final direct = bases[key];
  if (direct != null) return direct;
  const prefix = 'kniephos.viewer.';
  if (key.startsWith(prefix)) {
    final rest = key.substring(prefix.length);
    final dot = rest.indexOf('.');
    if (dot > 0) {
      final base = 'kniephos.${rest.substring(dot + 1)}';
      final s = bases[base];
      if (s != null) return s;
    }
  }
  final dot = key.lastIndexOf('.');
  return dot < 0 ? '' : key.substring(dot + 1);
}

Map<String, int> _mergeIntMaps(Map<String, int> a, Map<String, int> b) {
  final out = Map<String, int>.of(a);
  for (final e in b.entries) {
    final old = out[e.key];
    if (old == null || e.value > old) out[e.key] = e.value;
  }
  return out;
}

int _stampOf(Object? value) => (value as num?)?.toInt() ?? 0;

/// 逐集观看状态：按实体 LWW + 删除墓碑合并；已看状态不被旧进度降级。
Map<String, dynamic>? _mergeEpisodeWatchStates(
  Object? current,
  Object? incoming,
) {
  if (current is! Map || incoming is! Map) return null;
  final merged = <String, Map<String, dynamic>>{};
  final rawCurrent = current['entries'];
  if (rawCurrent is Map) {
    rawCurrent.forEach((k, v) {
      if (v is Map) {
        merged[k.toString()] = Map<String, dynamic>.from(v);
      }
    });
  }
  final deleted = _mergeIntMaps(
    _intMap(current['deleted']),
    _intMap(incoming['deleted']),
  );
  final rawIncoming = incoming['entries'];
  if (rawIncoming is Map) {
    rawIncoming.forEach((k, v) {
      if (v is! Map) return;
      final key = k.toString();
      final next = Map<String, dynamic>.from(v);
      final old = merged[key];
      if (old == null) {
        merged[key] = next;
        return;
      }
      final oldManual = _stampOf(old['manualUnwatchedAtMs']);
      final nextManual = _stampOf(next['manualUnwatchedAtMs']);
      // 手工改回未看：比旧记录新时覆盖旧“已看”。
      if (nextManual > 0 &&
          nextManual >= oldManual &&
          next['status'] != 'watched' &&
          nextManual >= _stampOf(old['updatedAtMs'])) {
        merged[key] = next;
        return;
      }
      // 旧窗口重放的“已看”不能复活用户已经手工撤销的集。
      if (oldManual > 0 &&
          old['status'] != 'watched' &&
          oldManual >= _stampOf(next['updatedAtMs']) &&
          next['status'] == 'watched') {
        return;
      }
      final oldWatched = old['status'] == 'watched';
      final nextWatched = next['status'] == 'watched';
      if (oldWatched != nextWatched) {
        if (nextWatched) merged[key] = next;
        return;
      }
      if (_stampOf(next['updatedAtMs']) > _stampOf(old['updatedAtMs'])) {
        merged[key] = next;
      }
    });
  }
  merged.removeWhere((key, rec) {
    final tomb = deleted[key];
    if (tomb == null) return false;
    return _stampOf(rec['updatedAtMs']) <= tomb;
  });
  return {
    'version': 2,
    'entries': merged,
    if (deleted.isNotEmpty) 'deleted': deleted,
  };
}

/// 按剧倍速：entries 保留旧格式数值映射，updatedAt/deleted 提供版本与重置墓碑。
Map<String, dynamic>? _mergePerSeriesSpeed(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  final entries = <String, double>{};
  final updatedAt = <String, int>{};
  final curEntries = current['entries'];
  final curUpdated = _intMap(current['updatedAt']);
  if (curEntries is Map) {
    curEntries.forEach((k, v) {
      if (v is num && v > 0) {
        final key = k.toString();
        entries[key] = v.toDouble();
        updatedAt[key] = curUpdated[key] ?? 0;
      }
    });
  }
  final deleted = _mergeIntMaps(
    _intMap(current['deleted']),
    _intMap(incoming['deleted']),
  );
  final inUpdated = _intMap(incoming['updatedAt']);
  final inEntries = incoming['entries'];
  if (inEntries is Map) {
    inEntries.forEach((k, v) {
      if (v is! num || v <= 0) return;
      final key = k.toString();
      final inAt = inUpdated[key] ?? 0;
      final old = entries[key];
      if (old == null) {
        final tomb = deleted[key];
        if (tomb == null || inAt > tomb) {
          entries[key] = v.toDouble();
          updatedAt[key] = inAt;
        }
      } else {
        final oldAt = updatedAt[key] ?? 0;
        if (inAt > oldAt || (inAt == oldAt && oldAt == 0)) {
          entries[key] = v.toDouble();
          updatedAt[key] = inAt;
        }
      }
    });
  }
  entries.removeWhere((key, _) {
    final tomb = deleted[key];
    if (tomb == null) return false;
    if ((updatedAt[key] ?? 0) <= tomb) {
      updatedAt.remove(key);
      return true;
    }
    return false;
  });
  return {
    'version': 2,
    'entries': entries,
    'updatedAt': updatedAt,
    if (deleted.isNotEmpty) 'deleted': deleted,
  };
}

Map<String, int> _intMap(Object? raw) {
  final out = <String, int>{};
  if (raw is Map) {
    raw.forEach((k, v) {
      if (v is num) out[k.toString()] = v.toInt();
    });
  }
  return out;
}

({Map<String, Map<String, dynamic>> items, Map<String, int> deleted})?
_parseBookmarkDoc(Object? raw) {
  if (raw is List) {
    final items = <String, Map<String, dynamic>>{};
    for (final entry in raw) {
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);
      final id = map['id'];
      if (id is String && id.isNotEmpty) items[id] = map;
    }
    return (items: items, deleted: <String, int>{});
  }
  if (raw is! Map) return null;
  final items = <String, Map<String, dynamic>>{};
  final rawItems = raw['items'];
  if (rawItems is List) {
    for (final entry in rawItems) {
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);
      final id = map['id'];
      if (id is String && id.isNotEmpty) items[id] = map;
    }
  } else if (rawItems != null) {
    return null;
  }
  return (items: items, deleted: _intMap(raw['deleted']));
}

Map<String, dynamic>? _mergeVideoBookmarks(Object? current, Object? incoming) {
  final cur = _parseBookmarkDoc(current);
  final inc = _parseBookmarkDoc(incoming);
  if (cur == null || inc == null) return null;
  final items = <String, Map<String, dynamic>>{
    for (final e in cur.items.entries) e.key: Map<String, dynamic>.of(e.value),
  };
  final deleted = _mergeIntMaps(cur.deleted, inc.deleted);
  for (final e in inc.items.entries) {
    final key = e.key;
    final next = e.value;
    final nextAt = _stampOf(next['updatedAtMs'] ?? next['createdAtMs']);
    final old = items[key];
    if (old == null) {
      final tomb = deleted[key];
      if (tomb == null || nextAt > tomb) items[key] = Map.of(next);
    } else {
      final oldAt = _stampOf(old['updatedAtMs'] ?? old['createdAtMs']);
      if (nextAt > oldAt) items[key] = Map.of(next);
    }
  }
  items.removeWhere((key, item) {
    final tomb = deleted[key];
    if (tomb == null) return false;
    final at = _stampOf(item['updatedAtMs'] ?? item['createdAtMs']);
    return at <= tomb;
  });
  return {
    'version': 2,
    'items': items.values.toList(),
    if (deleted.isNotEmpty) 'deleted': deleted,
  };
}

Map<String, dynamic>? _mergeSubtitleOffsets(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  final entries = <String, Map<String, dynamic>>{};
  final curEntries = current['entries'];
  if (curEntries is Map) {
    curEntries.forEach((k, v) {
      if (v is Map) {
        entries[k.toString()] = {
          'offsetMs': (v['offsetMs'] as num?)?.toInt() ?? 0,
          'updatedAtMs': (v['updatedAtMs'] as num?)?.toInt() ?? 0,
        };
      } else if (v is num) {
        entries[k.toString()] = {'offsetMs': v.toInt(), 'updatedAtMs': 0};
      }
    });
  }
  final deleted = _mergeIntMaps(
    _intMap(current['deleted']),
    _intMap(incoming['deleted']),
  );
  final inEntries = incoming['entries'];
  if (inEntries is Map) {
    inEntries.forEach((k, v) {
      final key = k.toString();
      int offsetMs = 0;
      int at = 0;
      if (v is Map) {
        offsetMs = (v['offsetMs'] as num?)?.toInt() ?? 0;
        at = (v['updatedAtMs'] as num?)?.toInt() ?? 0;
      } else if (v is num) {
        offsetMs = v.toInt();
      } else {
        return;
      }
      final next = {'offsetMs': offsetMs, 'updatedAtMs': at};
      final old = entries[key];
      if (old == null) {
        final tomb = deleted[key];
        if (tomb == null || at > tomb) entries[key] = next;
      } else if (at > ((old['updatedAtMs'] as num?)?.toInt() ?? 0)) {
        entries[key] = next;
      }
    });
  }
  entries.removeWhere((key, rec) {
    final tomb = deleted[key];
    if (tomb == null) return false;
    return ((rec['updatedAtMs'] as num?)?.toInt() ?? 0) <= tomb;
  });
  return {
    'version': 2,
    'entries': entries,
    if (deleted.isNotEmpty) 'deleted': deleted,
  };
}

Map<String, dynamic>? _mergeAssociations(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  Map<String, Map<String, dynamic>> decisionsOf(Object? raw) {
    final out = <String, Map<String, dynamic>>{};
    if (raw is List) {
      for (final entry in raw) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final id = map['id'];
        if (id is String && id.isNotEmpty) out[id] = map;
      }
    }
    return out;
  }

  List<List<dynamic>> undoOf(Object? raw) {
    final out = <List<dynamic>>[];
    if (raw is List) {
      for (final frame in raw) {
        if (frame is List) out.add(List<dynamic>.of(frame));
      }
    }
    return out;
  }

  final merged = decisionsOf(current['decisions']);
  for (final e in decisionsOf(incoming['decisions']).entries) {
    final old = merged[e.key];
    if (old == null) {
      merged[e.key] = e.value;
      continue;
    }
    final oldAt = _stampOf(old['updatedAtMs']);
    final nextAt = _stampOf(e.value['updatedAtMs']);
    final oldHuman = old['decidedBy'] == 'human';
    final nextHuman = e.value['decidedBy'] == 'human';
    if (nextAt > oldAt ||
        (nextAt == oldAt && nextHuman && !oldHuman) ||
        (nextAt == oldAt && !oldHuman && !nextHuman && oldAt == 0)) {
      merged[e.key] = e.value;
    }
  }
  final curUndo = undoOf(current['undo']);
  final undo = curUndo.isNotEmpty ? curUndo : undoOf(incoming['undo']);
  return {'version': 1, 'decisions': merged.values.toList(), 'undo': undo};
}

/// 单个配置对象：带 updatedAtMs 时按时间 LWW；旧格式无时间戳按旧行为兼容。
/// 返回空 Map 表示保留现有值不必写入。
Map<String, dynamic>? _mergeStampedObject(Object? current, Object? incoming) {
  if (current is! Map || incoming is! Map) return null;
  final curAt = _stampOf(current['updatedAtMs']);
  final inAt = _stampOf(incoming['updatedAtMs']);
  if (inAt > curAt) return Map<String, dynamic>.from(incoming);
  if (inAt == curAt && curAt == 0) return Map<String, dynamic>.from(incoming);
  return const <String, dynamic>{};
}
