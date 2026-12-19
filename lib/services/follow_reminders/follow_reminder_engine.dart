/// Reminder planning, delivery and click validation for MISA-04-02 (B).
library;

import '../follow_center/follow_book.dart';
import '../follow_center/follow_catalog.dart';
import '../follow_center/follow_models.dart';
import 'follow_reminder_models.dart';

/// Result of planning (before any platform delivery).
class FollowReminderPlan {
  const FollowReminderPlan({
    required this.pending,
    required this.skippedQuiet,
    required this.skippedDuplicate,
    required this.reason,
    required this.hint,
    required this.canDeliver,
  });

  /// Items ready to hand to the bridge.
  final List<FollowReminderItem> pending;

  /// Items held because quiet hours are active.
  final int skippedQuiet;

  /// Raw events merged/skipped as already delivered or baseline.
  final int skippedDuplicate;

  /// `ok` | `disabled` | `scopeMismatch` | `noEvents` | `quietHours`.
  final String reason;
  final FollowReminderHint hint;

  /// False when permission is missing or quiet hours hold delivery.
  final bool canDeliver;

  bool get isEmpty => pending.isEmpty;
}

/// Click validation result.
class FollowReminderClickCheck {
  const FollowReminderClickCheck({
    required this.allowed,
    required this.reason,
    required this.message,
    this.payload,
  });

  final bool allowed;
  final String reason;
  final String message;
  final FollowNotificationPayload? payload;
}

/// Stateful engine around a mutable [FollowReminderState]. Pure Dart; no
/// platform calls except through [bridge].
class FollowReminderEngine {
  FollowReminderEngine({required this.state, this.bridge});

  FollowReminderState state;
  FollowNotificationBridge? bridge;

  // -------------------------------------------------------------------------
  // Settings / subscriptions
  // -------------------------------------------------------------------------

  /// Enables local reminders for [scope]. The first enable records all
  /// existing events as baseline so old events never flood the user.
  void enableScope(
    String scope, {
    required FollowBook book,
    required DateTime now,
    List<FollowWork>? works,
  }) {
    final settings = state.settingsFor(scope);
    if (!settings.baselineInitialized) {
      recordKnownEventsForScope(scope, book: book, now: now, works: works);
      state.scopes[scope] = settings.copyWith(
        enabled: true,
        baselineInitialized: true,
      );
    } else {
      state.scopes[scope] = settings.copyWith(enabled: true);
    }
  }

  void disableScope(String scope) {
    final settings = state.settingsFor(scope);
    state.scopes[scope] = settings.copyWith(enabled: false);
  }

  void setQuietHours(String scope, FollowQuietHours quietHours) {
    state.scopes[scope] = state
        .settingsFor(scope)
        .copyWith(quietHours: quietHours);
  }

  /// Records all current trusted events of [scope] as seen without delivering.
  void recordKnownEventsForScope(
    String scope, {
    required FollowBook book,
    required DateTime now,
    List<FollowWork>? works,
  }) {
    final stamp = now.millisecondsSinceEpoch;
    for (final event in book.updateEvents) {
      final token = normalizeFollowEpisodeId(event.workId, event.episodeId);
      if (token.isEmpty || !parseFollowEpisodeToken(token).trusted) continue;
      final key = FollowReminderState.reminderKey(
        scope: scope,
        workId: event.workId,
        episodeToken: token,
      );
      state.knownEvents[key] = stamp;
    }
  }

  FollowReminderSubscription subscribe(
    String scope,
    String workId, {
    String title = '',
    Set<String> episodeTokens = const <String>{},
    DateTime? now,
  }) {
    final key = FollowReminderState.subscriptionKey(scope, workId);
    final existing = state.subscriptions[key];
    final sub = FollowReminderSubscription(
      scope: scope,
      workId: workId,
      subscribedAt:
          existing?.subscribedAt ??
          (now ?? DateTime.now()).millisecondsSinceEpoch,
      workTitle: title.isNotEmpty ? title : (existing?.workTitle ?? ''),
      episodeTokens: Set<String>.unmodifiable({
        ...?existing?.episodeTokens,
        ...episodeTokens,
      }),
    );
    state.subscriptions[key] = sub;
    return sub;
  }

  bool unsubscribe(String scope, String workId) {
    final key = FollowReminderState.subscriptionKey(scope, workId);
    return state.subscriptions.remove(key) != null;
  }

