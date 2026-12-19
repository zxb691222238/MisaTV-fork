// 01C-3 默认成员与主/子窗口隔离运行时。
//
// 边界：
// - 默认成员（ViewerId.defaultMember）沿用旧偏好键，旧个人数据天然归默认
//   成员；其它成员使用 `kniephos.viewer.<memberId>.*` 独立键，不复制默认数据；
// - 启动时幂等显式创建默认成员；已有活动成员时不因启动切换成员；
// - 跨引擎安全：主窗口只写状态键；子窗口只追加独立待确认队列条目键
//   （`queue.v2.<eventId>`），主窗口应用并持久化后才写确认账本、
//   再删除对应队列条目；个人数据写入同样按条目独立键入队；
// - 确认（ack）仅在主窗口应用并持久化之后记录；重复/乱序/撤权/清空/删除
//   再次校验；确认账本有界；
// - 恢复失败时不静默采用空数据：状态损坏时拒绝落盘/确认并报告错误；
// - 临时/无痕会话不写入任何持久化输出。
import 'dart:async';
import 'dart:convert';

import '../../models/user_data.dart';
import '../../models/viewer_identity.dart';
import '../local_store.dart';
import 'history_progress_applier.dart';
import 'legacy_sync_guard.dart';
import 'progress_merge.dart';
import 'progress_service.dart';

const String kViewerMembersKey = 'kniephos.viewer.members.v1';
const String kViewerRuntimeKey = 'kniephos.viewer.runtime.v1';
const String kRuntimeMetaKey = 'kniephos.viewer.meta.v1';

/// 跨引擎拆分后的权威持久化键（v1 runtime 仅作兼容镜像/迁移读取）。
const String kViewerStateKey = 'kniephos.viewer.state.v2';
const String kViewerQueuePrefix = 'kniephos.viewer.queue.v2.';
const String kViewerPersonalPrefix = 'kniephos.viewer.personal.v2.';
const String kViewerAckKey = 'kniephos.viewer.acks.v2';

const int _maxAckLedger = 256;
const int _maxProgressTargets = 200;

/// 成员运行时持久化键值接口（应用使用 SharedPreferences 元数据键；
/// 独立进程/真实文件测试使用文件实现，避免 Web 预览直接依赖 dart:io）。
abstract class ViewerDurableKv {
  String? read(String key);
  Future<bool> write(String key, String value);
  Future<void> reload();

  List<String> keys() => const [];

  Future<bool> delete(String key) async => false;
}

class StoreViewerKv implements ViewerDurableKv {
  StoreViewerKv(this.store);
  final LocalStore store;

  @override
  String? read(String key) => store.readRawMeta(key);

  @override
  Future<bool> write(String key, String value) =>
      store.writeRawMeta(key, value);

  @override
  Future<void> reload() => store.reload();

  @override
  List<String> keys() => store.rawMetaKeys();

  @override
  Future<bool> delete(String key) => store.removeRawMeta(key);
}

class _MemoryViewerKv implements ViewerDurableKv {
  final Map<String, String> _values = {};
  bool failWrites = false;

  @override
  String? read(String key) => _values[key];

  @override
  Future<bool> write(String key, String value) async {
    if (failWrites) return false;
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> delete(String key) async {
    if (failWrites) return false;
    _values.remove(key);
    return true;
  }

  @override
  List<String> keys() => _values.keys.toList();

  @override
  Future<void> reload() async {}
}

class ViewerMemberRecord {
  const ViewerMemberRecord({
    required this.id,
    required this.displayName,
    this.kind = ViewerKind.standard,
    this.createdAtMs = 0,
    this.avatarAssetKey = 'avatar_builtin_default',
    this.maxRating = 18,
    this.allowDownloads = true,
    this.allowSearch = true,
  });

  final ViewerId id;
  final String displayName;
  final ViewerKind kind;
  final int createdAtMs;
  final String avatarAssetKey;
  final int maxRating;
  final bool allowDownloads;
  final bool allowSearch;

  bool get isDefault => id.isDefaultMember;

  ViewerProfile toProfile() => ViewerProfile(
    id: id,
    displayName: displayName,
    kind: kind,
    createdAtMs: createdAtMs,
    avatarAssetKey: avatarAssetKey,
    memberRestriction: ParentalRestriction(
      maxRating: maxRating,
      allowDownloads: allowDownloads,
      allowSearch: allowSearch,
    ),
  );

  Map<String, dynamic> toJson() => {
    'id': id.value,
    'displayName': displayName,
    'kind': kind.name,
    'createdAtMs': createdAtMs,
    'avatarAssetKey': avatarAssetKey,
    'maxRating': maxRating,
    'allowDownloads': allowDownloads,
    'allowSearch': allowSearch,
  };

  static ViewerMemberRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    if (id is! String || id.trim().isEmpty) return null;
    final kind = map['kind'] == ViewerKind.child.name
        ? ViewerKind.child
        : ViewerKind.standard;
    return ViewerMemberRecord(
      id: ViewerId(id),
      displayName: (map['displayName'] ?? '成员').toString(),
      kind: kind,
      createdAtMs: (map['createdAtMs'] as num?)?.toInt() ?? 0,
      avatarAssetKey: (map['avatarAssetKey'] ?? 'avatar_builtin_default')
          .toString(),
      maxRating: (map['maxRating'] as num?)?.toInt() ?? 18,
      allowDownloads: map['allowDownloads'] as bool? ?? true,
      allowSearch: map['allowSearch'] as bool? ?? true,
    );
  }
}

class PendingPersonalWrite {
  const PendingPersonalWrite({
    required this.id,
    required this.key,
    required this.value,
  });

  final String id;
  final String key;
  final String? value;

  Map<String, dynamic> toJson() => {
    'id': id,
    'key': key,
    if (value != null) 'value': value,
  };

  static PendingPersonalWrite? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final key = raw['key'];
    final value = raw['value'];
    if (id is! String || id.isEmpty) return null;
    if (key is! String || key.isEmpty) return null;
    return PendingPersonalWrite(
      id: id,
      key: key,
      value: value is String ? value : null,
    );
  }
}

class PendingOutcome {
  const PendingOutcome({
    required this.ran,
    required this.persisted,
    required this.accepted,
    required this.ignored,
    required this.conflicts,
    required this.quarantined,
    required this.personalApplied,
    required this.personalFailed,
    required this.pendingAfter,
    this.decisions = const [],
    this.reasons = const [],
  });

