// 成员个人备份的真实读写与事务：A 侧接入 C 的 MemberBackupDocument。
//
// 只处理白名单字段；恢复前快照原始成员键，任一步失败整批回滚。
import 'dart:convert';

import '../../models/user_data.dart';
import '../../models/viewer_identity.dart';
import '../../ui/widgets/follow_center/follow_center.dart';
import '../family_profiles/member_backup.dart';
import '../local_store.dart';
import '../player/player_assistant_prefs.dart';
import '../sync/history_sync.dart';
import '../viewing/viewing_event_store.dart';
import '../viewing_stats/viewing_stats.dart';

class MemberBackupRestoreResult {
  const MemberBackupRestoreResult({
    required this.ok,
    this.reason = '',
    this.favorites = 0,
    this.history = 0,
    this.episodeStates = 0,
    this.bookmarks = 0,
    this.viewingEvents = 0,
    this.followRestored = false,
    this.followSkipped = false,
    this.deletionsSkipped = 0,
    this.historyClearApplied = false,
  });

  final bool ok;
  final String reason;
  final int favorites;
  final int history;
  final int episodeStates;
  final int bookmarks;
  final int viewingEvents;
  final bool followRestored;
  final bool followSkipped;
  final int deletionsSkipped;
  final bool historyClearApplied;
}

class MemberBackupService {
  MemberBackupService(this.store, {this.subscriptionId = ''});
  final LocalStore store;
  final String subscriptionId;

  static const List<String> _keys = [
    LocalStore.kFavorites,
    LocalStore.kHistory,
    LocalStore.kHistoryTombstones,
    LocalStore.kEpisodeWatchStates,
    LocalStore.kVideoBookmarks,
    LocalStore.kFollowBooks,
    LocalStore.kViewingEvents,
  ];

  MemberBackupDocument build(ViewerId memberId, {int? nowMs}) {
    final favorites = store
        .loadFavoritesForViewer(memberId)
        .map(_favoriteToJson)
        .toList(growable: false);
    final history = store
        .loadHistoryForViewer(memberId)
        .map(_historyToJson)
        .toList(growable: false);
    final tombstones = store.loadHistoryTombstonesForViewer(memberId);
    final deleted = <Map<String, dynamic>>[
      for (final entry in tombstones.deletedVersions.entries)
        {
          'key': entry.key,
          // v2：保留完整版本（16 位毫秒|事件序号），旧字段只作兼容展示。
          'deletedVersion': entry.value,
          'deletedAtMs': HistorySyncVersion.updatedAtOf(entry.value),
        },
    ];
    final states = EpisodeWatchStateStore(
      store,
      viewerId: memberId,
    ).load().values;
    final episodeStates = <Map<String, dynamic>>[
      for (final record in states) _episodeStateToJson(record),
    ];
    final bookmarks = VideoBookmarkStore(
      store,
      viewerId: memberId,
    ).loadAll().map(_bookmarkToJson).toList(growable: false);
    final events = ViewingEventStore(store, viewerId: memberId).load();
    final eventMaps = events.map(_viewingEventToJson).toList(growable: false);
    int? statsStart;
    for (final event in events) {
      if (statsStart == null || event.startedAtMs < statsStart) {
        statsStart = event.startedAtMs;
      }
    }
    return MemberBackupDocument(
      memberId: memberId.value,
      exportedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
      favorites: favorites,
      history: history,
      deletedHistory: deleted,
      episodeStates: episodeStates,
      bookmarks: bookmarks,
      followBook: _readFollowBookJson(memberId),
      subscriptionId: subscriptionId.isEmpty ? null : subscriptionId,
      historyClearVersion: tombstones.clearVersion,
      viewingEvents: eventMaps,
      includeReminders: false,
      statsStartAtMs: statsStart,
    );
  }