  // -------------------------------------------------------------------------
  // Planning
  // -------------------------------------------------------------------------

  List<FollowReminderItem> _collectCandidates({
    required String scope,
    required FollowBook book,
    required List<FollowWork> works,
    required List<FollowCatalog>? catalogs,
    required DateTime now,
    required bool kidsMode,
    required int Function(int) onDuplicate,
  }) {
    final subscriptions = <String, FollowReminderSubscription>{
      for (final sub in state.subscriptionsFor(scope)) sub.workId: sub,
    };
    if (subscriptions.isEmpty) return const <FollowReminderItem>[];

    final catalogByWork = <String, FollowCatalog>{
      if (catalogs != null)
        for (final catalog in catalogs) catalog.workId: catalog,
    };
    final workById = <String, FollowWork>{
      for (final work in works) work.id: work,
    };

    final seen = <String>{};
    final items = <FollowReminderItem>[];
    for (final event in book.updateEvents) {
      final workId = event.workId;
      final sub = subscriptions[workId];
      if (sub == null) continue;
      final token = normalizeFollowEpisodeId(workId, event.episodeId);
      if (token.isEmpty) continue;
      final identity = parseFollowEpisodeToken(token);
      // Only trusted episodes can produce reminders; untrusted index tokens
      // are never used for identity or delivery.
      if (!identity.trusted) continue;
      if (!sub.matchesToken(token)) continue;
      final key = FollowReminderState.reminderKey(
        scope: scope,
        workId: workId,
        episodeToken: token,
      );
      if (!seen.add(key)) {
        onDuplicate(1);
        continue;
      }
      if (state.delivered.containsKey(key)) {
        onDuplicate(1);
        continue;
      }
      if (state.knownEvents.containsKey(key)) {
        onDuplicate(1);
        continue;
      }
      // When catalog data is supplied, the episode must be trusted and present
      // in the current catalog.
      final catalog = catalogByWork[workId];
      if (catalogs != null && catalog != null) {
        final episode = catalog.episodeByToken(token);
        if (episode == null || !episode.trusted) {
          onDuplicate(1);
          continue;
        }
      }
      final work = workById[workId];
      final title =
          work?.title ?? (sub.workTitle.isNotEmpty ? sub.workTitle : '');
      final catalogEpisode = catalog?.episodeByToken(token);
      final label = catalogEpisode?.label ?? _labelFromToken(identity);
      final scheduled = event.scheduledAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(event.scheduledAt!).toLocal();
      final schedule = FollowReminderSchedule(
        trust: scheduled == null
            ? FollowScheduleTrust.none
            : (event.estimated
                  ? FollowScheduleTrust.estimated
                  : FollowScheduleTrust.confirmed),
        scheduledAt: scheduled,
        detectedAt: DateTime.fromMillisecondsSinceEpoch(event.detectedAt)
            .toLocal(),
      );
      final raw = FollowReminderItem(
        key: key,
        scope: scope,
        workId: workId,
        workTitle: title,
        episodeToken: token,
        episodeLabel: label,
        schedule: schedule,
        title: title.isEmpty ? '追剧更新' : '$title 有更新',
        body: label,
        kidsMode: false,
      );
      items.add(kidsMode ? raw.redacted() : raw);
    }
    return items;
  }

