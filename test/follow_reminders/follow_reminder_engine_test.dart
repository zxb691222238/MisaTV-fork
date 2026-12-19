/// MISA-04-02 (B) reminder engine tests: subscriptions, quiet hours,
/// baseline, dedupe, permission re-checks, resume recheck, scope cancel,
/// click validation and kids redaction.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_center/follow_models.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_engine.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_store.dart';

const _scope = 'viewer-default|';
const _otherScope = 'viewer-b|';
const _workId = 'p1|siteA|X';
const _workId2 = 'p1|siteA|Y';

FollowWork _work({
  String id = _workId,
  String title = '合成剧',
  List<FollowEpisode>? episodes,
}) => (
  id: id,
  title: title,
  subtitle: null,
  ended: false,
  episodes: episodes ?? const <FollowEpisode>[],
);

FollowEpisode _ep(String token, {int order = 17}) => (
  id: token,
  label: '第$order集',
  order: order,
  regular: true,
  trusted: true,
  available: true,
  watched: false,
  positionMs: 0,
  durationMs: 0,
  lastPlayedAt: null,
  scheduledAt: null,
  estimated: false,
);

FollowBook _bookWith(List<FollowUpdateEvent> events, {FollowBook? base}) =>
    (base ?? FollowBook.empty()).recordUpdateEvents(events);

FollowUpdateEvent _event(
  String episodeId, {
  String workId = _workId,
  int detectedAt = 1000,
  int? scheduledAt,
  bool estimated = false,
}) => FollowUpdateEvent(
  workId: workId,
  episodeId: episodeId,
  detectedAt: detectedAt,
  scheduledAt: scheduledAt,
  estimated: estimated,
);

FollowReminderPlan _plan(
  FollowReminderEngine engine, {
  required FollowBook book,
  required DateTime now,
  String scope = _scope,
  String? activeScope = _scope,
  FollowNotificationPermission permission =
      FollowNotificationPermission.granted,
  bool kidsMode = false,
  bool supportsBackground = true,
  List<FollowWork>? works,
  List<FollowCatalog>? catalogs,
}) => engine.plan(
  scope: scope,
  book: book,
  works: works ?? <FollowWork>[_work()],
  catalogs: catalogs,
  now: now,
  permission: permission,
  activeScope: activeScope,
  kidsMode: kidsMode,
  supportsBackground: supportsBackground,
);

