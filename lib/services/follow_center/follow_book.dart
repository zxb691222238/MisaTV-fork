// P 侧导入适配（A）：Dart 不允许下划线开头的命名参数，私有构造只能显式赋值；
// 保留显式赋值并关闭该 lint，逻辑与 B 交付一致。
// ignore_for_file: prefer_initializing_formals

/// Persistent follow-center book (interface v1).
///
/// The book only keeps follow-center state: explicit follow status, custom
/// groups and work-to-group assignments, preferences, update baselines,
/// trusted update events and tombstones needed for safe merges. It never
/// stores favorites, URLs, posters or a second copy of watch history.
library;

/// Maximum length (in Unicode code units, matching the UI counter) of a
/// custom group name after trimming and whitespace collapsing.
const int kFollowGroupNameMaxLength = 24;

/// Maximum number of trusted update events kept in a book.
const int kFollowUpdateEventLimit = 500;

/// Follow status buckets shown in the follow center.
enum FollowStatus {
  watching('watching', '正在追'),
  wantToWatch('want', '想看'),
  completed('completed', '已看完'),
  dropped('dropped', '已弃剧');

  const FollowStatus(this.wireName, this.label);

  /// Stable JSON value.
  final String wireName;

  /// Chinese label shown in the UI.
  final String label;

  /// Parses a wire value; returns `null` for unknown values.
  static FollowStatus? tryParse(String value) {
    for (final status in FollowStatus.values) {
      if (status.wireName == value) return status;
    }
    return null;
  }
}

/// Thrown by [FollowBook.fromJson] when persisted data is malformed.
///
/// Hosts must keep the original payload and surface a recovery path; they
/// must never catch this error and silently write [FollowBook.empty] back.
class FollowBookFormatException implements Exception {
  const FollowBookFormatException(this.message);

  final String message;

  @override
  String toString() => 'FollowBookFormatException: $message';
}

/// Thrown by mutating [FollowBook] methods when an argument violates a rule
/// (empty or duplicate group name, unknown group, empty identifier, ...).
class FollowBookValidationException implements Exception {
  const FollowBookValidationException(this.message);

  final String message;

  @override
  String toString() => 'FollowBookValidationException: $message';
}

/// A user-created custom group.
class FollowGroup {
  const FollowGroup({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final int createdAt;
  final int updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  @override
  String toString() => 'FollowGroup($id, $name, $createdAt, $updatedAt)';
}

/// A trusted "new episode" event kept for later reminder work (04C).
///
/// The module never schedules system notifications itself; it only records
/// trustworthy events produced from [compareFollowEpisodes] results.
class FollowUpdateEvent {
  const FollowUpdateEvent({
    required this.workId,
    required this.episodeId,
    required this.detectedAt,
    this.scheduledAt,
    this.estimated = false,
  });

  final String workId;
  final String episodeId;

  /// Local epoch milliseconds when the new episode was first detected.
  final int detectedAt;

  /// Local epoch milliseconds of the trusted schedule, if any.
  final int? scheduledAt;

  /// Whether [scheduledAt] was estimated rather than confirmed.
  final bool estimated;

  /// Local scheduled time, or `null` when there is no trusted date.
  DateTime? get scheduledLocal => scheduledAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(scheduledAt!, isUtc: false);

  /// Stable identity of the event within a book.
  String get key => '$workId\u0000$episodeId';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'workId': workId,
    'episodeId': episodeId,
    'detectedAt': detectedAt,
    'scheduledAt': scheduledAt,
    'estimated': estimated,
  };

  @override
  String toString() =>
      'FollowUpdateEvent($workId, $episodeId, $detectedAt, $scheduledAt)';
}

/// Normalizes a group name: trims and collapses internal whitespace.
String normalizeFollowGroupName(String raw) {
  return raw.trim().replaceAll(RegExp(r'\s+'), ' ');
}

/// Comparison key for duplicate group-name detection.
String followGroupNameKey(String raw) {
  return normalizeFollowGroupName(raw).toLowerCase();
}

class _Prefs {
  const _Prefs({
    required this.autoMarkWatched,
    required this.autoArchiveEnded,
    required this.updatedAt,
  });

  final bool autoMarkWatched;
  final bool autoArchiveEnded;
  final int updatedAt;