  Future<MemberBackupRestoreResult> restore(
    MemberBackupDocument doc, {
    required ViewerId target,
  }) async {
    if (doc.memberId != target.value) {
      return const MemberBackupRestoreResult(ok: false, reason: '成员标识不一致');
    }
    final snapshots = <String, String?>{
      for (final key in _keys)
        key: store.readScopedStringForViewer(key, target),
    };
    var followRestored = false;
    var followSkipped = false;
    var deletionsSkipped = 0;
    var clearApplied = false;
    try {
      final localHistory = store.loadHistoryForViewer(target);
      final localTombstones = store.loadHistoryTombstonesForViewer(target);
      final incoming = <HistorySyncEvent>[];
      final invalidDeletedKeys = <String>{};

      final clearVersion = doc.historyClearVersion;
      if (clearVersion != null) {
        final event = _eventOf(HistorySyncOp.clearAll, clearVersion);
        if (event == null) {
          deletionsSkipped++;
        } else {
          incoming.add(event);
          clearApplied = true;
        }
      }

      for (final raw in doc.deletedHistory) {
        final key = (raw['key'] ?? '').toString();
        if (key.isEmpty) continue;
        var version = (raw['deletedVersion'] as String?)?.trim() ?? '';
        if (!_isHistoryVersion(version)) {
          final at = (raw['deletedAtMs'] as num?)?.toInt() ?? 0;
          if (at <= 0) {
            // 旧包把版本字符串解析成 0：无法可靠恢复，跳过且不虚构原值。
            invalidDeletedKeys.add(key);
            deletionsSkipped++;
            continue;
          }
          // 旧包有毫秒但丢失事件序号：保留时间并补确定性降级版本。
          version = HistorySyncVersion.of(
            updatedAt: at,
            eventId: 'legacy-backup',
          );
          deletionsSkipped++;
        }
        final event = _eventOf(HistorySyncOp.delete, version, key: key);
        if (event == null) {
          deletionsSkipped++;
          continue;
        }
        incoming.add(event);
      }

      for (final raw in doc.history) {
        final key = (raw['key'] ?? '').toString();
        // 无法恢复删除版本的同一 key 不再作为正常记录导入，避免旧包复活。
        if (key.isEmpty || invalidDeletedKeys.contains(key)) continue;
        final item = _historyItemFromJson(raw);
        if (item == null) continue;
        final version = _versionOf(raw['version'], item);
        incoming.add(
          HistorySyncEvent(
            op: HistorySyncOp.upsert,
            eventId: version.substring(version.indexOf('|') + 1),
            updatedAt: HistorySyncVersion.updatedAtOf(version),
            key: key,
            item: item,
          ),
        );
      }

      // 历史、删除、整库清空由共享 LWW 内核按同一版本顺序合并；
      // 合并结果已淘汰早于墓碑/清空版本的旧记录。
      final merged = mergeHistory(
        current: localHistory,
        incoming: incoming,
        deletedVersions: localTombstones.deletedVersions,
        clearVersion: localTombstones.clearVersion,
      );
      final mergedTombstones = HistoryTombstones(
        deletedVersions: merged.deletedVersions,
        clearVersion: merged.clearVersion,
      );

      final followSlot = doc.subscriptionId;
      final canRestoreFollow =
          doc.followBook != null &&
          followSlot != null &&
          followSlot.trim().isNotEmpty;
      if (doc.followBook != null && !canRestoreFollow) followSkipped = true;
      final followBook = canRestoreFollow
          ? _mergeFollowBook(target, followSlot, doc.followBook!)
          : null;

      final favorites = _mergeFavorites(
        store.loadFavoritesForViewer(target),
        doc.favorites,
      );
      final states = _mergeEpisodeStates(
        EpisodeWatchStateStore(store, viewerId: target).load(),
        doc.episodeStates,
      );
      final bookmarkStore = VideoBookmarkStore(store, viewerId: target);
      final bookmarks = _mergeBookmarks(bookmarkStore.loadAll(), doc.bookmarks);
      final events = _viewingEvents(doc.viewingEvents, target);

      final ok =
          await store.writeFavoritesForViewer(target, favorites) &&
          await store.writeHistoryRawForViewer(target, merged.items) &&
          await store.writeHistoryTombstonesRawForViewer(
            target,
            mergedTombstones,
          ) &&
          await EpisodeWatchStateStore(
            store,
            viewerId: target,
          ).saveAll(states) &&
          await bookmarkStore.saveAll(bookmarks) &&
          (followBook == null ||
              await _writeFollowBook(target, followSlot!, followBook)) &&
          (events.isEmpty ||
              await ViewingEventStore(store, viewerId: target).append(events));
      if (!ok) throw StateError('写入失败');
      followRestored = followBook != null;
      return MemberBackupRestoreResult(
        ok: true,
        favorites: favorites.length,
        history: merged.items.length,
        episodeStates: states.length,
        bookmarks: bookmarks.length,
        viewingEvents: events.length,
        followRestored: followRestored,
        followSkipped: followSkipped,
        deletionsSkipped: deletionsSkipped,
        historyClearApplied: clearApplied,
      );
    } catch (_) {
      var rollbackOk = true;
      for (final entry in snapshots.entries) {
        final restored = await store.writeScopedStringForViewerOrRemove(
          entry.key,
          target,
          entry.value,
        );
        rollbackOk = rollbackOk && restored;
      }
      return MemberBackupRestoreResult(
        ok: false,
        reason: rollbackOk ? '备份写入失败，已回滚' : '备份写入失败，回滚未完整完成',
        followSkipped: followSkipped,
        deletionsSkipped: deletionsSkipped,
      );
    }
  }