  FollowReminderPlan plan({
    required String scope,
    required FollowBook book,
    required List<FollowWork> works,
    List<FollowCatalog>? catalogs,
    required DateTime now,
    required FollowNotificationPermission permission,
    required String? activeScope,
    required bool kidsMode,
    required bool supportsBackground,
  }) {
    if (activeScope != null && activeScope != scope) {
      return FollowReminderPlan(
        pending: const <FollowReminderItem>[],
        skippedQuiet: 0,
        skippedDuplicate: 0,
        reason: 'scopeMismatch',
        hint: FollowReminderHint(
          kind: FollowReminderHintKind.foregroundOnly,
          message: '已切换档案，当前档案的提醒尚未开启',
          backgroundSupported: supportsBackground,
        ),
        canDeliver: false,
      );
    }
    final settings = state.settingsFor(scope);
    if (!settings.enabled) {
      return FollowReminderPlan(
        pending: const <FollowReminderItem>[],
        skippedQuiet: 0,
        skippedDuplicate: 0,
        reason: 'disabled',
        hint: FollowReminderHint(
          kind: FollowReminderHintKind.none,
          message: '本地提醒默认关闭',
          backgroundSupported: supportsBackground,
        ),
        canDeliver: false,
      );
    }
    var duplicates = 0;
    final candidates = _collectCandidates(
      scope: scope,
      book: book,
      works: works,
      catalogs: catalogs,
      now: now,
      kidsMode: kidsMode,
      onDuplicate: (n) => duplicates += n,
    );
    if (permission != FollowNotificationPermission.granted) {
      final denied =
          permission == FollowNotificationPermission.denied ||
          permission == FollowNotificationPermission.notDetermined;
      return FollowReminderPlan(
        pending: candidates,
        skippedQuiet: 0,
        skippedDuplicate: duplicates,
        reason: candidates.isEmpty ? 'noEvents' : 'permission',
        hint: FollowReminderHint(
          kind: denied
              ? FollowReminderHintKind.permissionDenied
              : FollowReminderHintKind.backgroundUnsupported,
          message: denied
              ? '通知权限未开启：应用在前台时仅显示应用内提示；重新打开应用后会补查；真实后台通知不可用'
              : '当前平台不支持系统通知：仅显示应用内提示；重新打开应用后会补查',
          backgroundSupported: supportsBackground,
        ),
        canDeliver: false,
      );
    }
    if (candidates.isEmpty) {
      return FollowReminderPlan(
        pending: const <FollowReminderItem>[],
        skippedQuiet: 0,
        skippedDuplicate: duplicates,
        reason: 'noEvents',
        hint: supportsBackground
            ? FollowReminderHint.none
            : FollowReminderHint(
                kind: FollowReminderHintKind.backgroundUnsupported,
                message: '当前平台不支持真实后台通知，将在下次打开应用时补查',
                backgroundSupported: false,
              ),
        canDeliver: false,
      );
    }
    if (settings.quietHours.contains(now)) {
      return FollowReminderPlan(
        pending: const <FollowReminderItem>[],
        skippedQuiet: candidates.length,
        skippedDuplicate: duplicates,
        reason: 'quietHours',
        hint: FollowReminderHint(
          kind: FollowReminderHintKind.none,
          message: '静默时段内，提醒将延后到静默结束后送达',
          backgroundSupported: supportsBackground,
        ),
        canDeliver: false,
      );
    }
    return FollowReminderPlan(
      pending: List<FollowReminderItem>.unmodifiable(candidates),
      skippedQuiet: 0,
      skippedDuplicate: duplicates,
      reason: 'ok',
      hint: FollowReminderHint(
        kind: supportsBackground
            ? FollowReminderHintKind.none
            : FollowReminderHintKind.backgroundUnsupported,
        message: supportsBackground ? '' : '当前平台不支持真实后台通知，将在下次打开应用时补查',
        backgroundSupported: supportsBackground,
      ),
      canDeliver: true,
    );
  }

  // -------------------------------------------------------------------------
  // Delivery
  // -------------------------------------------------------------------------