  _Prefs copyWith({
    bool? autoMarkWatched,
    bool? autoArchiveEnded,
    int? updatedAt,
  }) {
    return _Prefs(
      autoMarkWatched: autoMarkWatched ?? this.autoMarkWatched,
      autoArchiveEnded: autoArchiveEnded ?? this.autoArchiveEnded,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class _WorkEntry {
  const _WorkEntry({
    this.status,
    this.statusUpdatedAt = -1,
    this.groupId,
    this.groupUpdatedAt = -1,
  });

  final FollowStatus? status;

  /// `-1` means "never set". `>= 0` with a `null` status means "explicitly
  /// cleared at this time" and must survive merges against stale snapshots.
  final int statusUpdatedAt;
  final String? groupId;
  final int groupUpdatedAt;

  bool get isEmpty =>
      status == null &&
      statusUpdatedAt < 0 &&
      groupId == null &&
      groupUpdatedAt < 0;

  _WorkEntry copyWith({
    FollowStatus? status,
    bool clearStatus = false,
    int? statusUpdatedAt,
    String? groupId,
    bool clearGroup = false,
    int? groupUpdatedAt,
  }) {
    return _WorkEntry(
      status: clearStatus ? null : (status ?? this.status),
      statusUpdatedAt: statusUpdatedAt ?? this.statusUpdatedAt,
      groupId: clearGroup ? null : (groupId ?? this.groupId),
      groupUpdatedAt: groupUpdatedAt ?? this.groupUpdatedAt,
    );
  }
}

class _Baseline {
  const _Baseline({required this.known, required this.updatedAt});

  final Set<String> known;
  final int updatedAt;
}

/// Immutable follow-center book.
class FollowBook {
  FollowBook._({
    required _Prefs prefs,
    required Map<String, _WorkEntry> entries,
    required Map<String, FollowGroup> groups,
    required Map<String, int> deletedGroups,
    required Map<String, int> deletedWorks,
    required Map<String, _Baseline> baselines,
    required List<FollowUpdateEvent> events,
  }) : _prefs = prefs,
       _entries = entries,
       _groups = groups,
       _deletedGroups = deletedGroups,
       _deletedWorks = deletedWorks,
       _baselines = baselines,
       _events = events;

  /// Empty book: auto-mark watched is on, auto-archive ended is off.
  factory FollowBook.empty() {
    return FollowBook._(
      prefs: const _Prefs(
        autoMarkWatched: true,
        autoArchiveEnded: false,
        updatedAt: 0,
      ),
      entries: <String, _WorkEntry>{},
      groups: <String, FollowGroup>{},
      deletedGroups: <String, int>{},
      deletedWorks: <String, int>{},
      baselines: <String, _Baseline>{},
      events: <FollowUpdateEvent>[],
    );
  }

  /// Parses persisted JSON.
  ///
  /// Missing optional fields fall back to documented defaults. Wrong types,
  /// unknown versions, unknown status values, duplicate ids/names and dangling
  /// group references throw [FollowBookFormatException] instead of silently
  /// degrading to an empty book.
  factory FollowBook.fromJson(Map<String, dynamic> json) {
    final root = _asMap(json, r'$');

    var version = 1;
    if (root.containsKey('version')) {
      final raw = root['version'];
      if (raw is! int) {
        throw const FollowBookFormatException('version 必须是整数');
      }
      if (raw != 1) {
        throw FollowBookFormatException('不支持的数据版本: $raw');
      }
      version = raw;
    }
    assert(version == 1);

    final prefs = _parsePrefs(root);
    final groups = _parseGroups(root);
    final deletedGroups = _parseIntMap(root, 'deletedGroups');
    final deletedWorks = _parseIntMap(root, 'deletedWorks');

    // Groups hidden by a tombstone are not alive. Persisted books produced by
    // this module never contain dead groups, so this only triggers on damaged
    // data.
    for (final entry in deletedGroups.entries) {
      final group = groups[entry.key];
      if (group != null && group.updatedAt <= entry.value) {
        throw FollowBookFormatException('分组 ${entry.key} 同时存在于分组表与删除记录');
      }
    }

    final seenNames = <String, String>{};
    for (final group in groups.values) {
      final key = followGroupNameKey(group.name);
      final existing = seenNames[key];
      if (existing != null) {
        throw FollowBookFormatException('分组名称重复: ${group.name}');
      }
      seenNames[key] = group.id;
    }

    final entries = _parseWorks(root, groups);
    final baselines = _parseBaselines(root);
    final events = _parseEvents(root);

    return FollowBook._(
      prefs: prefs,
      entries: entries,
      groups: groups,
      deletedGroups: deletedGroups,
      deletedWorks: deletedWorks,
      baselines: baselines,
      events: events,
    );
  }

  final _Prefs _prefs;
  final Map<String, _WorkEntry> _entries;
  final Map<String, FollowGroup> _groups;
  final Map<String, int> _deletedGroups;
  final Map<String, int> _deletedWorks;
  final Map<String, _Baseline> _baselines;
  final List<FollowUpdateEvent> _events;

  /// Whether finishing an episode should auto-mark it watched (read by A).
  bool get autoMarkWatched => _prefs.autoMarkWatched;

  /// Whether reliably ended works with all regular episodes watched should be
  /// auto-archived to [FollowStatus.completed] (read by A).
  bool get autoArchiveEnded => _prefs.autoArchiveEnded;

  /// Custom groups sorted by creation time, then id.
  List<FollowGroup> get groups {
    final list = _groups.values.toList()
      ..sort((a, b) {
        final byCreated = a.createdAt.compareTo(b.createdAt);
        return byCreated != 0 ? byCreated : a.id.compareTo(b.id);
      });
    return List<FollowGroup>.unmodifiable(list);
  }

  /// Looks up an alive custom group.
  FollowGroup? groupById(String id) => _groups[id];

  /// Work id -> custom group id for every work assigned to a group.
  Map<String, String> get workGroups {
    final out = <String, String>{};
    for (final entry in _entries.entries) {
      final groupId = entry.value.groupId;
      if (groupId != null) out[entry.key] = groupId;
    }
    return Map<String, String>.unmodifiable(out);
  }

  /// Work id -> explicit status for works with an explicit status.
  Map<String, FollowStatus> get statuses {
    final out = <String, FollowStatus>{};
    for (final entry in _entries.entries) {
      final status = entry.value.status;
      if (status != null) out[entry.key] = status;
    }
    return Map<String, FollowStatus>.unmodifiable(out);
  }

  /// Explicit status for [workId], or `null` when the status is derived.
  FollowStatus? explicitStatusFor(String workId) => _entries[workId]?.status;

  /// Custom group id for [workId], or `null` when the work is not grouped.
  String? groupIdFor(String workId) => _entries[workId]?.groupId;

  /// Update baseline ids for [workId] (empty when no baseline exists).
  Set<String> baselineFor(String workId) {
    final baseline = _baselines[workId];
    if (baseline == null) return const <String>{};
    return Set<String>.unmodifiable(baseline.known);
  }

  /// Whether a baseline has been established for [workId].
  bool hasBaseline(String workId) => baselineFor(workId).isNotEmpty;

  /// Trusted new-episode events kept for 04C reminders, ascending by time.
  List<FollowUpdateEvent> get updateEvents =>
      List<FollowUpdateEvent>.unmodifiable(_events);

  /// Looks up a recorded update event for a work/episode pair.
  FollowUpdateEvent? updateEventFor(String workId, String episodeId) {
    for (final event in _events) {
      if (event.workId == workId && event.episodeId == episodeId) return event;
    }
    return null;
  }

  /// Toggles preferences. Returns `this` when nothing changes.
  FollowBook withPreferences({
    bool? autoMarkWatched,
    bool? autoArchiveEnded,
    int? at,
  }) {
    final nextMark = autoMarkWatched ?? _prefs.autoMarkWatched;
    final nextArchive = autoArchiveEnded ?? _prefs.autoArchiveEnded;
    if (nextMark == _prefs.autoMarkWatched &&
        nextArchive == _prefs.autoArchiveEnded) {
      return this;
    }
    final stamp = _nextStamp(at ?? _nowMs(), <int>[_prefs.updatedAt]);
    return _copy(
      prefs: _prefs.copyWith(
        autoMarkWatched: nextMark,
        autoArchiveEnded: nextArchive,
        updatedAt: stamp,
      ),
    );
  }

  /// Creates a custom group. [id] must be unique and never reused after a
  /// deletion; [name] must be non-empty, at most [kFollowGroupNameMaxLength]
  /// characters and unique (trimmed, whitespace-collapsed, case-insensitive).
  FollowBook createGroup({required String id, required String name, int? at}) {
    final cleanId = id.trim();
    if (cleanId.isEmpty || cleanId != id) {
      throw const FollowBookValidationException('分组标识不能为空');
    }
    if (_groups.containsKey(cleanId) || _deletedGroups.containsKey(cleanId)) {
      throw const FollowBookValidationException('分组标识已存在');
    }
    final cleanName = _validateGroupName(name, excludingId: null);
    final stamp = at ?? _nowMs();
    final group = FollowGroup(
      id: cleanId,
      name: cleanName,
      createdAt: stamp,
      updatedAt: stamp,
    );
    final groups = Map<String, FollowGroup>.of(_groups)..[cleanId] = group;
    return _copy(groups: groups);
  }

  /// Renames an alive group. Returns `this` when the normalized name is
  /// unchanged.
  FollowBook renameGroup(String id, String name, {int? at}) {
    final existing = _groups[id];
    if (existing == null) {
      throw const FollowBookValidationException('分组不存在');
    }
    final cleanName = _validateGroupName(name, excludingId: id);
    if (cleanName == existing.name) return this;
    final stamp = _nextStamp(at ?? _nowMs(), <int>[existing.updatedAt]);
    final groups = Map<String, FollowGroup>.of(_groups)
      ..[id] = FollowGroup(
        id: existing.id,
        name: cleanName,
        createdAt: existing.createdAt,
        updatedAt: stamp,
      );
    return _copy(groups: groups);
  }

  /// Deletes a custom group. Works, statuses, baselines and events are kept;
  /// only the group and its memberships are removed. Deleting an unknown or
  /// already deleted group returns `this`.
  FollowBook deleteGroup(String id, {int? at}) {
    final existing = _groups[id];
    if (existing == null) return this;
    final base = at ?? _nowMs();
    final stamp = _nextStamp(base, <int>[
      existing.updatedAt,
      _deletedGroups[id] ?? -1,
    ]);
    final groups = Map<String, FollowGroup>.of(_groups)..remove(id);
    final deletedGroups = Map<String, int>.of(_deletedGroups)..[id] = stamp;
    final entries = Map<String, _WorkEntry>.of(_entries);
    for (final workId in entries.keys.toList()) {
      final entry = entries[workId]!;
      if (entry.groupId == id) {
        entries[workId] = entry.copyWith(
          clearGroup: true,
          groupUpdatedAt: _nextStamp(stamp, <int>[entry.groupUpdatedAt]),
        );
      }
    }
    return _copy(
      groups: groups,
      deletedGroups: deletedGroups,
      entries: entries,
    );
  }

  /// Restores a previously deleted group (undo of [deleteGroup]).
  ///
  /// The same group id is revived with a newer timestamp than its tombstone so
  /// a stale replica holding the old tombstone cannot delete it again on
  /// [merge]. Memberships are restored only for works that are still
  /// ungrouped and untouched since the deletion; later moves are preserved.
  FollowBook restoreGroup({
    required String id,
    required String name,
    int createdAt = 0,
    Iterable<String> workIds = const <String>[],
    int? at,
  }) {
    final cleanId = id.trim();
    if (cleanId.isEmpty || cleanId != id) {
      throw const FollowBookValidationException('分组标识不能为空');
    }
    if (_groups.containsKey(cleanId)) {
      throw const FollowBookValidationException('分组已存在');
    }
    final cleanName = _validateGroupName(name, excludingId: cleanId);
    final tomb = _deletedGroups[cleanId] ?? -1;
    final stamp = _nextStamp(at ?? _nowMs(), <int>[tomb]);
    final group = FollowGroup(
      id: cleanId,
      name: cleanName,
      createdAt: createdAt > 0 && createdAt <= stamp ? createdAt : stamp,
      updatedAt: stamp,
    );
    final groups = Map<String, FollowGroup>.of(_groups)..[cleanId] = group;
    final deletedGroups = Map<String, int>.of(_deletedGroups)..remove(cleanId);
    final entries = Map<String, _WorkEntry>.of(_entries);
    for (final rawId in workIds.toSet()) {
      final workId = _requireWorkId(rawId);
      final entry = entries[workId] ?? const _WorkEntry();
      if (entry.groupId != null) continue;
      if (entry.groupUpdatedAt > tomb) continue;
      final workTomb = _deletedWorks[workId] ?? -1;
      if (workTomb >= stamp) continue;
      entries[workId] = entry.copyWith(
        groupId: cleanId,
        clearGroup: false,
        groupUpdatedAt: _nextStamp(stamp, <int>[
          entry.groupUpdatedAt,
          workTomb,
        ]),
      );
    }
    return _copy(
      groups: groups,
      deletedGroups: deletedGroups,
      entries: entries,
    );
  }

  /// Sets or clears the explicit status of one work.
  ///
  /// Passing `null` clears the explicit status so the UI derives it again
  /// (watched/progress -> watching, otherwise want-to-watch). The clear is
  /// timestamped so stale snapshots cannot resurrect the old status on merge.
  FollowBook setWorkStatus(String workId, FollowStatus? status, {int? at}) {
    final id = _requireWorkId(workId);
    final entry = _entries[id] ?? const _WorkEntry();
    if (entry.status == status && entry.statusUpdatedAt >= 0) return this;
    if (entry.status == null && status == null && entry.statusUpdatedAt < 0) {
      return this;
    }
    final stamp = _nextStamp(at ?? _nowMs(), <int>[
      entry.statusUpdatedAt,
      _deletedWorks[id] ?? -1,
    ]);
    final entries = Map<String, _WorkEntry>.of(_entries);
    entries[id] = entry.copyWith(
      status: status,
      clearStatus: status == null,
      statusUpdatedAt: stamp,
    );
    return _copy(entries: entries);
  }

  /// Sets or clears the custom group of one work.
  FollowBook setWorkGroup(String workId, String? groupId, {int? at}) {
    final id = _requireWorkId(workId);
    if (groupId != null && !_groups.containsKey(groupId)) {
      throw const FollowBookValidationException('分组不存在');
    }
    final entry = _entries[id] ?? const _WorkEntry();
    if (entry.groupId == groupId && entry.groupUpdatedAt >= 0) return this;
    if (entry.groupId == null && groupId == null && entry.groupUpdatedAt < 0) {
      return this;
    }
    final stamp = _nextStamp(at ?? _nowMs(), <int>[
      entry.groupUpdatedAt,
      _deletedWorks[id] ?? -1,
    ]);
    final entries = Map<String, _WorkEntry>.of(_entries);
    entries[id] = entry.copyWith(
      groupId: groupId,
      clearGroup: groupId == null,
      groupUpdatedAt: stamp,
    );
    return _copy(entries: entries);
  }

  /// Moves several works to [groupId] in one book mutation. `null` removes
  /// them from their current groups.
  FollowBook assignWorksToGroup(
    Iterable<String> workIds,
    String? groupId, {
    int? at,
  }) {
    if (groupId != null && !_groups.containsKey(groupId)) {
      throw const FollowBookValidationException('分组不存在');
    }
    final base = at ?? _nowMs();
    final entries = Map<String, _WorkEntry>.of(_entries);
    var changed = false;
    for (final rawId in workIds.toSet()) {
      final id = _requireWorkId(rawId);
      final entry = entries[id] ?? const _WorkEntry();
      if (entry.groupId == groupId && entry.groupUpdatedAt >= 0) continue;
      if (entry.groupId == null &&
          groupId == null &&
          entry.groupUpdatedAt < 0) {
        continue;
      }
      final stamp = _nextStamp(base, <int>[
        entry.groupUpdatedAt,
        _deletedWorks[id] ?? -1,
      ]);
      entries[id] = entry.copyWith(
        groupId: groupId,
        clearGroup: groupId == null,
        groupUpdatedAt: stamp,
      );
      changed = true;
    }
    return changed ? _copy(entries: entries) : this;
  }

  /// Sets the explicit status of several works in one book mutation.
  FollowBook setWorksStatus(
    Iterable<String> workIds,
    FollowStatus status, {
    int? at,
  }) {
    final base = at ?? _nowMs();
    final entries = Map<String, _WorkEntry>.of(_entries);
    var changed = false;
    for (final rawId in workIds.toSet()) {
      final id = _requireWorkId(rawId);
      final entry = entries[id] ?? const _WorkEntry();
      if (entry.status == status && entry.statusUpdatedAt >= 0) continue;
      final stamp = _nextStamp(base, <int>[
        entry.statusUpdatedAt,
        _deletedWorks[id] ?? -1,
      ]);
      entries[id] = entry.copyWith(status: status, statusUpdatedAt: stamp);
      changed = true;
    }
    return changed ? _copy(entries: entries) : this;
  }

  /// Forgets all follow-center state of a work (for example after the work is
  /// removed from favorites) and records a tombstone so stale snapshots cannot
  /// resurrect it on merge.
  FollowBook forgetWork(String workId, {int? at}) {
    final id = _requireWorkId(workId);
    final entry = _entries[id];
    final baseline = _baselines[id];
    final base = at ?? _nowMs();
    var stamp = _nextStamp(base, <int>[
      entry?.statusUpdatedAt ?? -1,
      entry?.groupUpdatedAt ?? -1,
      baseline?.updatedAt ?? -1,
      _deletedWorks[id] ?? -1,
    ]);
    for (final event in _events) {
      if (event.workId == id && event.detectedAt >= stamp) {
        stamp = event.detectedAt + 1;
      }
    }
    final entries = Map<String, _WorkEntry>.of(_entries)..remove(id);
    final baselines = Map<String, _Baseline>.of(_baselines)..remove(id);
    final events = _events
        .where((event) => event.workId != id)
        .toList(growable: false);
    final deletedWorks = Map<String, int>.of(_deletedWorks)..[id] = stamp;
    return _copy(
      entries: entries,
      baselines: baselines,
      events: events,
      deletedWorks: deletedWorks,
    );
  }

  /// Records the union of previously known ids and [nextKnown] as the update
  /// baseline. Passing an empty set never clears an existing memory.
  FollowBook updateBaseline(String workId, Set<String> nextKnown, {int? at}) {
    final id = _requireWorkId(workId);
    final cleaned = <String>{
      for (final value in nextKnown)
        if (value.trim().isNotEmpty) value,
    };
    final existing = _baselines[id];
    if (cleaned.isEmpty) return this;
    final merged = <String>{...?existing?.known, ...cleaned};
    if (existing != null && merged.length == existing.known.length) {
      return this;
    }
    final stamp = _nextStamp(at ?? _nowMs(), <int>[
      existing?.updatedAt ?? -1,
      _deletedWorks[id] ?? -1,
    ]);
    final baselines = Map<String, _Baseline>.of(_baselines)
      ..[id] = _Baseline(
        known: Set<String>.unmodifiable(merged),
        updatedAt: stamp,
      );
    return _copy(baselines: baselines);
  }

  /// Records trusted update events. Existing events for the same
  /// work/episode pair are kept (the first detection time wins); new events
  /// are capped to the latest [kFollowUpdateEventLimit] entries.
  FollowBook recordUpdateEvents(Iterable<FollowUpdateEvent> events) {
    final byKey = <String, FollowUpdateEvent>{
      for (final event in _events) event.key: event,
    };
    var changed = false;
    for (final event in events) {
      if (event.workId.trim().isEmpty ||
          event.episodeId.trim().isEmpty ||
          event.detectedAt < 0) {
        continue;
      }
      if (byKey.containsKey(event.key)) continue;
      final tomb = _deletedWorks[event.workId];
      if (tomb != null && tomb >= event.detectedAt) continue;
      byKey[event.key] = event;
      changed = true;
    }
    if (!changed) return this;
    final sorted = byKey.values.toList()..sort(_compareEvents);
    final capped = sorted.length > kFollowUpdateEventLimit
        ? sorted.sublist(sorted.length - kFollowUpdateEventLimit)
        : sorted;
    return _copy(events: List<FollowUpdateEvent>.unmodifiable(capped));
  }

  /// Merges two books edited concurrently (possibly from old snapshots).
  ///
  /// The result is deterministic, commutative and idempotent. For each field
  /// the newer timestamp wins; on a tie a cleared value / tombstone wins so
  /// deletions are never undone by stale data. Duplicate group names created
  /// concurrently are folded into the oldest group and memberships are
  /// remapped.
  FollowBook merge(FollowBook other) {
    if (identical(this, other)) return this;

    // Preferences: newer block wins; deterministic tie-break.
    final prefsPick = _pickPrefs(_prefs, other._prefs);
    final prefs = _prefs.copyWith(
      autoMarkWatched: prefsPick.autoMarkWatched,
      autoArchiveEnded: prefsPick.autoArchiveEnded,
      updatedAt: prefsPick.updatedAt,
    );

    // Group tombstones.
    final tombGroups = <String, int>{..._deletedGroups};
    for (final entry in other._deletedGroups.entries) {
      final current = tombGroups[entry.key];
      if (current == null || entry.value > current) {
        tombGroups[entry.key] = entry.value;
      }
    }

    // Group records: newer updatedAt wins; deterministic tie-break.
    final rawGroups = <String, FollowGroup>{..._groups};
    for (final group in other._groups.values) {
      final existing = rawGroups[group.id];
      if (existing == null || _groupWins(group, existing)) {
        rawGroups[group.id] = group;
      }
    }

    // Alive groups only; a tombstone wins ties.
    final aliveGroups = <String, FollowGroup>{};
    for (final group in rawGroups.values) {
      final tomb = tombGroups[group.id];
      if (tomb == null || group.updatedAt > tomb) {
        aliveGroups[group.id] = group;
      }
    }

    // Duplicate names across replicas: keep the oldest (createdAt, id),
    // remap memberships, tombstone the duplicates.
    final byName = <String, List<FollowGroup>>{};
    for (final group in aliveGroups.values) {
      byName.putIfAbsent(followGroupNameKey(group.name), () => []).add(group);
    }
    final remap = <String, String>{};
    final finalGroups = <String, FollowGroup>{};
    for (final bucket in byName.values) {
      bucket.sort((a, b) {
        final byCreated = a.createdAt.compareTo(b.createdAt);
        return byCreated != 0 ? byCreated : a.id.compareTo(b.id);
      });
      final canonical = bucket.first;
      finalGroups[canonical.id] = canonical;
      for (final duplicate in bucket.skip(1)) {
        remap[duplicate.id] = canonical.id;
        final previous = tombGroups[duplicate.id];
        if (previous == null || duplicate.updatedAt > previous) {
          tombGroups[duplicate.id] = duplicate.updatedAt;
        }
      }
    }

    // Work entries.
    final workIds = <String>{..._entries.keys, ...other._entries.keys};
    final entries = <String, _WorkEntry>{};
    for (final workId in workIds) {
      final a = _entries[workId];
      final b = other._entries[workId];
      final tomb = _maxInt(
        _deletedWorks[workId] ?? -1,
        other._deletedWorks[workId] ?? -1,
      );

      // Status.
      final statusTs = _maxInt(
        a?.statusUpdatedAt ?? -1,
        b?.statusUpdatedAt ?? -1,
      );
      var status = _pickStatus(a, b);
      var keptStatusTs = statusTs;
      if (keptStatusTs <= tomb) {
        status = null;
        keptStatusTs = -1;
      }

      // Group.
      final groupTs = _maxInt(a?.groupUpdatedAt ?? -1, b?.groupUpdatedAt ?? -1);
      var groupId = _pickGroupId(a, b);
      var keptGroupTs = groupTs;
      if (keptGroupTs <= tomb) {
        groupId = null;
        keptGroupTs = -1;
      }
      if (groupId != null) {
        final mapped = remap[groupId] ?? groupId;
        if (!finalGroups.containsKey(mapped)) {
          groupId = null;
          keptGroupTs = -1;
        } else {
          groupId = mapped;
        }
      }

      final entry = _WorkEntry(
        status: status,
        statusUpdatedAt: keptStatusTs,
        groupId: groupId,
        groupUpdatedAt: keptGroupTs,
      );
      if (!entry.isEmpty) entries[workId] = entry;
    }

    // Baselines: union of known ids; dropped only when a newer work tombstone
    // exists.
    final baselines = <String, _Baseline>{};
    final baselineWorkIds = <String>{
      ..._baselines.keys,
      ...other._baselines.keys,
    };
    for (final workId in baselineWorkIds) {
      final a = _baselines[workId];
      final b = other._baselines[workId];
      final known = <String>{...?a?.known, ...?b?.known};
      if (known.isEmpty) continue;
      final updatedAt = _maxInt(a?.updatedAt ?? -1, b?.updatedAt ?? -1);
      final tomb = _maxInt(
        _deletedWorks[workId] ?? -1,
        other._deletedWorks[workId] ?? -1,
      );
      if (updatedAt <= tomb) continue;
      baselines[workId] = _Baseline(
        known: Set<String>.unmodifiable(known),
        updatedAt: updatedAt,
      );
    }

    // Update events: union by key, deterministic pick.
    final eventByKey = <String, FollowUpdateEvent>{};
    for (final event in <FollowUpdateEvent>[..._events, ...other._events]) {
      final tomb = _maxInt(
        _deletedWorks[event.workId] ?? -1,
        other._deletedWorks[event.workId] ?? -1,
      );
      if (tomb >= event.detectedAt) continue;
      final existing = eventByKey[event.key];
      if (existing == null || _eventWins(event, existing)) {
        eventByKey[event.key] = event;
      }
    }
    final mergedEvents = eventByKey.values.toList()..sort(_compareEvents);
    final cappedEvents = mergedEvents.length > kFollowUpdateEventLimit
        ? mergedEvents.sublist(mergedEvents.length - kFollowUpdateEventLimit)
        : mergedEvents;

    final deletedWorks = <String, int>{..._deletedWorks};
    for (final entry in other._deletedWorks.entries) {
      final current = deletedWorks[entry.key];
      if (current == null || entry.value > current) {
        deletedWorks[entry.key] = entry.value;
      }
    }

    return FollowBook._(
      prefs: prefs,
      entries: entries,
      groups: finalGroups,
      deletedGroups: tombGroups,
      deletedWorks: deletedWorks,
      baselines: baselines,
      events: List<FollowUpdateEvent>.unmodifiable(cappedEvents),
    );
  }

  /// Serializes the book into a deterministic JSON map.
  Map<String, dynamic> toJson() {
    final worksJson = <String, dynamic>{};
    for (final workId in _entries.keys.toList()..sort()) {
      final entry = _entries[workId]!;
      final item = <String, dynamic>{};
      if (entry.status != null) item['status'] = entry.status!.wireName;
      if (entry.statusUpdatedAt >= 0) {
        item['statusUpdatedAt'] = entry.statusUpdatedAt;
      }
      if (entry.groupId != null) item['groupId'] = entry.groupId;
      if (entry.groupUpdatedAt >= 0) {
        item['groupUpdatedAt'] = entry.groupUpdatedAt;
      }
      if (item.isNotEmpty) worksJson[workId] = item;
    }

    final groupsJson = groups.map((group) => group.toJson()).toList();

    final baselinesJson = <String, dynamic>{};
    for (final workId in _baselines.keys.toList()..sort()) {
      final baseline = _baselines[workId]!;
      final known = baseline.known.toList()..sort();
      baselinesJson[workId] = <String, dynamic>{
        'known': known,
        'updatedAt': baseline.updatedAt,
      };
    }

    return <String, dynamic>{
      'version': 1,
      'preferences': <String, dynamic>{
        'autoMarkWatched': _prefs.autoMarkWatched,
        'autoArchiveEnded': _prefs.autoArchiveEnded,
        'updatedAt': _prefs.updatedAt,
      },
      'works': worksJson,
      'groups': groupsJson,
      'deletedGroups': _sortedIntMap(_deletedGroups),
      'deletedWorks': _sortedIntMap(_deletedWorks),
      'baselines': baselinesJson,
      'updateEvents': _events.map((event) => event.toJson()).toList(),
    };
  }

  FollowBook _copy({
    _Prefs? prefs,
    Map<String, _WorkEntry>? entries,
    Map<String, FollowGroup>? groups,
    Map<String, int>? deletedGroups,
    Map<String, int>? deletedWorks,
    Map<String, _Baseline>? baselines,
    List<FollowUpdateEvent>? events,
  }) {
    return FollowBook._(
      prefs: prefs ?? _prefs,
      entries: entries ?? _entries,
      groups: groups ?? _groups,
      deletedGroups: deletedGroups ?? _deletedGroups,
      deletedWorks: deletedWorks ?? _deletedWorks,
      baselines: baselines ?? _baselines,
      events: events ?? _events,
    );
  }

  String _validateGroupName(String raw, {required String? excludingId}) {
    final clean = normalizeFollowGroupName(raw);
    if (clean.isEmpty) {
      throw const FollowBookValidationException('分组名称不能为空');
    }
    if (clean.length > kFollowGroupNameMaxLength) {
      throw const FollowBookValidationException('分组名称过长');
    }
    final key = clean.toLowerCase();
    for (final group in _groups.values) {
      if (group.id == excludingId) continue;
      if (followGroupNameKey(group.name) == key) {
        throw const FollowBookValidationException('已有同名分组');
      }
    }
    return clean;
  }

  static String _requireWorkId(String workId) {
    final id = workId.trim();
    if (id.isEmpty || id != workId) {
      throw const FollowBookValidationException('作品标识不能为空');
    }
    return id;
  }
}

int _nowMs() => DateTime.now().millisecondsSinceEpoch;

int _maxInt(int a, int b) => a >= b ? a : b;

int _nextStamp(int requested, List<int> existing) {
  var stamp = requested < 0 ? 0 : requested;
  for (final value in existing) {
    if (stamp <= value) stamp = value + 1;
  }
  return stamp;
}

Map<String, int> _sortedIntMap(Map<String, int> source) {
  final out = <String, int>{};
  for (final key in source.keys.toList()..sort()) {
    out[key] = source[key]!;
  }
  return out;
}

_Prefs _pickPrefs(_Prefs a, _Prefs b) {
  if (a.updatedAt > b.updatedAt) return a;
  if (b.updatedAt > a.updatedAt) return b;
  if (a.autoMarkWatched == b.autoMarkWatched &&
      a.autoArchiveEnded == b.autoArchiveEnded) {
    return a;
  }
  // Deterministic tie-break: true sorts after false for both flags.
  if (a.autoMarkWatched != b.autoMarkWatched) {
    return a.autoMarkWatched ? a : b;
  }
  return a.autoArchiveEnded ? a : b;
}

bool _groupWins(FollowGroup candidate, FollowGroup existing) {
  if (candidate.updatedAt != existing.updatedAt) {
    return candidate.updatedAt > existing.updatedAt;
  }
  final byName = candidate.name.compareTo(existing.name);
  if (byName != 0) return byName > 0;
  final byCreated = candidate.createdAt.compareTo(existing.createdAt);
  if (byCreated != 0) return byCreated > 0;
  return candidate.id.compareTo(existing.id) > 0;
}

FollowStatus? _pickStatus(_WorkEntry? a, _WorkEntry? b) {
  final tsA = a?.statusUpdatedAt ?? -1;
  final tsB = b?.statusUpdatedAt ?? -1;
  final statusA = a?.status;
  final statusB = b?.status;
  if (tsA > tsB) return statusA;
  if (tsB > tsA) return statusB;
  if (statusA == statusB) return statusA;
  // A clear (null) wins a timestamp tie so deletions are not resurrected.
  if (statusA == null) return null;
  if (statusB == null) return null;
  return statusA.wireName.compareTo(statusB.wireName) >= 0 ? statusA : statusB;
}

String? _pickGroupId(_WorkEntry? a, _WorkEntry? b) {
  final tsA = a?.groupUpdatedAt ?? -1;
  final tsB = b?.groupUpdatedAt ?? -1;
  final groupA = a?.groupId;
  final groupB = b?.groupId;
  if (tsA > tsB) return groupA;
  if (tsB > tsA) return groupB;
  if (groupA == groupB) return groupA;
  if (groupA == null) return null;
  if (groupB == null) return null;
  return groupA.compareTo(groupB) <= 0 ? groupA : groupB;
}

bool _eventWins(FollowUpdateEvent candidate, FollowUpdateEvent existing) {
  if (candidate.detectedAt != existing.detectedAt) {
    return candidate.detectedAt < existing.detectedAt;
  }
  final candidateHasSchedule = candidate.scheduledAt != null;
  final existingHasSchedule = existing.scheduledAt != null;
  if (candidateHasSchedule != existingHasSchedule) {
    return candidateHasSchedule;
  }
  final candidateSchedule = candidate.scheduledAt ?? -1;
  final existingSchedule = existing.scheduledAt ?? -1;
  if (candidateSchedule != existingSchedule) {
    return candidateSchedule < existingSchedule;
  }
  if (candidate.estimated != existing.estimated) {
    return !candidate.estimated;
  }
  return candidate.workId.compareTo(existing.workId) < 0;
}

int _compareEvents(FollowUpdateEvent a, FollowUpdateEvent b) {
  final byTime = a.detectedAt.compareTo(b.detectedAt);
  if (byTime != 0) return byTime;
  final byWork = a.workId.compareTo(b.workId);
  if (byWork != 0) return byWork;
  return a.episodeId.compareTo(b.episodeId);
}

// ---------------------------------------------------------------------------
// Strict JSON parsing helpers
// ---------------------------------------------------------------------------

Map<String, dynamic> _asMap(Object? value, String path) {
  if (value is! Map) {
    throw FollowBookFormatException('$path 必须是对象');
  }
  final out = <String, dynamic>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw FollowBookFormatException('$path 的键必须是字符串');
    }
    out[key] = entry.value;
  }
  return out;
}

Map<String, dynamic> _optionalMap(
  Map<String, dynamic> parent,
  String key,
  String path,
) {
  if (!parent.containsKey(key)) return const <String, dynamic>{};
  return _asMap(parent[key], path);
}

List<dynamic> _optionalList(
  Map<String, dynamic> parent,
  String key,
  String path,
) {
  if (!parent.containsKey(key)) return const <dynamic>[];
  final value = parent[key];
  if (value is! List) {
    throw FollowBookFormatException('$path 必须是数组');
  }
  return value;
}

bool _readBool(Object? value, String path) {
  if (value is bool) return value;
  throw FollowBookFormatException('$path 必须是布尔值');
}

int _readInt(Object? value, String path, {int min = 0}) {
  if (value is int && value >= min) return value;
  throw FollowBookFormatException('$path 必须是不小于 $min 的整数');
}

String _readString(Object? value, String path, {bool allowEmpty = false}) {
  if (value is String && (allowEmpty || value.trim().isNotEmpty)) {
    return value;
  }
  throw FollowBookFormatException('$path 必须是${allowEmpty ? '' : '非空'}字符串');
}

_Prefs _parsePrefs(Map<String, dynamic> root) {
  final map = _optionalMap(root, 'preferences', 'preferences');
  final autoMark = map.containsKey('autoMarkWatched')
      ? _readBool(map['autoMarkWatched'], 'preferences.autoMarkWatched')
      : true;
  final autoArchive = map.containsKey('autoArchiveEnded')
      ? _readBool(map['autoArchiveEnded'], 'preferences.autoArchiveEnded')
      : false;
  final updatedAt = map.containsKey('updatedAt')
      ? _readInt(map['updatedAt'], 'preferences.updatedAt')
      : 0;
  return _Prefs(
    autoMarkWatched: autoMark,
    autoArchiveEnded: autoArchive,
    updatedAt: updatedAt,
  );
}

Map<String, FollowGroup> _parseGroups(Map<String, dynamic> root) {
  final list = _optionalList(root, 'groups', 'groups');
  final out = <String, FollowGroup>{};
  for (var i = 0; i < list.length; i++) {
    final map = _asMap(list[i], 'groups[$i]');
    final id = _readString(map['id'], 'groups[$i].id');
    if (out.containsKey(id)) {
      throw FollowBookFormatException('分组标识重复: $id');
    }
    final rawName = _readString(map['name'], 'groups[$i].name');
    final name = normalizeFollowGroupName(rawName);
    if (name.isEmpty) {
      throw FollowBookFormatException('groups[$i].name 不能为空');
    }
    if (name.length > kFollowGroupNameMaxLength) {
      throw FollowBookFormatException('groups[$i].name 过长');
    }
    final createdAt = map.containsKey('createdAt')
        ? _readInt(map['createdAt'], 'groups[$i].createdAt')
        : 0;
    final updatedAt = map.containsKey('updatedAt')
        ? _readInt(map['updatedAt'], 'groups[$i].updatedAt')
        : createdAt;
    out[id] = FollowGroup(
      id: id,
      name: name,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
  return out;
}

Map<String, int> _parseIntMap(Map<String, dynamic> root, String key) {
  final map = _optionalMap(root, key, key);
  final out = <String, int>{};
  for (final entry in map.entries) {
    if (entry.key.trim().isEmpty) {
      throw FollowBookFormatException('$key 包含空键');
    }
    out[entry.key] = _readInt(entry.value, '$key.${entry.key}');
  }
  return out;
}

Map<String, _WorkEntry> _parseWorks(
  Map<String, dynamic> root,
  Map<String, FollowGroup> groups,
) {
  final map = _optionalMap(root, 'works', 'works');
  final out = <String, _WorkEntry>{};
  for (final entry in map.entries) {
    final workId = entry.key;
    if (workId.trim().isEmpty) {
      throw const FollowBookFormatException('works 包含空的作品标识');
    }
    final item = _asMap(entry.value, 'works.$workId');
    FollowStatus? status;
    if (item.containsKey('status') && item['status'] != null) {
      final rawStatus = _readString(item['status'], 'works.$workId.status');
      status = FollowStatus.tryParse(rawStatus);
      if (status == null) {
        throw FollowBookFormatException('works.$workId.status 未知: $rawStatus');
      }
    }
    var statusUpdatedAt = -1;
    if (item.containsKey('statusUpdatedAt')) {
      statusUpdatedAt = _readInt(
        item['statusUpdatedAt'],
        'works.$workId.statusUpdatedAt',
      );
    } else if (status != null) {
      statusUpdatedAt = 0;
    }

    String? groupId;
    if (item.containsKey('groupId') && item['groupId'] != null) {
      groupId = _readString(item['groupId'], 'works.$workId.groupId');
      if (!groups.containsKey(groupId)) {
        throw FollowBookFormatException(
          'works.$workId.groupId 引用了不存在的分组: $groupId',
        );
      }
    }
    var groupUpdatedAt = -1;
    if (item.containsKey('groupUpdatedAt')) {
      groupUpdatedAt = _readInt(
        item['groupUpdatedAt'],
        'works.$workId.groupUpdatedAt',
      );
    } else if (groupId != null) {
      groupUpdatedAt = 0;
    }

    final parsed = _WorkEntry(
      status: status,
      statusUpdatedAt: statusUpdatedAt,
      groupId: groupId,
      groupUpdatedAt: groupUpdatedAt,
    );
    if (!parsed.isEmpty) out[workId] = parsed;
  }
  return out;
}

Map<String, _Baseline> _parseBaselines(Map<String, dynamic> root) {
  final map = _optionalMap(root, 'baselines', 'baselines');
  final out = <String, _Baseline>{};
  for (final entry in map.entries) {
    final workId = entry.key;
    if (workId.trim().isEmpty) {
      throw const FollowBookFormatException('baselines 包含空的作品标识');
    }
    final raw = entry.value;
    final known = <String>{};
    var updatedAt = 0;
    if (raw is List) {
      // Legacy shape: plain list of ids.
      for (var i = 0; i < raw.length; i++) {
        known.add(_readString(raw[i], 'baselines.$workId[$i]'));
      }
    } else {
      final item = _asMap(raw, 'baselines.$workId');
      if (!item.containsKey('known')) {
        throw FollowBookFormatException('baselines.$workId.known 缺失');
      }
      final list = item['known'];
      if (list is! List) {
        throw FollowBookFormatException('baselines.$workId.known 必须是数组');
      }
      for (var i = 0; i < list.length; i++) {
        known.add(_readString(list[i], 'baselines.$workId.known[$i]'));
      }
      if (item.containsKey('updatedAt')) {
        updatedAt = _readInt(item['updatedAt'], 'baselines.$workId.updatedAt');
      }
    }
    if (known.isNotEmpty) {
      out[workId] = _Baseline(
        known: Set<String>.unmodifiable(known),
        updatedAt: updatedAt,
      );
    }
  }
  return out;
}

List<FollowUpdateEvent> _parseEvents(Map<String, dynamic> root) {
  final list = _optionalList(root, 'updateEvents', 'updateEvents');
  final byKey = <String, FollowUpdateEvent>{};
  for (var i = 0; i < list.length; i++) {
    final map = _asMap(list[i], 'updateEvents[$i]');
    final workId = _readString(map['workId'], 'updateEvents[$i].workId');
    final episodeId = _readString(
      map['episodeId'],
      'updateEvents[$i].episodeId',
    );
    if (!map.containsKey('detectedAt')) {
      throw FollowBookFormatException('updateEvents[$i].detectedAt 缺失');
    }
    final detectedAt = _readInt(
      map['detectedAt'],
      'updateEvents[$i].detectedAt',
    );
    int? scheduledAt;
    if (map.containsKey('scheduledAt') && map['scheduledAt'] != null) {
      scheduledAt = _readInt(
        map['scheduledAt'],
        'updateEvents[$i].scheduledAt',
      );
    }
    final estimated = map.containsKey('estimated')
        ? _readBool(map['estimated'], 'updateEvents[$i].estimated')
        : false;
    final event = FollowUpdateEvent(
      workId: workId,
      episodeId: episodeId,
      detectedAt: detectedAt,
      scheduledAt: scheduledAt,
      estimated: estimated,
    );
    if (byKey.containsKey(event.key)) {
      throw FollowBookFormatException('updateEvents 存在重复事件: ${event.key}');
    }
    byKey[event.key] = event;
  }
  final events = byKey.values.toList()..sort(_compareEvents);
  return List<FollowUpdateEvent>.unmodifiable(events);
}
