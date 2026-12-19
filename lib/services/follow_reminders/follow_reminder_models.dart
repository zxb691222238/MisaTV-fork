/// Data model and pure rules for MISA-04-02 (B) local follow reminders.
///
/// This module only decides *what* should be delivered and *whether* delivery
/// is allowed. The platform notification bridge, permission prompts and
/// startup recovery are owned by A; B defines the interface and ships a fake
/// bridge for tests.
library;

import 'dart:convert';

import '../follow_center/follow_catalog.dart';

/// Current OS notification permission (queried from A's bridge).
enum FollowNotificationPermission {
  granted,
  denied,
  notDetermined,
  unsupported,
}

/// How the app can currently remind the user.
enum FollowReminderHintKind {
  /// Nothing to report.
  none,

  /// Permission missing/denied: only in-app foreground hints are possible.
  permissionDenied,

  /// App is in foreground: can only show an in-app banner right now.
  foregroundOnly,

  /// Re-checked after the app was reopened: missed updates are shown in-app.
  recheckOnResume,

  /// Platform does not support real background notifications.
  backgroundUnsupported,
}

/// User-visible hint distinguishing foreground / reopen-recheck / background.
class FollowReminderHint {
  const FollowReminderHint({
    required this.kind,
    required this.message,
    this.backgroundSupported = false,
  });

  final FollowReminderHintKind kind;
  final String message;
  final bool backgroundSupported;

  static const none = FollowReminderHint(
    kind: FollowReminderHintKind.none,
    message: '',
  );
}

/// Quiet hours in local minutes of day. Supports cross-midnight ranges
/// (for example 23:00–07:00) when [startMinute] > [endMinute].
class FollowQuietHours {
  const FollowQuietHours({
    this.enabled = false,
    this.startMinute = 23 * 60,
    this.endMinute = 7 * 60,
  });

  final bool enabled;
  final int startMinute;
  final int endMinute;

  bool contains(DateTime local) {
    if (!enabled) return false;
    final minute = local.toLocal().hour * 60 + local.toLocal().minute;
    if (startMinute == endMinute) return false;
    if (startMinute < endMinute) {
      return minute >= startMinute && minute < endMinute;
    }
    // Cross-midnight: [start, 24:00) ∪ [00:00, end).
    return minute >= startMinute || minute < endMinute;
  }

  FollowQuietHours copyWith({bool? enabled, int? startMinute, int? endMinute}) {
    return FollowQuietHours(
      enabled: enabled ?? this.enabled,
      startMinute: startMinute ?? this.startMinute,
      endMinute: endMinute ?? this.endMinute,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'enabled': enabled,
    'startMinute': startMinute,
    'endMinute': endMinute,
  };

  static FollowQuietHours fromJson(Object? raw) {
    if (raw is! Map) return const FollowQuietHours();
    final start = (raw['startMinute'] as num?)?.toInt() ?? 23 * 60;
    final end = (raw['endMinute'] as num?)?.toInt() ?? 7 * 60;
    return FollowQuietHours(
      enabled: raw['enabled'] == true,
      startMinute: start.clamp(0, 24 * 60 - 1),
      endMinute: end.clamp(0, 24 * 60 - 1),
    );
  }
}

/// Per-scope (member + subscription) reminder settings.
class FollowReminderScopeSettings {
  const FollowReminderScopeSettings({
    this.enabled = false,
    this.quietHours = const FollowQuietHours(),
    this.baselineInitialized = false,
  });

  /// Local reminders are OFF by default.
  final bool enabled;
  final FollowQuietHours quietHours;

  /// True once the first enable recorded existing events as seen, so old
  /// events never flood the user.
  final bool baselineInitialized;

  FollowReminderScopeSettings copyWith({
    bool? enabled,
    FollowQuietHours? quietHours,
    bool? baselineInitialized,
  }) {
    return FollowReminderScopeSettings(
      enabled: enabled ?? this.enabled,
      quietHours: quietHours ?? this.quietHours,
      baselineInitialized: baselineInitialized ?? this.baselineInitialized,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'enabled': enabled,
    'quietHours': quietHours.toJson(),
    'baselineInitialized': baselineInitialized,
  };

  static FollowReminderScopeSettings fromJson(Object? raw) {
    if (raw is! Map) return const FollowReminderScopeSettings();
    return FollowReminderScopeSettings(
      enabled: raw['enabled'] == true,
      quietHours: FollowQuietHours.fromJson(raw['quietHours']),
      baselineInitialized: raw['baselineInitialized'] == true,
    );
  }
}

/// A manual subscription to update reminders for one work. Works without any
/// schedule can still be subscribed to (they simply deliver when a trusted
/// new episode is actually detected).
class FollowReminderSubscription {
  const FollowReminderSubscription({
    required this.scope,
    required this.workId,
    required this.subscribedAt,
    this.workTitle = '',
    this.episodeTokens = const <String>{},
  });