  // --- 导出映射（白名单字段，不含播放地址/请求头） ---

  static Map<String, dynamic> _favoriteToJson(FavoriteItem item) => {
    'key': item.key,
    'vodId': item.vodId,
    'name': item.name,
    'pic': item.pic,
    'sourceKey': item.sourceKey,
    'sourceName': item.sourceName,
    'remarks': item.remarks,
    'year': item.year,
    'type': item.type,
    'createdAtMs': item.createdAt,
    'updatedAtMs': item.updatedAt,
  };

  static Map<String, dynamic> _historyToJson(HistoryItem item) => {
    'key': item.key,
    'vodId': item.vodId,
    'detailLookupId': item.detailLookupId,
    'name': item.name,
    'pic': item.pic,
    'sourceKey': item.sourceKey,
    'sourceName': item.sourceName,
    'remarks': item.remarks,
    'episodeName': item.episodeName,
    'positionMs': item.positionMs,
    'durationMs': item.durationMs,
    'progress': item.progress,
    'updatedAtMs': item.updatedAt,
    // 与共享快照同一口径：保留可比较版本，避免同毫秒被旧快照顶掉。
    'version': HistorySyncVersion.of(
      updatedAt: item.updatedAt,
      eventId: 'local:${item.key}',
    ),
  };

  static Map<String, dynamic> _episodeStateToJson(EpisodeWatchRecord record) {
    final parts = record.key.split('|');
    final workId = parts.length >= 4
        ? parts.sublist(0, parts.length - 2).join('|')
        : record.key;
    final episodeId = parts.length >= 2 ? parts[parts.length - 2] : '';
    return {
      'key': record.key,
      'workId': workId,
      'episodeId': episodeId,
      'watched': record.status == EpisodeWatchStatus.watched,
      'positionMs': record.positionMs,
      'durationMs': record.durationMs,
      'updatedAtMs': record.updatedAtMs,
    };
  }

  static Map<String, dynamic> _bookmarkToJson(VideoBookmark bookmark) => {
    'workId': bookmark.workKey,
    'episodeId': bookmark.episodeKey,
    'positionMs': bookmark.positionMs,
    'createdAtMs': bookmark.createdAtMs,
    'label': bookmark.label,
  };

  static Map<String, dynamic> _viewingEventToJson(ViewingEvent event) => {
    'id': event.id,
    'memberId': event.memberId,
    'profileId': event.profileId,
    'workId': event.workId,
    if (event.episodeId != null) 'episodeId': event.episodeId,
    if (event.sessionId != null) 'sessionId': event.sessionId,
    'startedAtMs': event.startedAtMs,
    'endedAtMs': event.endedAtMs,
    'activeMs': event.activeMs,
    'utcOffsetMinutes': event.utcOffsetMinutes,
    'source': event.source,
    'incognito': event.incognito,
  };

  // --- 导入合并 ---