  /// Delivers a plan through the bridge. Re-checks permission right before
  /// posting and only records delivery when the bridge reports true.
  Future<FollowReminderDeliveryReport> deliver({
    required FollowReminderPlan plan,
    required DateTime now,
    bool foreground = true,
    bool resumed = false,
    bool supportsBackground = false,
    String? activeScope,
    String? scope,
  }) async {
    final bridge = this.bridge;
    if (scope != null && activeScope != null && scope != activeScope) {
      return FollowReminderDeliveryReport(
        prepared: plan.pending,
        delivered: const <FollowReminderItem>[],
        failed: const <FollowReminderItem>[],
        skippedQuiet: plan.skippedQuiet,
        skippedDuplicate: plan.skippedDuplicate,
        hint: const FollowReminderHint(
          kind: FollowReminderHintKind.foregroundOnly,
          message: '已切换档案，已取消本次提醒投递',
        ),
        failureMessage: 'scopeChanged',
      );
    }
    if (bridge == null) {
      return FollowReminderDeliveryReport(
        prepared: plan.pending,
        delivered: const <FollowReminderItem>[],
        failed: const <FollowReminderItem>[],
        skippedQuiet: plan.skippedQuiet,
        skippedDuplicate: plan.skippedDuplicate,
        hint: FollowReminderHint(
          kind: FollowReminderHintKind.backgroundUnsupported,
          message: '通知桥未接入：仅保存了待发提醒，尚未送达系统通知',
          backgroundSupported: false,
        ),
        failureMessage: 'noBridge',
      );
    }
    if (!plan.canDeliver || plan.pending.isEmpty) {
      return FollowReminderDeliveryReport(
        prepared: plan.pending,
        delivered: const <FollowReminderItem>[],
        failed: const <FollowReminderItem>[],
        skippedQuiet: plan.skippedQuiet,
        skippedDuplicate: plan.skippedDuplicate,
        hint: plan.hint,
        failureMessage: plan.reason == 'quietHours' ? 'quietHours' : '',
      );
    }
    // Re-check current permission right before actual delivery.
    FollowNotificationPermission permission;
    try {
      permission = await bridge.permission();
    } catch (_) {
      permission = FollowNotificationPermission.unsupported;
    }
    if (permission != FollowNotificationPermission.granted) {
      return FollowReminderDeliveryReport(
        prepared: plan.pending,
        delivered: const <FollowReminderItem>[],
        failed: const <FollowReminderItem>[],
        skippedQuiet: plan.skippedQuiet,
        skippedDuplicate: plan.skippedDuplicate,
        hint: const FollowReminderHint(
          kind: FollowReminderHintKind.permissionDenied,
          message: '通知权限已关闭，未发送系统通知；仅显示应用内提示；重新打开应用后会补查',
        ),
        failureMessage: 'permissionRevoked',
      );
    }
    final delivered = <FollowReminderItem>[];
    final failed = <FollowReminderItem>[];
    var failureMessage = '';
    for (final item in plan.pending) {
      // A retry must not deliver the same key twice.
      if (state.delivered.containsKey(item.key)) continue;
      final payload = FollowNotificationPayload(
        scope: item.scope,
        workId: item.workId,
        episodeToken: item.episodeToken,
        reminderKey: item.key,
      );
      var ok = false;
      try {
        ok = await bridge.show(item, payload);
      } catch (error) {
        ok = false;
        failureMessage = '$error';
      }
      if (ok) {
        state.delivered[item.key] = now.millisecondsSinceEpoch;
        delivered.add(item);
      } else {
        failed.add(item);
        if (failureMessage.isEmpty) failureMessage = '系统通知未送达';
      }
    }
    FollowReminderHint hint;
    if (!supportsBackground) {
      hint = const FollowReminderHint(
        kind: FollowReminderHintKind.backgroundUnsupported,
        message: '当前平台不支持真实后台通知，将在下次打开应用时补查',
        backgroundSupported: false,
      );
    } else if (resumed) {
      hint = const FollowReminderHint(
        kind: FollowReminderHintKind.recheckOnResume,
        message: '已重新打开应用并补查更新',
        backgroundSupported: true,
      );
    } else if (foreground) {
      hint = const FollowReminderHint(
        kind: FollowReminderHintKind.foregroundOnly,
        message: '应用在前台，已显示应用内提醒',
        backgroundSupported: true,
      );
    } else {
      hint = FollowReminderHint.none;
    }
    return FollowReminderDeliveryReport(
      prepared: plan.pending,
      delivered: List<FollowReminderItem>.unmodifiable(delivered),
      failed: List<FollowReminderItem>.unmodifiable(failed),
      skippedQuiet: plan.skippedQuiet,
      skippedDuplicate: plan.skippedDuplicate,
      hint: hint,
      failureMessage: failureMessage,
    );
  }

  /// Re-checks permission and delivers pending reminders after the app is
  /// reopened / resumed.
  Future<FollowReminderDeliveryReport> onAppResumed({
    required String scope,
    required String? activeScope,
    required FollowBook book,
    required List<FollowWork> works,
    List<FollowCatalog>? catalogs,
    required DateTime now,
    required bool kidsMode,
    bool supportsBackground = false,
  }) async {
    FollowNotificationPermission permission;
    var background = supportsBackground;
    final bridge = this.bridge;
    if (bridge == null) {
      permission = FollowNotificationPermission.unsupported;
    } else {
      try {
        permission = await bridge.permission();
        background = background && await bridge.supportsBackground();
      } catch (_) {
        permission = FollowNotificationPermission.unsupported;
      }
    }
    final plan = this.plan(
      scope: scope,
      book: book,
      works: works,
      catalogs: catalogs,
      now: now,
      permission: permission,
      activeScope: activeScope,
      kidsMode: kidsMode,
      supportsBackground: background,
    );
    final report = await deliver(
      plan: plan,
      now: now,
      foreground: true,
      resumed: true,
      supportsBackground: background,
      activeScope: activeScope,
      scope: scope,
    );
    if (report.delivered.isEmpty &&
        report.hint.kind == FollowReminderHintKind.none) {
      return FollowReminderDeliveryReport(
        prepared: report.prepared,
        delivered: report.delivered,
        failed: report.failed,
        skippedQuiet: report.skippedQuiet,
        skippedDuplicate: report.skippedDuplicate,
        hint: const FollowReminderHint(
          kind: FollowReminderHintKind.recheckOnResume,
          message: '已重新打开应用并补查更新，没有新的提醒',
          backgroundSupported: true,
        ),
        failureMessage: report.failureMessage,
      );
    }
    return report;
  }