  final bool ran;
  final bool persisted;
  final int accepted;
  final int ignored;
  final int conflicts;
  final int quarantined;
  final int personalApplied;
  final int personalFailed;
  final int pendingAfter;
  final List<EventDecision> decisions;
  final List<String> reasons;
}

/// 持久化的成员运行时：成员注册表 + 01C-2 进度服务存储 + 队列/确认。
class ViewerMemberRuntime {
  ViewerMemberRuntime._(this.store, this.kv, {required this.secondaryWindow})
    : service = ViewerProgressService(
        storage: InMemoryViewerStorage(),
        auth: AuthorizationRegistry(),
      );

  final LocalStore store;
  final ViewerDurableKv kv;
  final bool secondaryWindow;
  final ViewerProgressService service;

  List<ViewerMemberRecord> members = const [];
  ViewerId activeId = ViewerId.defaultMember;

  final List<PendingPersonalWrite> personalQueue = [];
  final Set<String> ackedEventIds = <String>{};
  final Set<String> ackedPersonalIds = <String>{};
  final Map<String, HistoryTargetInfo> progressTargets = {};
  int _personalSeq = 0;
  bool _authInitialized = false;

  /// 持久化状态损坏/读取失败标记：恢复失败时不静默当空数据覆盖。
  bool loadFailed = false;
  String loadFailureReason = '';

  /// 子窗口是否观察到主窗口未确认的条目（诊断用）。
  bool hadCorruptQueueEntry = false;

  Future<void> Function()? notifyMain;
  bool _notifyScheduled = false;

  InMemoryViewerStorage get storage => service.storage;
  AuthorizationRegistry get auth => service.auth;
  ViewerId get activeViewerId => activeId;

  ViewerMemberRecord? memberById(ViewerId id) {
    for (final m in members) {
      if (m.id == id) return m;
    }
    return null;
  }

  ViewerMemberRecord get activeMember => memberById(activeId) ?? members.first;

  /// 启动：幂等创建/读取成员注册表与持久化进度状态。
  static Future<ViewerMemberRuntime> bootstrap(
    LocalStore store, {
    ViewerDurableKv? kv,
    bool secondaryWindow = false,
  }) async {
    final durable = kv ?? StoreViewerKv(store);
    final runtime = ViewerMemberRuntime._(
      store,
      durable,
      secondaryWindow: secondaryWindow,
    );
    await runtime._loadRegistry();
    await runtime._loadRuntime();
    runtime._applyStoreScope();
    if (secondaryWindow) {
      store.personalWriteSink = runtime.enqueuePersonalWrite;
    } else {
      store.personalWriteSink = null;
    }
    return runtime;
  }

  void _applyStoreScope() {
    store.viewerScope = activeId.isDefaultMember ? null : activeId.value;
  }

  Future<void> _loadRegistry() async {
    Map<String, dynamic>? map;
    final raw = kv.read(kViewerMembersKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) map = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    var dirty = false;
    final loaded = <ViewerMemberRecord>[];
    if (map != null && map['members'] is List) {
      for (final item in map['members'] as List) {
        final m = ViewerMemberRecord.tryFromJson(item);
        if (m != null && !loaded.any((e) => e.id == m.id)) loaded.add(m);
      }
    }
    if (!loaded.any((m) => m.isDefault)) {
      loaded.insert(
        0,
        const ViewerMemberRecord(
          id: ViewerId.defaultMember,
          displayName: '默认成员',
          createdAtMs: 0,
        ),
      );
      dirty = true;
    }
    // 默认成员恒排在首位，便于界面与稳定性。
    loaded.sort((a, b) {
      if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
      return a.createdAtMs.compareTo(b.createdAtMs);
    });
    final rawActive = map?['activeId'];
    final wanted = rawActive is String ? ViewerId(rawActive) : null;
    final validActive = wanted != null && loaded.any((m) => m.id == wanted)
        ? wanted
        : ViewerId.defaultMember;
    if (wanted == null || !loaded.any((m) => m.id == wanted)) dirty = true;
    members = List.unmodifiable(loaded);
    activeId = validActive;
    if (dirty) {
      await kv.write(kViewerMembersKey, jsonEncode(_registryJson()));
    }
  }

  Map<String, dynamic> _registryJson() => {
    'version': 1,
    'activeId': activeId.value,
    'members': members.map((e) => e.toJson()).toList(),
  };

  Future<bool> _saveRegistry() =>
      kv.write(kViewerMembersKey, jsonEncode(_registryJson()));

  void _clearMemoryState() {
    final st = storage;
    st.viewers.clear();
    st.sessions.clear();
    st.childSessions.clear();
    st.pendingBindings.clear();
    st.retryAttempts.clear();
    st.pendingQueue.clear();
    st.quarantined.clear();
    st.transferDeliveries.clear();
    st.knownViewers.clear();
    personalQueue.clear();
    ackedEventIds.clear();
    ackedPersonalIds.clear();
    progressTargets.clear();
    for (final m in members) {
      if (!m.isDefault) st.knownViewers.add(m.id);
    }
    st.knownViewers.add(ViewerId.defaultMember);
  }

