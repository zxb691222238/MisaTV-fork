// 04C 年度观看事件持久化：按成员去重追加，重启重放不增加时长。
//
// 事件格式与 C 的 ViewingEvent 完全一致；本文件只做存储，不重算汇总。
import 'dart:convert';

import '../../models/viewer_identity.dart';
import '../local_store.dart';
import '../viewing_stats/viewing_stats.dart';

class ViewingEventStore {
  ViewingEventStore(this.store, {this.viewerId});
  final LocalStore store;

  /// 显式成员：异步任务/独立窗口开始时绑定，切档后不串写。
  final ViewerId? viewerId;

  static const int maxEvents = 20000;

  String? _readRaw() => viewerId == null
      ? store.readViewingEventsRaw()
      : store.readViewingEventsRawForViewer(viewerId!);

  Future<bool> _writeRaw(String value) => viewerId == null
      ? store.writeViewingEventsRaw(value)
      : store.writeViewingEventsRawForViewer(viewerId!, value);

  List<ViewingEvent> load() {
    final raw = _readRaw();
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final list = decoded['events'];
      if (list is! List) return const [];
      final out = <ViewingEvent>[];
      for (final item in list) {
        final event = _eventFromJson(item);
        if (event != null) out.add(event);
      }
      return List<ViewingEvent>.unmodifiable(out);
    } catch (_) {
      return const [];
    }
  }

  /// 追加并去重（按事件 id）；同一 id 只接受更新的累计快照，绝不回退。
  Future<bool> append(Iterable<ViewingEvent> events) async {
    if (events.isEmpty) return true;
    final byId = <String, ViewingEvent>{};
    for (final event in load()) {
      byId[event.id] = event;
    }
    for (final event in events) {
      if (event.id.isEmpty || event.memberId.isEmpty) continue;
      if (viewerId != null && event.memberId != viewerId!.value) continue;
      final old = byId[event.id];
      if (old == null ||
          event.endedAtMs > old.endedAtMs ||
          (event.endedAtMs == old.endedAtMs &&
              event.activeMs >= old.activeMs)) {
        byId[event.id] = event;
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => a.startedAtMs.compareTo(b.startedAtMs));
    final capped = list.length > maxEvents
        ? list.sublist(list.length - maxEvents)
        : list;
    return _writeRaw(
      jsonEncode({
        'version': 1,
        'events': [for (final event in capped) _eventToJson(event)],
      }),
    );
  }

  /// 事件白名单：不写播放地址/请求头/凭据。
  static Map<String, dynamic> _eventToJson(ViewingEvent event) => {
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

  static ViewingEvent? _eventFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final id = (map['id'] ?? '').toString();
    final memberId = (map['memberId'] ?? '').toString();
    final workId = (map['workId'] ?? '').toString();
    if (id.isEmpty || memberId.isEmpty || workId.isEmpty) return null;
    final activeMs = (map['activeMs'] as num?)?.toInt() ?? 0;
    final startedAtMs = (map['startedAtMs'] as num?)?.toInt() ?? 0;
    final endedAtMs = (map['endedAtMs'] as num?)?.toInt() ?? 0;
    if (activeMs <= 0 || startedAtMs <= 0 || endedAtMs < startedAtMs) {
      return null;
    }
    return (
      id: id,
      memberId: memberId,
      profileId: (map['profileId'] ?? '').toString(),
      workId: workId,
      episodeId: (map['episodeId'] ?? '').toString().isEmpty
          ? null
          : map['episodeId'].toString(),
      sessionId: (map['sessionId'] ?? '').toString().isEmpty
          ? null
          : map['sessionId'].toString(),
      startedAtMs: startedAtMs,
      endedAtMs: endedAtMs,
      activeMs: activeMs,
      utcOffsetMinutes: (map['utcOffsetMinutes'] as num?)?.toInt() ?? 0,
      source: (map['source'] ?? 'player').toString(),
      incognito: map['incognito'] == true,
    );
  }
}