  // -------------------------------------------------------------------------
  // Scope switch / revoke / click
  // -------------------------------------------------------------------------

  /// Cancels all notifications that belong to [oldScope] (profile switch or
  /// permission revoke). Returns the cancelled keys.
  Future<List<String>> cancelScope(
    String oldScope, {
    FollowNotificationBridge? using,
  }) async {
    final prefix = '$oldScope\u0000';
    final keys = <String>[
      for (final key in state.delivered.keys)
        if (key.startsWith(prefix)) key,
    ]..sort();
    final bridge = using ?? this.bridge;
    if (bridge != null && keys.isNotEmpty) {
      await bridge.cancel(keys);
    }
    return keys;
  }

  Future<void> cancelAll({FollowNotificationBridge? using}) async {
    final bridge = using ?? this.bridge;
    await bridge?.cancelAll();
  }

  /// Validates a notification click: re-checks scope, subscription and
  /// current permission before allowing B's launch path.
  Future<FollowReminderClickCheck> checkClick({
    required FollowNotificationPayload payload,
    required String activeScope,
    FollowNotificationPermission? permission,
  }) async {
    if (payload.scope != activeScope) {
      return const FollowReminderClickCheck(
        allowed: false,
        reason: 'scopeMismatch',
        message: '已切换档案，无法打开该提醒',
      );
    }
    FollowNotificationPermission current;
    if (permission != null) {
      current = permission;
    } else if (bridge != null) {
      try {
        current = await bridge!.permission();
      } catch (_) {
        current = FollowNotificationPermission.unsupported;
      }
    } else {
      current = FollowNotificationPermission.unsupported;
    }
    if (current != FollowNotificationPermission.granted) {
      return const FollowReminderClickCheck(
        allowed: false,
        reason: 'permissionRevoked',
        message: '通知权限已关闭，未打开提醒',
      );
    }
    final settings = state.settingsFor(payload.scope);
    if (!settings.enabled) {
      return const FollowReminderClickCheck(
        allowed: false,
        reason: 'disabled',
        message: '本地提醒已关闭',
      );
    }
    final sub = state.subscriptionFor(payload.scope, payload.workId);
    if (sub == null) {
      return const FollowReminderClickCheck(
        allowed: false,
        reason: 'unsubscribed',
        message: '该作品已退订更新提醒',
      );
    }
    final token = normalizeFollowEpisodeId(
      payload.workId,
      payload.episodeToken,
    );
    if (!parseFollowEpisodeToken(token).trusted || !sub.matchesToken(token)) {
      return const FollowReminderClickCheck(
        allowed: false,
        reason: 'untrustedEpisode',
        message: '提醒中的剧集身份无法确认',
      );
    }
    return FollowReminderClickCheck(
      allowed: true,
      reason: 'ok',
      message: '',
      payload: FollowNotificationPayload(
        scope: payload.scope,
        workId: payload.workId,
        episodeToken: token,
        reminderKey: payload.reminderKey,
        versionId: payload.versionId,
      ),
    );
  }
}

String _labelFromToken(FollowEpisodeIdentity identity) {
  if (identity.isSpecial) {
    final season = identity.season;
    return season == null
        ? '特别篇 ${identity.episode ?? ''}'.trim()
        : '第$season季 特别篇 ${identity.episode ?? ''}'.trim();
  }
  if (identity.dateOrdinal != null) return '第 ${identity.dateOrdinal} 期';
  final number = identity.episode;
  if (number == null) return identity.token;
  final season = identity.season;
  return season != null && season > 1 ? '第$season季 第$number集' : '第$number集';
}