  final String scope;
  final String workId;
  final int subscribedAt;
  final String workTitle;

  /// Empty = every trusted new episode of the work; otherwise only these
  /// canonical tokens.
  final Set<String> episodeTokens;

  String get key => '$scope\u0000$workId';

  bool matchesToken(String token) =>
      episodeTokens.isEmpty || episodeTokens.contains(token);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'scope': scope,
    'workId': workId,
    'subscribedAt': subscribedAt,
    'workTitle': workTitle,
    'episodeTokens': episodeTokens.toList()..sort(),
  };

  static FollowReminderSubscription? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final scope = raw['scope'];
    final workId = raw['workId'];
    if (scope is! String || scope.isEmpty) return null;
    if (workId is! String || workId.isEmpty) return null;
    final tokens = raw['episodeTokens'];
    return FollowReminderSubscription(
      scope: scope,
      workId: workId,
      subscribedAt: (raw['subscribedAt'] as num?)?.toInt() ?? 0,
      workTitle: (raw['workTitle'] ?? '').toString(),
      episodeTokens: tokens is List
          ? <String>{for (final t in tokens) t.toString()}
          : const <String>{},
    );
  }
}

/// Persistent reminder state (version 1). Keyed by scope everywhere so two
/// profiles never share subscriptions or delivery records.
class FollowReminderState {
  FollowReminderState({
    Map<String, FollowReminderScopeSettings>? scopes,
    Map<String, FollowReminderSubscription>? subscriptions,
    Map<String, int>? delivered,
    Map<String, int>? knownEvents,
  }) : scopes = scopes ?? <String, FollowReminderScopeSettings>{},
       subscriptions = subscriptions ?? <String, FollowReminderSubscription>{},
       delivered = delivered ?? <String, int>{},
       knownEvents = knownEvents ?? <String, int>{};

  factory FollowReminderState.empty() => FollowReminderState();

  static const int version = 1;

  final Map<String, FollowReminderScopeSettings> scopes;
  final Map<String, FollowReminderSubscription> subscriptions;

  /// Dedupe record: reminder key -> delivered timestamp. Kept across restarts
  /// and task retries.
  final Map<String, int> delivered;

  /// Events already present when reminders were first enabled / baseline was
  /// recorded; never delivered.
  final Map<String, int> knownEvents;

  FollowReminderScopeSettings settingsFor(String scope) =>
      scopes[scope] ?? const FollowReminderScopeSettings();

  List<FollowReminderSubscription> subscriptionsFor(String scope) {
    final list = subscriptions.values.where((s) => s.scope == scope).toList()
      ..sort((a, b) {
        final byTime = a.subscribedAt.compareTo(b.subscribedAt);
        return byTime != 0 ? byTime : a.workId.compareTo(b.workId);
      });
    return list;
  }

  FollowReminderSubscription? subscriptionFor(String scope, String workId) =>
      subscriptions[subscriptionKey(scope, workId)];

  static String subscriptionKey(String scope, String workId) =>
      '$scope\u0000$workId';

  /// Dedupe key: profile/subscription scope + work + trusted episode token.
  static String reminderKey({
    required String scope,
    required String workId,
    required String episodeToken,
  }) => '$scope\u0000$workId\u0000$episodeToken';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'scopes': {
      for (final key in scopes.keys.toList()..sort())
        key: scopes[key]!.toJson(),
    },
    'subscriptions': {
      for (final key in subscriptions.keys.toList()..sort())
        key: subscriptions[key]!.toJson(),
    },
    'delivered': {
      for (final key in delivered.keys.toList()..sort()) key: delivered[key]!,
    },
    'knownEvents': {
      for (final key in knownEvents.keys.toList()..sort())
        key: knownEvents[key]!,
    },
  };

  factory FollowReminderState.fromJson(Map<String, dynamic> json) {
    final state = FollowReminderState.empty();
    final rawScopes = json['scopes'];
    if (rawScopes is Map) {
      for (final entry in rawScopes.entries) {
        state.scopes[entry.key.toString()] =
            FollowReminderScopeSettings.fromJson(entry.value);
      }
    }
    final rawSubs = json['subscriptions'];
    if (rawSubs is Map) {
      for (final entry in rawSubs.entries) {
        final sub = FollowReminderSubscription.tryFromJson(entry.value);
        if (sub != null) state.subscriptions[entry.key.toString()] = sub;
      }
    }
    _readIntMap(json['delivered'], state.delivered);
    _readIntMap(json['knownEvents'], state.knownEvents);
    return state;
  }
}

void _readIntMap(Object? raw, Map<String, int> target) {
  if (raw is! Map) return;
  for (final entry in raw.entries) {
    final value = entry.value;
    if (value is num && value >= 0) {
      target[entry.key.toString()] = value.toInt();
    }
  }
}