  Future<void> _loadRuntime() async {
    _clearMemoryState();
    loadFailed = false;
    loadFailureReason = '';
    hadCorruptQueueEntry = false;

    final stateRaw = kv.read(kViewerStateKey);
    final legacyRaw = kv.read(kViewerRuntimeKey);
    final stateExists = stateRaw != null && stateRaw.isNotEmpty;
    final sourceRaw = stateExists ? stateRaw : legacyRaw;
    Map<String, dynamic>? map;
    if (sourceRaw != null && sourceRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(sourceRaw);
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        } else {
          throw const FormatException('viewer state is not a map');
        }
      } catch (_) {
        // 恢复失败：保留失败标记，阻止任何覆盖写入/确认。
        loadFailed = true;
        loadFailureReason = stateExists ? 'stateCorrupt' : 'legacyStateCorrupt';
        return;
      }
    }

    final st = storage;
    if (map != null) {
      final viewers = map['viewers'];
      if (viewers is List) {
        for (final item in viewers) {
          final state = _stateFromJson(item);
          if (state != null) st.viewers[state.viewerId] = state;
        }
      }
      void loadSessions(String field, Map<String, PlaybackSession> target) {
        final list = map![field];
        if (list is List) {
          for (final item in list) {
            final s = PlaybackSession.tryFromJson(item);
            if (s != null) target[s.sessionId] = s;
          }
        }
      }

      loadSessions('sessions', st.sessions);
      loadSessions('childSessions', st.childSessions);
      loadSessions('pendingBindings', st.pendingBindings);
      final retries = map['retryAttempts'];
      if (retries is Map) {
        retries.forEach((k, v) {
          if (v is int) st.retryAttempts[k.toString()] = v;
        });
      }
      final quarantined = map['quarantined'];
      if (quarantined is List) {
        for (final item in quarantined) {
          if (item is Map) {
            st.quarantined.add(Map<String, dynamic>.from(item));
          }
        }
      }
      final known = map['knownViewers'];
      if (known is List) {
        for (final item in known) {
          if (item is String && item.isNotEmpty) {
            st.knownViewers.add(ViewerId(item));
          }
        }
      }
      _personalSeq = (map['personalSeq'] as num?)?.toInt() ?? _personalSeq;
      _authInitialized = map['hasAuth'] == true;
      if (_authInitialized) {
        auth.importState(map['auth']);
      }
      final targets = map['progressTargets'];
      if (targets is Map) {
        targets.forEach((k, v) {
          final info = HistoryTargetInfo.tryFromJson(v);
          if (info != null) progressTargets[k.toString()] = info;
        });
      }
    }

    if (stateExists) {
      // 拆分键：队列条目、确认账本、个人队列均为独立键，子/主引擎不互相覆盖。
      final keys = kv.keys();
      for (final key in keys) {
        if (!key.startsWith(kViewerQueuePrefix)) continue;
        final raw = kv.read(key);
        if (raw == null || raw.isEmpty) continue;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map) throw const FormatException('queue entry');
          final entry = Map<String, dynamic>.from(decoded);
          final eventRaw = entry['event'];
          if (eventRaw is! Map) throw const FormatException('event');
          final eventMap = Map<String, dynamic>.from(eventRaw);
          final binding = PlaybackSession.tryFromJson(entry['binding']);
          final event = PendingProgressEvent.tryFromJson(eventMap);
          if (binding == null || event == null) {
            throw const FormatException('binding/event');
          }
          st.pendingQueue.add(eventMap);
          st.pendingBindings[binding.sessionId] = binding;
          final historyKey = entry['historyKey'];
          final metaRaw = entry['meta'];
          if (historyKey is String &&
              historyKey.isNotEmpty &&
              metaRaw is Map &&
              !progressTargets.containsKey(event.target.key)) {
            final meta = <String, String>{};
            metaRaw.forEach((k, v) {
              if (v != null) meta[k.toString()] = v.toString();
            });
            progressTargets[event.target.key] = HistoryTargetInfo(
              historyKey: historyKey,
              meta: meta,
            );
          }
        } catch (_) {
          hadCorruptQueueEntry = true;
          st.quarantined.add({
            'quarantined': true,
            'reason': 'corruptQueueEntry',
            'keyRef': registerSafeId('ev', key),
          });
        }
      }
      final ackRaw = kv.read(kViewerAckKey);
      if (ackRaw != null && ackRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(ackRaw);
          if (decoded is Map) {
            final events = decoded['events'];
            if (events is List) {
              for (final item in events) {
                if (item is String && item.isNotEmpty) {
                  ackedEventIds.add(item);
                }
              }
            }
            final personal = decoded['personal'];
            if (personal is List) {
              for (final item in personal) {
                if (item is String && item.isNotEmpty) {
                  ackedPersonalIds.add(item);
                }
              }
            }
          }
        } catch (_) {
          loadFailed = true;
          loadFailureReason = 'ackCorrupt';
          return;
        }
      }
      for (final key in keys) {
        if (!key.startsWith(kViewerPersonalPrefix)) continue;
        final raw = kv.read(key);
        if (raw == null || raw.isEmpty) continue;
        try {
          final write = PendingPersonalWrite.tryFromJson(jsonDecode(raw));
          if (write == null) throw const FormatException('personal entry');
          personalQueue.add(write);
        } catch (_) {
          hadCorruptQueueEntry = true;
        }
      }
      _trimAckLedger();
    } else if (map != null) {
      // 旧版单键迁移读取：队列/确认/个人队列都还在旧 runtime JSON 里。
      final queue = map['pendingQueue'];
      if (queue is List) {
        for (final item in queue) {
          if (item is Map) {
            st.pendingQueue.add(Map<String, dynamic>.from(item));
          }
        }
      }
      final acks = map['ackedEventIds'];
      if (acks is List) {
        for (final item in acks) {
          if (item is String && item.isNotEmpty) ackedEventIds.add(item);
        }
      }
      final pac = map['ackedPersonalIds'];
      if (pac is List) {
        for (final item in pac) {
          if (item is String && item.isNotEmpty) ackedPersonalIds.add(item);
        }
      }
      final pq = map['personalQueue'];
      if (pq is List) {
        for (final item in pq) {
          final w = PendingPersonalWrite.tryFromJson(item);
          if (w != null) personalQueue.add(w);
        }
      }
      _trimAckLedger();
    }

    if (!_authInitialized) {
      // 首次升级：默认成员沿用旧权限；新成员不会被自动授权。
      auth.authorize(
        ViewerId.defaultMember,
        credentialRef: 'legacy-default-grant',
      );
      _authInitialized = true;
    }

    // 跨进程重启：队列里的会话 ID 是安全引用，绑定里是原始会话 ID；
    // 用确定性安全引用映射还原后再重放，避免新进程注册表为空时误判 unknownSession。
    final rawBySafeSession = <String, String>{};
    void mapSession(PlaybackSession s) {
      final safe = registerSafeId('ses', s.sessionId);
      if (safe != s.sessionId) rawBySafeSession[safe] = s.sessionId;
    }

    for (final s in [
      ...st.sessions.values,
      ...st.childSessions.values,
      ...st.pendingBindings.values,
    ]) {
      mapSession(s);
    }
    for (final raw in st.pendingQueue) {
      final sid = raw['sessionId'];
      if (sid is String) {
        final mapped = rawBySafeSession[sid];
        if (mapped != null) raw['sessionId'] = mapped;
      }
    }
  }

  void _trimAckLedger() {
    while (ackedEventIds.length > _maxAckLedger) {
      ackedEventIds.remove(ackedEventIds.first);
    }
    while (ackedPersonalIds.length > _maxAckLedger) {
      ackedPersonalIds.remove(ackedPersonalIds.first);
    }
  }

  Map<String, dynamic> _stateToJson(ViewerProgressState s) => {
    'viewerId': s.viewerId.value,
    'clearEpoch': s.clearEpoch,
    if (s.lastClearedAtMs != null) 'lastClearedAtMs': s.lastClearedAtMs,
    'records': s.records.values.map((e) => e.toJson()).toList(),
    'tombstones': s.tombstones.values.map((e) => e.toJson()).toList(),
    'writerSessions': s.writerSessions,
    'sessionLastSeq': s.sessionLastSeq,
    'appliedEventIds': s.appliedEventIds.toList(),
  };

  ViewerProgressState? _stateFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final viewer = map['viewerId'];
    if (viewer is! String || viewer.isEmpty) return null;
    final records = <String, ProgressRecord>{};
    final rawRecords = map['records'];
    if (rawRecords is List) {
      for (final item in rawRecords) {
        final r = ProgressRecord.tryFromJson(item);
        if (r != null) records[r.target.key] = r;
      }
    }
    final tombstones = <String, RecordTombstone>{};
    final rawTomb = map['tombstones'];
    if (rawTomb is List) {
      for (final item in rawTomb) {
        final t = RecordTombstone.tryFromJson(item);
        if (t != null) tombstones[t.targetKey] = t;
      }
    }
    final writers = <String, String>{};
    final rawWriters = map['writerSessions'];
    if (rawWriters is Map) {
      rawWriters.forEach((k, v) => writers[k.toString()] = v.toString());
    }
    final seqs = <String, int>{};
    final rawSeqs = map['sessionLastSeq'];
    if (rawSeqs is Map) {
      rawSeqs.forEach((k, v) {
        if (v is int) seqs[k.toString()] = v;
      });
    }
    final applied = <String>{};
    final rawApplied = map['appliedEventIds'];
    if (rawApplied is List) {
      for (final item in rawApplied) {
        if (item is String) applied.add(item);
      }
    }
    return ViewerProgressState(
      viewerId: ViewerId(viewer),
      clearEpoch: (map['clearEpoch'] as num?)?.toInt() ?? 0,
      lastClearedAtMs: (map['lastClearedAtMs'] as num?)?.toInt(),
      records: records,
      tombstones: tombstones,
      writerSessions: writers,
      sessionLastSeq: seqs,
      appliedEventIds: applied,
    );
  }

  Map<String, dynamic> _stateJson() {
    final st = storage;
    return {
      'version': 2,
      'viewers': st.viewers.values.map(_stateToJson).toList(),
      'sessions': st.sessions.values.map((e) => e.toJson()).toList(),
      'childSessions': st.childSessions.values.map((e) => e.toJson()).toList(),
      'pendingBindings': st.pendingBindings.values
          .map((e) => e.toJson())
          .toList(),
      'retryAttempts': st.retryAttempts,
      'quarantined': st.quarantined,
      'knownViewers': st.knownViewers.map((e) => e.value).toList(),
      'progressTargets': progressTargets.map((k, v) => MapEntry(k, v.toJson())),
      'personalSeq': _personalSeq,
      'hasAuth': _authInitialized,
      'auth': auth.exportState(),
    };
  }

  /// 旧版兼容镜像（非权威；仅供旧测试/迁移读取 pendingQueue/确认列表）。
  Map<String, dynamic> _runtimeJson() {
    final st = storage;
    return {
      ..._stateJson(),
      'version': 1,
      'pendingQueue': st.pendingQueue,
      'ackedEventIds': ackedEventIds.toList(),
      'ackedPersonalIds': ackedPersonalIds.toList(),
      'personalQueue': personalQueue.map((e) => e.toJson()).toList(),
    };
  }

  Future<bool> _writeAcks() {
    final payload = jsonEncode({
      'events': ackedEventIds.toList(),
      'personal': ackedPersonalIds.toList(),
    });
    return kv.write(kViewerAckKey, payload);
  }

  Future<void> _writeLegacyMirror() async {
    try {
      await kv.write(kViewerRuntimeKey, jsonEncode(_runtimeJson()));
    } catch (_) {}
  }

  String _queueEntryKey(String idempotencyId) =>
      '$kViewerQueuePrefix${registerSafeId('ev', idempotencyId)}';

  String _personalEntryKey(String id) => '$kViewerPersonalPrefix$id';

  String? _queueEntryJson(
    Map<String, dynamic> eventRaw,
    PlaybackSession? binding, {
    String? historyKey,
    Map<String, String>? meta,
  }) {
    final sid = eventRaw['sessionId'];
    final resolvedSid = sid is String ? resolveSafeId(sid) : '';
    final b = binding ?? storage.pendingBindings[resolvedSid];
    if (b == null) return null;
    return jsonEncode({
      'event': eventRaw,
      'binding': b.toJson(),
      if (historyKey != null && historyKey.isNotEmpty) 'historyKey': historyKey,
      if (meta != null && meta.isNotEmpty) 'meta': meta,
    });
  }

  Future<bool> persist() async {
    if (loadFailed) return false;
    final ok = await kv.write(kViewerStateKey, jsonEncode(_stateJson()));
    if (!ok) return false;
    // 迁移/补写：内存里存在的待确认队列项必须有独立持久化条目。
    for (final raw in storage.pendingQueue) {
      final id = raw['idempotencyId'];
      if (id is! String || id.isEmpty) continue;
      final key = '$kViewerQueuePrefix$id';
      if (kv.read(key) != null) continue;
      final json = _queueEntryJson(raw, null);
      if (json == null) continue;
      final written = await kv.write(key, json);
      if (!written) return false;
    }
    final acksOk = await _writeAcks();
    await _writeLegacyMirror();
    return acksOk;
  }

  Future<void> reloadRuntime() async {
    await kv.reload();
    await _loadRuntime();
    if (secondaryWindow) {
      // 已确认并落盘的键回到磁盘合并值；仍排队的键保留本窗口乐观读写。
      store.syncPersonalOverlay({for (final w in personalQueue) w.key});
    }
  }

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final previous = _chain;
    final completer = Completer<T>();
    _chain = previous.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  Future<void> _chain = Future<void>.value();

  // ---- 成员管理 ----

  Future<ViewerMemberRecord?> createMember({
    required String id,
    required String displayName,
    ViewerKind kind = ViewerKind.standard,
    String avatarAssetKey = 'avatar_builtin_default',
    int maxRating = 18,
    bool allowDownloads = true,
    bool allowSearch = true,
  }) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed == ViewerId.defaultMember.value) return null;
    if (members.any((m) => m.id.value == trimmed)) return null;
    final member = ViewerMemberRecord(
      id: ViewerId(trimmed),
      displayName: displayName.trim().isEmpty ? '新成员' : displayName.trim(),
      kind: kind,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      avatarAssetKey: avatarAssetKey,
      maxRating: maxRating.clamp(0, 18),
      allowDownloads: allowDownloads,
      allowSearch: allowSearch,
    );
    final before = members;
    members = List.unmodifiable([...members, member]);
    if (!await _saveRegistry()) {
      // 登记表写入失败：回滚内存，避免出现重启后消失的“幽灵成员”。
      members = before;
      return null;
    }
    await reloadRuntime();
    storage.knownViewers.add(member.id);
    await persist();
    // 新成员不自动授权。
    return member;
  }

  /// 更新成员资料（保留稳定 id、默认标记与创建时间）。
  Future<bool> updateMember(ViewerMemberRecord updated) async {
    final index = members.indexWhere((m) => m.id == updated.id);
    if (index < 0) return false;
    final before = members;
    final merged = ViewerMemberRecord(
      id: members[index].id,
      displayName: updated.displayName.trim().isEmpty
          ? members[index].displayName
          : updated.displayName.trim(),
      kind: updated.kind,
      createdAtMs: members[index].createdAtMs,
      avatarAssetKey: updated.avatarAssetKey,
      maxRating: updated.maxRating.clamp(0, 18),
      allowDownloads: updated.allowDownloads,
      allowSearch: updated.allowSearch,
    );
    final next = List<ViewerMemberRecord>.of(members)..[index] = merged;
    members = List.unmodifiable(next);
    if (!await _saveRegistry()) {
      members = before;
      return false;
    }
    await reloadRuntime();
    return true;
  }

  Future<bool> switchActiveMember(ViewerId id) async {
    if (!members.any((m) => m.id == id)) return false;
    final previous = activeId;
    activeId = id;
    final ok = await _saveRegistry();
    if (ok) {
      _applyStoreScope();
    } else {
      // 保存失败：活动成员与存储作用域必须与界面/重启结果一致。
      activeId = previous;
    }
    return ok;
  }

  Future<bool> authorizeMember(
    ViewerId id, {
    String credentialRef = 'manual',
  }) async {
    await reloadRuntime();
    auth.authorize(id, credentialRef: credentialRef);
    return persist();
  }

  Future<bool> revokeMember(ViewerId id) async {
    await reloadRuntime();
    auth.revoke(id);
    return persist();
  }

  // ---- 目标映射（主窗口登记，供历史增量更新使用） ----

  /// 主窗口登记目标 → 历史条目/脱敏元数据映射（不含地址/请求头）。
  Future<bool> registerProgressTarget({
    required MediaTarget target,
    required String historyKey,
    Map<String, String> meta = const {},
  }) => _runSerialized<bool>(() async {
    await reloadRuntime();
    if (loadFailed) return false;
    progressTargets[target.key] = HistoryTargetInfo(
      historyKey: historyKey,
      meta: Map<String, String>.from(meta),
      registeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    while (progressTargets.length > _maxProgressTargets) {
      String? oldestKey;
      var oldestAt = 1 << 62;
      progressTargets.forEach((k, v) {
        if (v.registeredAtMs < oldestAt) {
          oldestAt = v.registeredAtMs;
          oldestKey = k;
        }
      });
      if (oldestKey == null) break;
      progressTargets.remove(oldestKey);
    }
    final ok = await persist();
    return ok;
  });

  // ---- 主窗口串行写入 ----

  /// 主窗口打开会话并登记历史目标映射（返回 null 表示持久化失败）。
  Future<PlaybackSession?> prepareMainSession({
    required String sessionId,
    required ViewerId viewerId,
    required MediaTarget target,
    required String historyKey,
    Map<String, String> meta = const {},
    SessionMode mode = SessionMode.normal,
    bool explicitReplay = true,
    String authorizationRef = 'ui',
  }) => _runSerialized<PlaybackSession?>(() async {
    await reloadRuntime();
    if (loadFailed) return null;
    final session = service.openSession(
      sessionId: sessionId,
      viewerId: viewerId,
      target: target,
      mode: mode,
      explicitReplay: explicitReplay,
      authorizationRef: authorizationRef,
    );
    if (session.isEphemeral) return session;
    progressTargets[target.key] = HistoryTargetInfo(
      historyKey: historyKey,
      meta: Map<String, String>.from(meta),
      registeredAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    while (progressTargets.length > _maxProgressTargets) {
      String? oldestKey;
      var oldestAt = 1 << 62;
      progressTargets.forEach((k, v) {
        if (v.registeredAtMs < oldestAt) {
          oldestAt = v.registeredAtMs;
          oldestKey = k;
        }
      });
      if (oldestKey == null) break;
      progressTargets.remove(oldestKey);
    }
    final ok = await persist();
    if (!ok) return null;
    return session;
  });

  Future<EventDecision> submitMainEvent(
    PlaybackSession session,
    PendingProgressEvent event, {
    HistoryItem? fullItem,
  }) => _runSerialized<EventDecision>(() async {
    await reloadRuntime();
    if (loadFailed) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.invalidPayload,
        message: 'stateLoadFailed',
      );
    }
    final decision = service.submitEvent(session, event);
    if (decision.accepted) {
      final targetInfo = progressTargets[event.target.key];
      final updatedAtMs = event.sentAtMs > 0
          ? event.sentAtMs
          : DateTime.now().millisecondsSinceEpoch;
      final okHistory = await applyProgressToHistory(
        store: store,
        viewerId: session.viewerId,
        targetKey: event.target.key,
        positionMs: event.positionMs,
        durationMs: event.durationMs,
        updatedAtMs: updatedAtMs,
        eventId: event.idempotencyId,
        target: targetInfo,
        fullItem: fullItem,
      );
      if (!okHistory) {
        return EventDecision(
          idempotencyId: event.idempotencyId,
          sessionId: event.sessionId,
          outcome: ProgressOutcome.conflict,
          reason: MergeReason.invalidPayload,
          message: 'historyPersistFailed',
        );
      }
    }
    final persisted = await persist();
    if (!persisted) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.unknownSession,
        message: 'mainPersistFailed',
      );
    }
    return decision;
  });

  /// 主窗口真实播放入口保存进度：统一校验 + 目标增量写入历史。
  Future<EventDecision> submitMainProgress({
    required PlaybackSession session,
    required int seq,
    required int positionMs,
    required int durationMs,
    HistoryItem? fullItem,
  }) {
    final event = PendingProgressEvent(
      idempotencyId: 'm-${session.sessionId}-$seq',
      sessionId: session.sessionId,
      viewerId: session.viewerId,
      target: session.target,
      clearEpoch: session.clearEpoch,
      recordGeneration: session.recordGeneration,
      seq: seq,
      positionMs: positionMs,
      durationMs: durationMs,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    return submitMainEvent(session, event, fullItem: fullItem);
  }

  Future<bool> deleteMainRecord({
    required ViewerId viewerId,
    required MediaTarget target,
    required ViewerId actor,
    int? atMs,
  }) => _runSerialized<bool>(() async {
    await reloadRuntime();
    if (loadFailed) return false;
    final result = service.deleteRecord(
      viewerId: viewerId,
      target: target,
      actor: actor,
      atMs: atMs,
    );
    if (!result.ok) return false;
    return persist();
  });

  Future<bool> clearMainRecords({
    required ViewerId viewerId,
    required ViewerId actor,
    int? atMs,
  }) => _runSerialized<bool>(() async {
    await reloadRuntime();
    if (loadFailed) return false;
    final result = service.clearRecords(
      viewerId: viewerId,
      actor: actor,
      atMs: atMs,
    );
    if (!result.ok) return false;
    return persist();
  });

  Future<PlaybackSession> openMainSession({
    required String sessionId,
    required ViewerId viewerId,
    required MediaTarget target,
    SessionMode mode = SessionMode.normal,
    bool explicitReplay = false,
    String authorizationRef = '',
  }) => _runSerialized<PlaybackSession>(() async {
    await reloadRuntime();
    final session = service.openSession(
      sessionId: sessionId,
      viewerId: viewerId,
      target: target,
      mode: mode,
      explicitReplay: explicitReplay,
      authorizationRef: authorizationRef,
    );
    await persist();
    return session;
  });

  Future<PlaybackSession> closeMainSession(String sessionId) =>
      _runSerialized<PlaybackSession>(() async {
        await reloadRuntime();
        final s =
            storage.sessions[sessionId] ?? storage.childSessions[sessionId];
        if (s != null) service.closeSession(s);
        await persist();
        return s ??
            const PlaybackSession(
              sessionId: '',
              viewerId: ViewerId.defaultMember,
              target: MediaTarget(
                source: SourceRef(siteKey: '', vodId: ''),
                episode: EpisodeIdentity.movie(),
              ),
              clearEpoch: 0,
              recordGeneration: 0,
              grantEpoch: 0,
            );
      });

  // ---- 子窗口：独立待处理队列，不写正式成员状态 ----

  /// 子窗口取得打开时绑定的会话（优先主窗口已登记的会话，避免启动时
  /// 活动成员已切换导致归属漂移）。
  Future<PlaybackSession> childSessionFor({
    required String sessionId,
    required ViewerId viewerId,
    required MediaTarget target,
    SessionMode mode = SessionMode.normal,
    bool explicitReplay = false,
    String authorizationRef = '',
  }) => _runSerialized<PlaybackSession>(() async {
    await reloadRuntime();
    final existing =
        storage.sessions[sessionId] ?? storage.childSessions[sessionId];
    if (existing != null) return existing;
    final registered = service.registerChildSession(
      sessionId: sessionId,
      viewerId: viewerId,
      target: target,
      mode: mode,
      explicitReplay: explicitReplay,
      authorizationRef: authorizationRef,
    );
    if (!registered.isEphemeral) {
      storage.childSessions[registered.sessionId] = registered;
    }
    return registered;
  });

  Future<EventDecision> enqueueChildEvent(
    PlaybackSession session,
    PendingProgressEvent event, {
    bool notify = true,
    String? historyKey,
    Map<String, String>? meta,
  }) => _runSerialized<EventDecision>(() async {
    await reloadRuntime();
    if (loadFailed) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.invalidPayload,
        message: 'stateLoadFailed',
      );
    }
    if (!storage.childSessions.containsKey(session.sessionId) &&
        !storage.sessions.containsKey(session.sessionId)) {
      final registered = service.registerChildSession(
        sessionId: session.sessionId,
        viewerId: session.viewerId,
        target: session.target,
        mode: session.mode,
        explicitReplay: session.explicitReplay,
        authorizationRef: session.authorizationRef,
      );
      if (!registered.isEphemeral) {
        storage.childSessions[registered.sessionId] = registered;
      }
    }
    final exists = storage.pendingQueue.any((raw) {
      return raw['idempotencyId'] == registerSafeId('ev', event.idempotencyId);
    });
    if (exists) {
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.accepted,
        reason: MergeReason.accepted,
        message: 'alreadyQueued',
      );
    }
    final decision = service.enqueueChildIncrement(session, event);
    if (!decision.accepted) return decision;
    final raw = storage.pendingQueue.isEmpty ? null : storage.pendingQueue.last;
    final key = _queueEntryKey(event.idempotencyId);
    final json = raw == null
        ? null
        : _queueEntryJson(raw, session, historyKey: historyKey, meta: meta);
    if (raw == null || json == null) {
      if (raw != null) storage.pendingQueue.remove(raw);
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.invalidPayload,
        message: 'queuePersistFailed',
      );
    }
    final ok = await kv.write(key, json);
    if (!ok) {
      storage.pendingQueue.remove(raw);
      return EventDecision(
        idempotencyId: event.idempotencyId,
        sessionId: event.sessionId,
        outcome: ProgressOutcome.conflict,
        reason: MergeReason.invalidPayload,
        message: 'queuePersistFailed',
      );
    }
    await _writeLegacyMirror();
    if (notify) _scheduleNotify();
    return decision;
  });

  /// 子窗口真实播放入口保存进度：只入队目标+进度（不含地址/请求头）。
  Future<EventDecision> enqueueChildProgress({
    required PlaybackSession session,
    required int seq,
    required int positionMs,
    required int durationMs,
    bool notify = true,
    String? historyKey,
    Map<String, String>? meta,
  }) {
    final event = PendingProgressEvent(
      idempotencyId: 'c-${session.sessionId}-$seq',
      sessionId: session.sessionId,
      viewerId: session.viewerId,
      target: session.target,
      clearEpoch: session.clearEpoch,
      recordGeneration: session.recordGeneration,
      seq: seq,
      positionMs: positionMs,
      durationMs: durationMs,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    return enqueueChildEvent(
      session,
      event,
      notify: notify,
      historyKey: historyKey,
      meta: meta,
    );
  }

  Future<bool> enqueuePersonalWrite(String key, String? value) =>
      _runSerialized<bool>(() async {
        if (!store.isPersonalKey(key)) return false;
        await reloadRuntime();
        if (loadFailed) return false;
        if (!_keyScopeAllowed(key)) return false;
        final id =
            'pw-${++_personalSeq}-${DateTime.now().microsecondsSinceEpoch}';
        final write = PendingPersonalWrite(id: id, key: key, value: value);
        final ok = await kv.write(
          _personalEntryKey(id),
          jsonEncode(write.toJson()),
        );
        if (!ok) return false;
        personalQueue.add(write);
        await _writeLegacyMirror();
        _scheduleNotify();
        return true;
      });

  bool _keyScopeAllowed(String key) {
    if (!key.startsWith('kniephos.viewer.')) return true;
    final rest = key.substring('kniephos.viewer.'.length);
    final dot = rest.indexOf('.');
    if (dot <= 0) return false;
    final scope = rest.substring(0, dot);
    if (scope == 'viewer-default') return true;
    return members.any((m) => m.id.value == scope);
  }

  void _scheduleNotify() {
    final notify = notifyMain;
    if (notify == null || _notifyScheduled) return;
    _notifyScheduled = true;
    Future<void>.delayed(Duration.zero, () async {
      _notifyScheduled = false;
      try {
        await notify();
      } catch (_) {
        // 发送失败不等于已持久化：事件留在队列等待下一次触发/关闭时重试。
      }
    });
  }

  /// 子窗口查询确认：必须先刷新共享持久化，确认主窗口已应用并落盘。
  Future<bool> isEventAcked(String idempotencyId) async {
    await reloadRuntime();
    return ackedEventIds.contains(registerSafeId('ev', idempotencyId));
  }

  Future<bool> waitForEventAck(
    String idempotencyId, {
    int attempts = 5,
    Duration delay = const Duration(milliseconds: 20),
  }) async {
    for (var i = 0; i < attempts; i++) {
      if (await isEventAcked(idempotencyId)) return true;
      await Future<void>.delayed(delay);
    }
    return false;
  }

  /// 成员同步包导入（主窗口入口）：校验归属并持久化；旧无成员包或成员不匹配
  /// 的本地恢复不得改投当前非默认成员。
  Future<BundleImportOutcome> importSyncBundle({
    required ViewerSyncBundle bundle,
    required ViewerId localViewerId,
    required bool pairedExplicitly,
    ViewerPairingRegistry? pairings,
    String? localDeviceId,
    String? remoteDeviceId,
    BundleImportChannel channel = BundleImportChannel.localRestore,
  }) => _runSerialized<BundleImportOutcome>(() async {
    await reloadRuntime();
    if (loadFailed) {
      return BundleImportOutcome(
        applied: false,
        appliedRecords: 0,
        rejectedRecords: bundle.records.length,
        reasons: const [MergeReason.invalidPayload],
        pendingUnknown: false,
        state: service.stateOf(localViewerId),
      );
    }
    if (channel == BundleImportChannel.localRestore &&
        bundle.viewerId != localViewerId) {
      // 旧包（常见为 viewer-default）不得因为当前活动成员是 B 就落进 B。
      return BundleImportOutcome(
        applied: false,
        appliedRecords: 0,
        rejectedRecords: bundle.records.length,
        reasons: const [MergeReason.wrongViewer],
        pendingUnknown: false,
        state: service.stateOf(localViewerId),
      );
    }
    final out = service.importBundle(
      bundle: bundle,
      localViewerId: localViewerId,
      pairedExplicitly: pairedExplicitly,
      pairings: pairings,
      localDeviceId: localDeviceId,
      remoteDeviceId: remoteDeviceId,
      channel: channel,
    );
    if (out.applied) {
      await persist();
    } else if (out.pendingUnknown) {
      await persist();
    }
    return out;
  });

  /// 主窗口：处理子窗口待处理事件与个人数据写入；串行、幂等、确认后才清除。
  Future<PendingOutcome> processPending({
    bool mainAvailable = true,
    bool applyPersonal = true,
  }) => _runSerialized<PendingOutcome>(() async {
    await reloadRuntime();
    if (loadFailed) {
      return PendingOutcome(
        ran: false,
        persisted: false,
        accepted: 0,
        ignored: 0,
        conflicts: 0,
        quarantined: storage.quarantined.length,
        personalApplied: 0,
        personalFailed: personalQueue.length,
        pendingAfter: storage.pendingQueue.length + personalQueue.length,
        reasons: ['stateLoadFailed', loadFailureReason],
      );
    }
    if (!mainAvailable) {
      return PendingOutcome(
        ran: false,
        persisted: false,
        accepted: 0,
        ignored: 0,
        conflicts: 0,
        quarantined: storage.quarantined.length,
        personalApplied: 0,
        personalFailed: personalQueue.length,
        pendingAfter: storage.pendingQueue.length + personalQueue.length,
        reasons: const ['mainUnavailable'],
      );
    }
    // 重放前固定每条待处理事件的会话绑定与附带的脱敏历史映射。
    final parsedBefore = <String, PendingProgressEvent>{};
    final bindingBefore = <String, PlaybackSession>{};
    final entryExtras = <String, Map<String, dynamic>>{};
    for (final raw in storage.pendingQueue) {
      final ev = PendingProgressEvent.tryFromJson(raw);
      if (ev == null) continue;
      parsedBefore[ev.idempotencyId] = ev;
      final bound =
          storage.sessions[ev.sessionId] ??
          storage.childSessions[ev.sessionId] ??
          storage.pendingBindings[ev.sessionId];
      if (bound != null) bindingBefore[ev.idempotencyId] = bound;
      final entryRaw = kv.read(_queueEntryKey(ev.idempotencyId));
      if (entryRaw != null && entryRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(entryRaw);
          if (decoded is Map) {
            entryExtras[ev.idempotencyId] = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }
    }
    final personalBefore = List<PendingPersonalWrite>.of(personalQueue);
    final summary = service.replayPendingQueue(
      mainWindowAvailable: true,
      acknowledge: false,
    );
    // 主窗口先把已应用进度按目标增量写入真实历史；写入失败不确认。
    var historyFailed = false;
    for (final d in summary.decisions) {
      final applied =
          d.outcome == ProgressOutcome.accepted ||
          (d.outcome == ProgressOutcome.ignored &&
              d.reason == MergeReason.duplicateIgnored);
      if (!applied) continue;
      final ev = parsedBefore[d.idempotencyId];
      final bound = bindingBefore[d.idempotencyId];
      if (ev == null || bound == null) continue;
      var info = progressTargets[ev.target.key];
      if (info == null) {
        final extra = entryExtras[d.idempotencyId];
        final historyKey = extra?['historyKey'];
        final metaRaw = extra?['meta'];
        if (historyKey is String && historyKey.isNotEmpty) {
          final meta = <String, String>{};
          if (metaRaw is Map) {
            metaRaw.forEach((k, v) {
              if (v != null) meta[k.toString()] = v.toString();
            });
          }
          info = HistoryTargetInfo(historyKey: historyKey, meta: meta);
        }
      }
      final updatedAtMs = ev.sentAtMs > 0
          ? ev.sentAtMs
          : DateTime.now().millisecondsSinceEpoch;
      final ok = await applyProgressToHistory(
        store: store,
        viewerId: bound.viewerId,
        targetKey: ev.target.key,
        positionMs: ev.positionMs,
        durationMs: ev.durationMs,
        updatedAtMs: updatedAtMs,
        eventId: ev.idempotencyId,
        target: info,
      );
      if (!ok) {
        historyFailed = true;
        break;
      }
    }
    if (historyFailed) {
      await reloadRuntime();
      return PendingOutcome(
        ran: true,
        persisted: false,
        accepted: 0,
        ignored: 0,
        conflicts: summary.conflicts,
        quarantined: summary.quarantined,
        personalApplied: 0,
        personalFailed: personalBefore.length,
        pendingAfter: storage.pendingQueue.length + personalQueue.length,
        decisions: summary.decisions,
        reasons: const ['historyApplyFailed'],
      );
    }
    final appliedIds = <String>{};
    for (final d in summary.decisions) {
      if (d.outcome == ProgressOutcome.conflict) continue;
      if (d.idempotencyId.isNotEmpty) {
        appliedIds.add(registerSafeId('ev', d.idempotencyId));
      }
    }
    final retryKeep = <String>{};
    for (final d in summary.decisions) {
      if (d.outcome == ProgressOutcome.conflict) {
        retryKeep.add(registerSafeId('ev', d.idempotencyId));
      }
    }
    // 已应用/忽略/隔离的条目视为终态：从内存和独立队列键中清除并记录确认。
    final terminalEvents = <String>{};
    storage.pendingQueue.removeWhere((raw) {
      final id = raw['idempotencyId'];
      if (id is! String) return true;
      if (retryKeep.contains(id)) return false;
      if (appliedIds.contains(id) || !retryKeep.contains(id)) {
        terminalEvents.add(id);
        for (final d in summary.decisions) {
          if (registerSafeId('ev', d.idempotencyId) == id &&
              d.outcome != ProgressOutcome.conflict) {
            ackedEventIds.add(registerSafeId('ev', d.idempotencyId));
          }
        }
        return true;
      }
      return false;
    });
    // 隔离的格式错误条目也记录对应条目键删除（若存在）。
    for (final d in summary.decisions) {
      if (d.idempotencyId.isNotEmpty && d.outcome != ProgressOutcome.conflict) {
        terminalEvents.add(registerSafeId('ev', d.idempotencyId));
      }
    }
    _trimAckLedger();
    final pendingSessions = <String>{
      for (final raw in storage.pendingQueue)
        if (raw['sessionId'] is String)
          resolveSafeId(raw['sessionId'] as String),
    };
    storage.pendingBindings.removeWhere(
      (sessionId, _) => !pendingSessions.contains(sessionId),
    );

    final failedPersonal = <PendingPersonalWrite>[];
    final appliedPersonal = <PendingPersonalWrite>[];
    if (applyPersonal) {
      for (final write in personalBefore) {
        final ok = await mergePersonalSnapshot(
          store: store,
          key: write.key,
          value: write.value,
        );
        if (ok) {
          appliedPersonal.add(write);
          ackedPersonalIds.add(write.id);
        } else {
          failedPersonal.add(write);
        }
      }
      _trimAckLedger();
      personalQueue
        ..clear()
        ..addAll(failedPersonal);
    }
    // 先持久化状态，再写确认账本；状态未落盘绝不确认，失败回滚内存、
    // 不删除队列、不确认。
    final statePersist = await kv.write(
      kViewerStateKey,
      jsonEncode(_stateJson()),
    );
    final ackPersist = statePersist ? await _writeAcks() : false;
    if (!statePersist || !ackPersist) {
      await reloadRuntime();
      return PendingOutcome(
        ran: true,
        persisted: false,
        accepted: 0,
        ignored: 0,
        conflicts: summary.conflicts,
        quarantined: summary.quarantined,
        personalApplied: 0,
        personalFailed: personalBefore.length,
        pendingAfter: storage.pendingQueue.length + personalQueue.length,
        decisions: summary.decisions,
        reasons: [
          if (!statePersist) 'statePersistFailed',
          if (!ackPersist) 'ackPersistFailed',
        ],
      );
    }
    // 确认落盘后再删除对应独立队列键（崩溃只会导致重复重放，幂等收敛）。
    for (final id in terminalEvents) {
      await kv.delete('$kViewerQueuePrefix$id');
    }
    if (applyPersonal) {
      for (final write in appliedPersonal) {
        await kv.delete(_personalEntryKey(write.id));
      }
    }
    await _writeLegacyMirror();
    return PendingOutcome(
      ran: true,
      persisted: true,
      accepted: summary.accepted,
      ignored: summary.ignored,
      conflicts: summary.conflicts,
      quarantined: summary.quarantined,
      personalApplied: applyPersonal ? appliedPersonal.length : 0,
      personalFailed: failedPersonal.length,
      pendingAfter:
          storage.pendingQueue.length +
          (applyPersonal ? personalQueue.length : personalBefore.length),
      decisions: summary.decisions,
      reasons: [if (failedPersonal.isNotEmpty) 'personalPersistFailed'],
    );
  });

  /// 兼容/调试：直接写入个人数据到指定成员作用域（仅主窗口调用）。
  Future<bool> applyPersonalToStore(PendingPersonalWrite write) =>
      store.writePersonalRaw(write.key, write.value);
}

/// 测试辅助：内存持久化键值（共享同一实例模拟主/子窗口同一存储）。
ViewerDurableKv memoryViewerKv() => _MemoryViewerKv();