  List<FavoriteItem> _mergeFavorites(
    List<FavoriteItem> existing,
    List<Map<String, dynamic>> incoming,
  ) {
    final byKey = <String, FavoriteItem>{
      for (final item in existing) item.key: item,
    };
    for (final raw in incoming) {
      final item = FavoriteItem(
        key: (raw['key'] ?? '').toString(),
        name: (raw['name'] ?? '').toString(),
        createdAt: (raw['createdAtMs'] as num?)?.toInt() ?? 0,
        updatedAt: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
        sourceKey: (raw['sourceKey'] ?? '').toString(),
        sourceName: (raw['sourceName'] ?? '').toString(),
        vodId: (raw['vodId'] ?? '').toString(),
        pic: (raw['pic'] ?? '').toString(),
        remarks: (raw['remarks'] ?? '').toString(),
        year: (raw['year'] ?? '').toString(),
        type: (raw['type'] ?? '').toString(),
      );
      if (item.key.isEmpty) continue;
      final old = byKey[item.key];
      if (old == null || item.updatedAt >= old.updatedAt) {
        byKey[item.key] = item;
      }
    }
    return byKey.values.toList();
  }

  HistoryItem? _historyItemFromJson(Map<String, dynamic> raw) {
    final key = (raw['key'] ?? '').toString();
    if (key.isEmpty) return null;
    return HistoryItem(
      key: key,
      name: (raw['name'] ?? '').toString(),
      updatedAt: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
      sourceKey: (raw['sourceKey'] ?? '').toString(),
      sourceName: (raw['sourceName'] ?? '').toString(),
      vodId: (raw['vodId'] ?? '').toString(),
      detailRequestId: (raw['detailLookupId'] ?? '').toString(),
      pic: (raw['pic'] ?? '').toString(),
      remarks: (raw['remarks'] ?? '').toString(),
      episodeName: (raw['episodeName'] ?? '').toString(),
      positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
    );
  }

  /// 把完整版本还原为共享内核的事件；事件序号必须原样保留。
  HistorySyncEvent? _eventOf(
    HistorySyncOp op,
    String version, {
    String key = '',
  }) {
    final sep = version.indexOf('|');
    if (sep <= 0) return null;
    final updatedAt = int.tryParse(version.substring(0, sep));
    final eventId = version.substring(sep + 1);
    if (updatedAt == null || eventId.isEmpty) return null;
    return HistorySyncEvent(
      op: op,
      eventId: eventId,
      updatedAt: updatedAt,
      key: key,
    );
  }

  static bool _isHistoryVersion(String value) =>
      RegExp(r'^\d{16}\|.+$').hasMatch(value);

  static String _versionOf(Object? raw, HistoryItem item) {
    final value = raw is String ? raw.trim() : '';
    if (_isHistoryVersion(value)) return value;
    return HistorySyncVersion.of(
      updatedAt: item.updatedAt,
      eventId: 'local:${item.key}',
    );
  }

  Map<String, EpisodeWatchRecord> _mergeEpisodeStates(
    Map<String, EpisodeWatchRecord> existing,
    List<Map<String, dynamic>> incoming,
  ) {
    final out = Map<String, EpisodeWatchRecord>.of(existing);
    for (final raw in incoming) {
      final key = (raw['key'] ?? '').toString();
      if (key.isEmpty) continue;
      final watched = raw['watched'] == true;
      final updatedAt = (raw['updatedAtMs'] as num?)?.toInt() ?? 0;
      final old = out[key];
      if (old != null && old.updatedAtMs > updatedAt) continue;
      out[key] = EpisodeWatchRecord(
        key: key,
        status: watched
            ? EpisodeWatchStatus.watched
            : EpisodeWatchStatus.unwatched,
        positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
        durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
        updatedAtMs: updatedAt,
        evidence: 'import',
      );
    }
    return out;
  }