/// Schedule trust of a reminder item (never derived from detection time).
class FollowReminderSchedule {
  const FollowReminderSchedule({
    required this.trust,
    this.scheduledAt,
    required this.detectedAt,
  });

  final FollowScheduleTrust trust;

  /// Real air date from the source; null when no trusted schedule.
  final DateTime? scheduledAt;

  /// Local time the new episode was actually detected.
  final DateTime detectedAt;
}

/// One reminder candidate ready for delivery.
class FollowReminderItem {
  const FollowReminderItem({
    required this.key,
    required this.scope,
    required this.workId,
    required this.workTitle,
    required this.episodeToken,
    required this.episodeLabel,
    required this.schedule,
    required this.title,
    required this.body,
    required this.kidsMode,
  });

  final String key;
  final String scope;
  final String workId;
  final String workTitle;
  final String episodeToken;
  final String episodeLabel;
  final FollowReminderSchedule schedule;

  /// Notification title/body after applying kids redaction.
  final String title;
  final String body;
  final bool kidsMode;

  /// Kids UI must not expose adult work titles or counts.
  FollowReminderItem redacted() => FollowReminderItem(
    key: key,
    scope: scope,
    workId: workId,
    workTitle: '',
    episodeToken: episodeToken,
    episodeLabel: '',
    schedule: schedule,
    title: '追剧更新',
    body: '有新的剧集更新',
    kidsMode: true,
  );
}

/// Notification click parameters produced by B and consumed by A's bridge.
class FollowNotificationPayload {
  const FollowNotificationPayload({
    required this.scope,
    required this.workId,
    required this.episodeToken,
    required this.reminderKey,
    this.versionId,
  });

  final String scope;
  final String workId;
  final String episodeToken;
  final String reminderKey;
  final String? versionId;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'v': 1,
    'scope': scope,
    'workId': workId,
    'episodeToken': episodeToken,
    'reminderKey': reminderKey,
    if (versionId != null) 'versionId': versionId,
  };

  static FollowNotificationPayload? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final scope = raw['scope'];
    final workId = raw['workId'];
    final token = raw['episodeToken'];
    if (scope is! String || scope.isEmpty) return null;
    if (workId is! String || workId.isEmpty) return null;
    if (token is! String || token.isEmpty) return null;
    return FollowNotificationPayload(
      scope: scope,
      workId: workId,
      episodeToken: normalizeFollowEpisodeId(workId, token),
      reminderKey: (raw['reminderKey'] ?? '').toString(),
      versionId: raw['versionId']?.toString(),
    );
  }

  /// 解析系统通知 id：兼容旧的 JSON 载荷和新的业务键。
  ///
  /// 新 id 必须与 [FollowReminderState.reminderKey] / `cancelScope` 使用的
  /// 业务键完全一致，否则原生按字符串比较时取消不到同一条通知。
  static FollowNotificationPayload? tryFromNotificationId(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('{')) {
      try {
        return tryFromJson(jsonDecode(value));
      } catch (_) {
        return null;
      }
    }
    final parts = value.split('\u0000');
    if (parts.length < 3) return null;
    final scope = parts[0];
    final workId = parts[1];
    final token = parts.sublist(2).join('\u0000');
    if (scope.isEmpty || workId.isEmpty || token.isEmpty) return null;
    return FollowNotificationPayload(
      scope: scope,
      workId: workId,
      episodeToken: normalizeFollowEpisodeId(workId, token),
      reminderKey: value,
    );
  }
}

/// Delivery report distinguishing "event saved" from "system notification
/// actually shown". Saving an event or preparing a plan is never success.
class FollowReminderDeliveryReport {
  const FollowReminderDeliveryReport({
    required this.prepared,
    required this.delivered,
    required this.failed,
    required this.skippedQuiet,
    required this.skippedDuplicate,
    required this.hint,
    this.failureMessage = '',
  });

  final List<FollowReminderItem> prepared;
  final List<FollowReminderItem> delivered;
  final List<FollowReminderItem> failed;
  final int skippedQuiet;
  final int skippedDuplicate;
  final FollowReminderHint hint;
  final String failureMessage;

  int get deliveredCount => delivered.length;
  int get failedCount => failed.length;
  bool get allDelivered => prepared.isNotEmpty && failed.isEmpty;
}

/// Platform bridge interface implemented by A (B only provides the contract
/// and a fake for tests). It must never report success unless the system
/// notification was actually posted.
abstract class FollowNotificationBridge {
  Future<FollowNotificationPermission> permission();

  /// Whether real background delivery is supported on this platform.
  Future<bool> supportsBackground();

  /// Posts one notification; returns true only if the OS accepted it.
  Future<bool> show(FollowReminderItem item, FollowNotificationPayload payload);

  /// Cancels notifications by reminder key / notification id.
  Future<void> cancel(Iterable<String> keys);

  Future<void> cancelAll();
}