void main() {
  final day = DateTime(2026, 12, 18, 10);

  group('defaults, subscriptions and baseline', () {
    test('local reminders are off by default', () {
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: FakeFollowNotificationBridge(),
      );
      expect(engine.state.settingsFor(_scope).enabled, isFalse);
      final plan = _plan(
        engine,
        book: _bookWith(<FollowUpdateEvent>[_event('S-E17')]),
        now: day,
      );
      expect(plan.reason, 'disabled');
      expect(plan.pending, isEmpty);
      expect(plan.canDeliver, isFalse);
      expect(plan.hint.message, '本地提醒默认关闭');
    });

    test(
      'first enable records existing events as baseline and never floods',
      () {
        final bridge = FakeFollowNotificationBridge();
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        final existing = _bookWith(<FollowUpdateEvent>[
          _event('S-E17'),
          _event('$_workId|S-E16|vunknown'),
        ]);
        engine.subscribe(_scope, _workId, title: '合成剧', now: day);
        engine.enableScope(_scope, book: existing, now: day);
        expect(engine.state.settingsFor(_scope).enabled, isTrue);
        expect(engine.state.settingsFor(_scope).baselineInitialized, isTrue);
        expect(engine.state.knownEvents.length, 2);

        final plan = _plan(engine, book: existing, now: day);
        expect(plan.reason, 'noEvents');
        expect(plan.pending, isEmpty);
        expect(plan.skippedDuplicate, 2);
      },
    );

    test('subscription, token filter and unsubscribe', () {
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: FakeFollowNotificationBridge(),
      );
      final sub = engine.subscribe(
        _scope,
        _workId,
        title: '合成剧',
        episodeTokens: const <String>{'S-E18'},
        now: day,
      );
      expect(sub.key, FollowReminderState.subscriptionKey(_scope, _workId));
      expect(sub.matchesToken('S-E18'), isTrue);
      expect(sub.matchesToken('S-E17'), isFalse);
      expect(engine.state.subscriptionsFor(_scope).length, 1);

      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      final book = _bookWith(<FollowUpdateEvent>[
        _event('S-E17'),
        _event('S-E18'),
      ]);
      final plan = _plan(engine, book: book, now: day);
      expect(plan.pending.map((i) => i.episodeToken).toList(), <String>[
        'S-E18',
      ]);
      // Unmatched tokens are filtered by the subscription (not counted as
      // duplicate deliveries).
      expect(plan.skippedDuplicate, 0);

      expect(engine.unsubscribe(_scope, _workId), isTrue);
      expect(engine.unsubscribe(_scope, _workId), isFalse);
      final after = _plan(engine, book: book, now: day);
      expect(after.pending, isEmpty);
    });

    test('works without schedule can still be subscribed and deliver detected events', () {
      final bridge = FakeFollowNotificationBridge();
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: bridge,
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      final sub = engine.subscribe(_scope, _workId, title: '无排期剧', now: day);
      expect(sub.episodeTokens, isEmpty);
      final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
      final plan = _plan(engine, book: book, now: day);
      expect(plan.canDeliver, isTrue);
      expect(plan.pending.single.schedule.trust, FollowScheduleTrust.none);
      expect(plan.pending.single.schedule.scheduledAt, isNull);
      expect(
        plan.pending.single.schedule.detectedAt,
        DateTime.fromMillisecondsSinceEpoch(1000),
      );
    });
  });

  group('quiet hours', () {
    test('supports cross-midnight and daytime ranges', () {
      const cross = FollowQuietHours(
        enabled: true,
        startMinute: 23 * 60,
        endMinute: 7 * 60,
      );
      expect(cross.contains(DateTime(2026, 12, 18, 23, 30)), isTrue);
      expect(cross.contains(DateTime(2026, 12, 19, 0, 0)), isTrue);
      expect(cross.contains(DateTime(2026, 12, 19, 6, 59)), isTrue);
      expect(cross.contains(DateTime(2026, 12, 19, 7, 0)), isFalse);
      expect(cross.contains(DateTime(2026, 12, 18, 22, 59)), isFalse);

      const noon = FollowQuietHours(
        enabled: true,
        startMinute: 13 * 60,
        endMinute: 14 * 60,
      );
      expect(noon.contains(DateTime(2026, 12, 18, 13, 0)), isTrue);
      expect(noon.contains(DateTime(2026, 12, 18, 13, 59)), isTrue);
      expect(noon.contains(DateTime(2026, 12, 18, 14, 0)), isFalse);
      expect(noon.contains(DateTime(2026, 12, 18, 12, 59)), isFalse);

      const disabled = FollowQuietHours(enabled: false);
      expect(disabled.contains(DateTime(2026, 12, 18, 23, 30)), isFalse);

      const same = FollowQuietHours(
        enabled: true,
        startMinute: 600,
        endMinute: 600,
      );
      expect(same.contains(DateTime(2026, 12, 18, 10, 0)), isFalse);
    });

    test('plan and delivery hold reminders during quiet hours', () async {
      final bridge = FakeFollowNotificationBridge();
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: bridge,
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '合成剧', now: day);
      engine.setQuietHours(
        _scope,
        const FollowQuietHours(
          enabled: true,
          startMinute: 23 * 60,
          endMinute: 7 * 60,
        ),
      );
      final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
      final late = DateTime(2026, 12, 18, 23, 30);
      final plan = _plan(engine, book: book, now: late);
      expect(plan.reason, 'quietHours');
      expect(plan.pending, isEmpty);
      expect(plan.skippedQuiet, 1);
      expect(plan.canDeliver, isFalse);

      final report = await engine.deliver(
        plan: plan,
        now: late,
        foreground: true,
        supportsBackground: true,
        activeScope: _scope,
        scope: _scope,
      );
      expect(report.delivered, isEmpty);
      expect(report.failed, isEmpty);
      expect(report.skippedQuiet, 1);
      expect(report.failureMessage, 'quietHours');
      expect(bridge.shown, isEmpty);

      // After quiet hours the same pending event can be delivered once.
      final morning = DateTime(2026, 12, 19, 7, 0);
      final plan2 = _plan(engine, book: book, now: morning);
      expect(plan2.canDeliver, isTrue);
      final report2 = await engine.deliver(
        plan: plan2,
        now: morning,
        foreground: true,
        supportsBackground: true,
        activeScope: _scope,
        scope: _scope,
      );
      expect(report2.deliveredCount, 1);
      expect(bridge.shown.length, 1);
    });
  });

  group('delivery, permission and failure distinction', () {
    test(
      'permission denied keeps candidates in-app and never calls show',
      () async {
        final bridge = FakeFollowNotificationBridge(
          permissionValue: FollowNotificationPermission.denied,
        );
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.subscribe(_scope, _workId, title: '合成剧', now: day);
        final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
        final plan = _plan(
          engine,
          book: book,
          now: day,
          permission: FollowNotificationPermission.denied,
        );
        expect(plan.reason, 'permission');
        expect(plan.pending.length, 1);
        expect(plan.canDeliver, isFalse);
        expect(plan.hint.kind, FollowReminderHintKind.permissionDenied);
        expect(plan.hint.message, contains('仅显示应用内提示'));

        final report = await engine.deliver(
          plan: plan,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _scope,
          scope: _scope,
        );
        expect(report.delivered, isEmpty);
        expect(report.failed, isEmpty);
        expect(report.prepared.length, 1);
        expect(report.hint.kind, FollowReminderHintKind.permissionDenied);
        expect(bridge.shown, isEmpty);
        expect(engine.state.delivered, isEmpty);
      },
    );

    test(
      'permission revoked between plan and deliver stops delivery',
      () async {
        final bridge = FakeFollowNotificationBridge();
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.subscribe(_scope, _workId, title: '合成剧', now: day);
        final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
        final plan = _plan(engine, book: book, now: day);
        expect(plan.canDeliver, isTrue);

        bridge.permissionValue = FollowNotificationPermission.denied;
        final report = await engine.deliver(
          plan: plan,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _scope,
          scope: _scope,
        );
        expect(report.failureMessage, 'permissionRevoked');
        expect(report.delivered, isEmpty);
        expect(report.hint.kind, FollowReminderHintKind.permissionDenied);
        expect(bridge.shown, isEmpty);
        expect(engine.state.delivered, isEmpty);
      },
    );

    test(
      'bridge show failure is reported as failed, never recorded as delivered',
      () async {
        final bridge = FakeFollowNotificationBridge(accept: false);
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.subscribe(_scope, _workId, title: '合成剧', now: day);
        final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
        final plan = _plan(engine, book: book, now: day);
        final report = await engine.deliver(
          plan: plan,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _scope,
          scope: _scope,
        );
        expect(report.deliveredCount, 0);
        expect(report.failedCount, 1);
        expect(report.failureMessage, isNotEmpty);
        expect(report.allDelivered, isFalse);
        expect(engine.state.delivered, isEmpty);

        // Retry succeeds once the OS accepts the notification.
        bridge.accept = true;
        final retryPlan = _plan(engine, book: book, now: day);
        final retry = await engine.deliver(
          plan: retryPlan,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _scope,
          scope: _scope,
        );
        expect(retry.deliveredCount, 1);
        expect(retry.allDelivered, isTrue);
        expect(bridge.shown.length, 1);
      },
    );

    test(
      'missing bridge reports noBridge and does not claim success',
      () async {
        final engine = FollowReminderEngine(state: FollowReminderState.empty());
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.subscribe(_scope, _workId, title: '合成剧', now: day);
        final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
        final plan = _plan(engine, book: book, now: day);
        final report = await engine.deliver(
          plan: plan,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _scope,
          scope: _scope,
        );
        expect(report.failureMessage, 'noBridge');
        expect(report.delivered, isEmpty);
        expect(report.hint.message, contains('尚未送达系统通知'));
        expect(engine.state.delivered, isEmpty);
      },
    );

    test('scope switch before delivery cancels the delivery', () async {
      final bridge = FakeFollowNotificationBridge();
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: bridge,
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '合成剧', now: day);
      final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
      final plan = _plan(engine, book: book, now: day);
      final report = await engine.deliver(
        plan: plan,
        now: day,
        foreground: true,
        supportsBackground: true,
        activeScope: _otherScope,
        scope: _scope,
      );
      expect(report.failureMessage, 'scopeChanged');
      expect(report.delivered, isEmpty);
      expect(bridge.shown, isEmpty);
      expect(engine.state.delivered, isEmpty);
    });
  });

  group('dedupe across retries, restarts and duplicate events', () {
    test('duplicate events (double lines) and repeated delivery yield one notification', () async {
      final bridge = FakeFollowNotificationBridge();
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: bridge,
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '合成剧', now: day);
      // Same episode recorded as short token and legacy full key.
      final book = _bookWith(<FollowUpdateEvent>[
        _event('S-E17'),
        _event('$_workId|S-E17|vunknown'),
      ]);
      final plan = _plan(engine, book: book, now: day);
      expect(plan.pending.length, 1);
      expect(plan.skippedDuplicate, 1);

      final first = await engine.deliver(
        plan: plan,
        now: day,
        foreground: true,
        supportsBackground: true,
        activeScope: _scope,
        scope: _scope,
      );
      expect(first.deliveredCount, 1);
      expect(bridge.shown.length, 1);
      final payload = bridge.payloads.single;
      expect(payload.scope, _scope);
      expect(payload.workId, _workId);
      expect(payload.episodeToken, 'S-E17');
      expect(payload.reminderKey, contains('S-E17'));

      // Delivering the same plan again does nothing.
      final second = await engine.deliver(
        plan: plan,
        now: day,
        foreground: true,
        supportsBackground: true,
        activeScope: _scope,
        scope: _scope,
      );
      expect(second.delivered, isEmpty);
      expect(bridge.shown.length, 1);

      // After a "restart" (state restored from JSON) the event stays delivered.
      final restored = FollowReminderEngine(
        state: FollowReminderState.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(engine.state.toJson())) as Map,
          ),
        ),
        bridge: bridge,
      );
      final afterRestart = _plan(restored, book: book, now: day);
      expect(afterRestart.pending, isEmpty);
      expect(afterRestart.skippedDuplicate, greaterThanOrEqualTo(1));
      final third = await restored.deliver(
        plan: afterRestart,
        now: day,
        foreground: true,
        supportsBackground: true,
        activeScope: _scope,
        scope: _scope,
      );
      expect(third.delivered, isEmpty);
      expect(bridge.shown.length, 1);
    });

    test('only trusted tokens present in the current catalog can remind', () {
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: FakeFollowNotificationBridge(),
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '合成剧', now: day);
      final book = _bookWith(<FollowUpdateEvent>[
        _event('IDX3'),
        _event('S-E17'),
      ]);
      final catalog = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          FollowCatalogRawLine(
            flag: 'A',
            episodes: <FollowCatalogRawEpisode>[
              for (var i = 1; i <= 17; i++) FollowCatalogRawEpisode('第$i集'),
            ],
          ),
        ],
      );
      final plan = _plan(
        engine,
        book: book,
        now: day,
        works: <FollowWork>[
          _work(episodes: <FollowEpisode>[_ep('S-E17')]),
        ],
        catalogs: <FollowCatalog>[catalog],
      );
      expect(plan.pending.length, 1);
      expect(plan.pending.single.episodeToken, 'S-E17');
      expect(plan.pending.single.episodeLabel, '第17集');
      expect(plan.pending.single.schedule.trust, FollowScheduleTrust.none);
    });

    test('schedule trust distinguishes confirmed, estimated and none', () {
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: FakeFollowNotificationBridge(),
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '合成剧', now: day);
      final book = _bookWith(<FollowUpdateEvent>[
        _event('S-E17', scheduledAt: 2000),
        _event('S-E18', scheduledAt: 3000, estimated: true),
        _event('S-E19'),
      ]);
      final plan = _plan(engine, book: book, now: day);
      final byToken = <String, FollowReminderItem>{
        for (final item in plan.pending) item.episodeToken: item,
      };
      expect(byToken['S-E17']!.schedule.trust, FollowScheduleTrust.confirmed);
      expect(
        byToken['S-E17']!.schedule.scheduledAt,
        DateTime.fromMillisecondsSinceEpoch(2000),
      );
      expect(byToken['S-E18']!.schedule.trust, FollowScheduleTrust.estimated);
      expect(byToken['S-E19']!.schedule.trust, FollowScheduleTrust.none);
      expect(byToken['S-E19']!.schedule.scheduledAt, isNull);
    });
  });

  group('app resume recheck', () {
    test(
      'reopening delivers pending events and reports recheck hint',
      () async {
        final bridge = FakeFollowNotificationBridge();
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.subscribe(_scope, _workId, title: '合成剧', now: day);
        final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);

        final report = await engine.onAppResumed(
          scope: _scope,
          activeScope: _scope,
          book: book,
          works: <FollowWork>[
            _work(episodes: <FollowEpisode>[_ep('S-E17')]),
          ],
          now: day,
          kidsMode: false,
          supportsBackground: true,
        );
        expect(report.deliveredCount, 1);
        expect(report.hint.kind, FollowReminderHintKind.recheckOnResume);
        expect(report.hint.message, '已重新打开应用并补查更新');
        expect(bridge.shown.length, 1);

        final again = await engine.onAppResumed(
          scope: _scope,
          activeScope: _scope,
          book: book,
          works: <FollowWork>[
            _work(episodes: <FollowEpisode>[_ep('S-E17')]),
          ],
          now: day,
          kidsMode: false,
          supportsBackground: true,
        );
        expect(again.delivered, isEmpty);
        expect(again.hint.kind, FollowReminderHintKind.recheckOnResume);
        expect(again.hint.message, '已重新打开应用并补查更新，没有新的提醒');
      },
    );

    test('reopening without permission reports in-app hint only', () async {
      final bridge = FakeFollowNotificationBridge(
        permissionValue: FollowNotificationPermission.denied,
      );
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: bridge,
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '合成剧', now: day);
      final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
      final report = await engine.onAppResumed(
        scope: _scope,
        activeScope: _scope,
        book: book,
        works: <FollowWork>[
          _work(episodes: <FollowEpisode>[_ep('S-E17')]),
        ],
        now: day,
        kidsMode: false,
        supportsBackground: true,
      );
      expect(report.delivered, isEmpty);
      expect(report.prepared.length, 1);
      expect(report.hint.kind, FollowReminderHintKind.permissionDenied);
      expect(bridge.shown, isEmpty);
    });
  });

  group('scope isolation, cancel and click checks', () {
    test(
      'state is isolated by scope and cancelScope cancels only old scope',
      () async {
        final bridge = FakeFollowNotificationBridge();
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.enableScope(_otherScope, book: FollowBook.empty(), now: day);
        engine.subscribe(_scope, _workId, title: '甲剧', now: day);
        engine.subscribe(_otherScope, _workId2, title: '乙剧', now: day);
        final book = _bookWith(<FollowUpdateEvent>[
          _event('S-E17'),
          _event('S-E17', workId: _workId2),
        ]);
        final works = <FollowWork>[
          _work(episodes: <FollowEpisode>[_ep('S-E17')]),
          _work(
            id: _workId2,
            title: '乙剧',
            episodes: <FollowEpisode>[_ep('S-E17')],
          ),
        ];
        final planA = _plan(engine, book: book, works: works, now: day);
        final reportA = await engine.deliver(
          plan: planA,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _scope,
          scope: _scope,
        );
        expect(reportA.deliveredCount, 1);
        final planB = _plan(
          engine,
          book: book,
          works: works,
          now: day,
          scope: _otherScope,
          activeScope: _otherScope,
        );
        final reportB = await engine.deliver(
          plan: planB,
          now: day,
          foreground: true,
          supportsBackground: true,
          activeScope: _otherScope,
          scope: _otherScope,
        );
        expect(reportB.deliveredCount, 1);
        expect(bridge.shown.length, 2);

        // Switching to B cancels A's notifications only.
        final cancelled = await engine.cancelScope(_scope);
        expect(cancelled.length, 1);
        expect(cancelled.single, startsWith('$_scope\u0000'));
        expect(bridge.cancelled, cancelled);
        expect(
          engine.state.delivered.keys.any((k) => k.startsWith(_otherScope)),
          isTrue,
        );

        await engine.cancelAll();
        expect(bridge.cancelAllCalls, 1);
      },
    );

    test('plan refuses to deliver for an inactive scope', () {
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: FakeFollowNotificationBridge(),
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      final plan = _plan(
        engine,
        book: _bookWith(<FollowUpdateEvent>[_event('S-E17')]),
        now: day,
        activeScope: _otherScope,
      );
      expect(plan.reason, 'scopeMismatch');
      expect(plan.pending, isEmpty);
      expect(plan.canDeliver, isFalse);
    });

    test(
      'checkClick validates scope, permission, enabled, subscription and token',
      () async {
        final bridge = FakeFollowNotificationBridge();
        final engine = FollowReminderEngine(
          state: FollowReminderState.empty(),
          bridge: bridge,
        );
        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.subscribe(
          _scope,
          _workId,
          title: '合成剧',
          episodeTokens: const <String>{'S-E17'},
          now: day,
        );
        FollowNotificationPayload payload(
          String token, {
          String scope = _scope,
        }) => FollowNotificationPayload(
          scope: scope,
          workId: _workId,
          episodeToken: token,
          reminderKey: 'k',
        );

        final ok = await engine.checkClick(
          payload: payload('$_workId|S-E17|vunknown'),
          activeScope: _scope,
          permission: FollowNotificationPermission.granted,
        );
        expect(ok.allowed, isTrue);
        expect(ok.payload!.episodeToken, 'S-E17');

        final wrongScope = await engine.checkClick(
          payload: payload('S-E17', scope: _otherScope),
          activeScope: _scope,
          permission: FollowNotificationPermission.granted,
        );
        expect(wrongScope.reason, 'scopeMismatch');

        final noPermission = await engine.checkClick(
          payload: payload('S-E17'),
          activeScope: _scope,
          permission: FollowNotificationPermission.denied,
        );
        expect(noPermission.reason, 'permissionRevoked');

        final untrusted = await engine.checkClick(
          payload: payload('IDX3'),
          activeScope: _scope,
          permission: FollowNotificationPermission.granted,
        );
        expect(untrusted.reason, 'untrustedEpisode');

        final filtered = await engine.checkClick(
          payload: payload('S-E18'),
          activeScope: _scope,
          permission: FollowNotificationPermission.granted,
        );
        expect(filtered.reason, 'untrustedEpisode');

        engine.disableScope(_scope);
        final disabled = await engine.checkClick(
          payload: payload('S-E17'),
          activeScope: _scope,
          permission: FollowNotificationPermission.granted,
        );
        expect(disabled.reason, 'disabled');

        engine.enableScope(_scope, book: FollowBook.empty(), now: day);
        engine.unsubscribe(_scope, _workId);
        final unsubscribed = await engine.checkClick(
          payload: payload('S-E17'),
          activeScope: _scope,
          permission: FollowNotificationPermission.granted,
        );
        expect(unsubscribed.reason, 'unsubscribed');
      },
    );
  });

  group('kids mode redaction', () {
    test('kids items hide adult title and episode label', () async {
      final bridge = FakeFollowNotificationBridge();
      final engine = FollowReminderEngine(
        state: FollowReminderState.empty(),
        bridge: bridge,
      );
      engine.enableScope(_scope, book: FollowBook.empty(), now: day);
      engine.subscribe(_scope, _workId, title: '成人剧名', now: day);
      final book = _bookWith(<FollowUpdateEvent>[_event('S-E17')]);
      final plan = _plan(
        engine,
        book: book,
        now: day,
        kidsMode: true,
        works: <FollowWork>[
          _work(title: '成人剧名', episodes: <FollowEpisode>[_ep('S-E17')]),
        ],
      );
      final item = plan.pending.single;
      expect(item.kidsMode, isTrue);
      expect(item.title, '追剧更新');
      expect(item.body, '有新的剧集更新');
      expect(item.workTitle, '');
      expect(item.episodeLabel, '');
      expect(item.title, isNot(contains('成人剧名')));
      expect(item.body, isNot(contains('第17集')));

      final report = await engine.deliver(
        plan: plan,
        now: day,
        foreground: true,
        supportsBackground: true,
        activeScope: _scope,
        scope: _scope,
      );
      expect(report.deliveredCount, 1);
      expect(bridge.shown.single.title, '追剧更新');
      expect(bridge.shown.single.body, '有新的剧集更新');
    });
  });

  group('persistence model', () {
    test(
      'state JSON round-trips scopes, subscriptions, delivered and known',
      () {
        final state = FollowReminderState.empty();
        state.scopes[_scope] = const FollowReminderScopeSettings(
          enabled: true,
          quietHours: FollowQuietHours(
            enabled: true,
            startMinute: 23 * 60,
            endMinute: 7 * 60,
          ),
          baselineInitialized: true,
        );
        state.subscriptions[FollowReminderState.subscriptionKey(
          _scope,
          _workId,
        )] = FollowReminderSubscription(
          scope: _scope,
          workId: _workId,
          subscribedAt: 123,
          workTitle: '合成剧',
          episodeTokens: const <String>{'S-E17', 'S-E18'},
        );
        state.delivered[FollowReminderState.reminderKey(
              scope: _scope,
              workId: _workId,
              episodeToken: 'S-E17',
            )] =
            456;
        state.knownEvents['$_scope\u0000$_workId\u0000S-E16'] = 100;

        final restored = FollowReminderState.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(state.toJson())) as Map,
          ),
        );
        expect(restored.settingsFor(_scope).enabled, isTrue);
        expect(restored.settingsFor(_scope).baselineInitialized, isTrue);
        expect(restored.settingsFor(_scope).quietHours.enabled, isTrue);
        expect(restored.settingsFor(_scope).quietHours.startMinute, 23 * 60);
        expect(restored.settingsFor(_scope).quietHours.endMinute, 7 * 60);
        expect(restored.subscriptionsFor(_scope).single.episodeTokens, <String>{
          'S-E17',
          'S-E18',
        });
        expect(restored.delivered.values.single, 456);
        expect(restored.knownEvents.values.single, 100);
        expect(restored.settingsFor(_otherScope).enabled, isFalse);
        expect(restored.subscriptionsFor(_otherScope), isEmpty);
      },
    );

    test('payload JSON normalizes legacy episode ids and rejects invalid', () {
      final payload = FollowNotificationPayload.tryFromJson(<String, dynamic>{
        'scope': _scope,
        'workId': _workId,
        'episodeToken': '$_workId|S-E17|vunknown',
        'reminderKey': 'k',
        'versionId': 'director',
      });
      expect(payload, isNotNull);
      expect(payload!.episodeToken, 'S-E17');
      expect(payload.versionId, 'director');
      expect(payload.toJson()['v'], 1);
      expect(FollowNotificationPayload.tryFromJson('bad'), isNull);
      expect(
        FollowNotificationPayload.tryFromJson(<String, dynamic>{
          'scope': '',
          'workId': _workId,
          'episodeToken': 'S-E17',
        }),
        isNull,
      );
    });
  });
}