  List<VideoBookmark> _mergeBookmarks(
    List<VideoBookmark> existing,
    List<Map<String, dynamic>> incoming,
  ) {
    final byId = <String, VideoBookmark>{for (final b in existing) b.id: b};
    for (final raw in incoming) {
      final workId = (raw['workId'] ?? '').toString();
      final episodeId = (raw['episodeId'] ?? '').toString();
      final position = (raw['positionMs'] as num?)?.toInt() ?? 0;
      if (workId.isEmpty) continue;
      // 按内容三元组去重：重复导入同一备份不产生第二条书签。
      final signature = '$workId|$episodeId|$position';
      final duplicated = byId.values.any(
        (b) => '${b.workKey}|${b.episodeKey}|${b.positionMs}' == signature,
      );
      if (duplicated) continue;
      final id = 'import|$signature';
      byId[id] = VideoBookmark(
        id: id,
        workKey: workId,
        episodeKey: episodeId,
        episodeName: '',
        positionMs: position,
        durationMs: 0,
        label: (raw['label'] ?? '').toString(),
        createdAtMs: (raw['createdAtMs'] as num?)?.toInt() ?? 0,
      );
    }
    return byId.values.toList();
  }

  Map<String, dynamic>? _readFollowBookJson(ViewerId memberId) {
    final raw = store.readFollowBooksDocRawForViewer(memberId);
    if (raw == null || raw.isEmpty) return null;
    try {
      final doc = jsonDecode(raw);
      if (doc is! Map) return null;
      final slot = doc[subscriptionId];
      if (slot is! String || slot.isEmpty) return null;
      final book = jsonDecode(slot);
      return book is Map ? Map<String, dynamic>.from(book) : null;
    } catch (_) {
      return null;
    }
  }

  FollowBook? _mergeFollowBook(
    ViewerId target,
    String slot,
    Map<String, dynamic> incoming,
  ) {
    FollowBook imported;
    try {
      imported = FollowBook.fromJson(incoming);
    } catch (_) {
      throw const FormatException('追剧分组无法解析');
    }
    final current = store.readFollowBooksDocRawForViewer(target);
    if (current == null || current.isEmpty) return imported;
    try {
      final doc = jsonDecode(current);
      if (doc is Map) {
        final rawSlot = doc[slot];
        if (rawSlot is String && rawSlot.isNotEmpty) {
          final local = jsonDecode(rawSlot);
          if (local is Map) {
            return FollowBook.fromJson(Map<String, dynamic>.from(local))
                .merge(imported);
          }
        }
      }
    } catch (_) {}
    return imported;
  }

  /// 只写回导出时的原订阅槽位；其他订阅与其他成员保持不变。
  Future<bool> _writeFollowBook(
    ViewerId target,
    String slot,
    FollowBook book,
  ) => store.writeFollowBookRawForViewer(
    target,
    slot,
    jsonEncode(book.toJson()),
  );

  List<ViewingEvent> _viewingEvents(
    List<Map<String, dynamic>> incoming,
    ViewerId target,
  ) {
    final out = <ViewingEvent>[];
    for (final raw in incoming) {
      if (raw['memberId'] != target.value) continue;
      final id = (raw['id'] ?? '').toString();
      final workId = (raw['workId'] ?? '').toString();
      if (id.isEmpty || workId.isEmpty) continue;
      final activeMs = (raw['activeMs'] as num?)?.toInt() ?? 0;
      final started = (raw['startedAtMs'] as num?)?.toInt() ?? 0;
      final ended = (raw['endedAtMs'] as num?)?.toInt() ?? 0;
      if (activeMs <= 0 || started <= 0 || ended < started) continue;
      out.add((
        id: id,
        memberId: target.value,
        profileId: (raw['profileId'] ?? '').toString(),
        workId: workId,
        episodeId: (raw['episodeId'] ?? '').toString().isEmpty
            ? null
            : raw['episodeId'].toString(),
        sessionId: (raw['sessionId'] ?? '').toString().isEmpty
            ? null
            : raw['sessionId'].toString(),
        startedAtMs: started,
        endedAtMs: ended,
        activeMs: activeMs,
        utcOffsetMinutes: (raw['utcOffsetMinutes'] as num?)?.toInt() ?? 0,
        source: (raw['source'] ?? 'import').toString(),
        incognito: raw['incognito'] == true,
      ));
    }
    return out;
  }
}
