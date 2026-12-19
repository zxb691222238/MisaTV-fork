/// MISA-04-02 (B) reminder store tests: viewer-scoped persistence, corrupt
/// fallback and fake notification bridge contract.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_store.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _scope = 'viewer-default|';
const _workId = 'p1|siteA|X';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test(
    'save and load round-trip per viewer without leaking across members',
    () async {
      final store = await LocalStore.create();
      final defaultStore = FollowReminderStore(
        store,
        viewerId: const ViewerId('viewer-default'),
      );
      final otherStore = FollowReminderStore(
        store,
        viewerId: const ViewerId('viewer-b'),
      );

      expect(defaultStore.load().scopes, isEmpty);
      final state = FollowReminderState.empty();
      state.scopes[_scope] = const FollowReminderScopeSettings(enabled: true);
      state.subscriptions[FollowReminderState.subscriptionKey(
        _scope,
        _workId,
      )] = const FollowReminderSubscription(
        scope: _scope,
        workId: _workId,
        subscribedAt: 10,
        workTitle: '合成剧',
      );
      expect(await defaultStore.save(state), isTrue);

      final loaded = defaultStore.load();
      expect(loaded.settingsFor(_scope).enabled, isTrue);
      expect(loaded.subscriptionFor(_scope, _workId)?.workTitle, '合成剧');

      // Another member's namespace stays empty.
      expect(otherStore.load().scopes, isEmpty);
      expect(otherStore.load().subscriptions, isEmpty);

      // Writing for viewer-b does not touch viewer-default.
      final otherState = FollowReminderState.empty();
      otherState.scopes['viewer-b|'] = const FollowReminderScopeSettings(
        enabled: true,
      );
      expect(await otherStore.save(otherState), isTrue);
      expect(defaultStore.load().settingsFor(_scope).enabled, isTrue);
      expect(defaultStore.load().scopes.containsKey('viewer-b|'), isFalse);
      expect(otherStore.load().settingsFor('viewer-b|').enabled, isTrue);
    },
  );

  test('corrupt stored document falls back to empty state', () async {
    final store = await LocalStore.create();
    await store.writeScopedStringForViewer(
      FollowReminderStore.keyBase,
      const ViewerId('viewer-default'),
      '{broken',
    );
    final reminders = FollowReminderStore(
      store,
      viewerId: const ViewerId('viewer-default'),
    );
    final state = reminders.load();
    expect(state.scopes, isEmpty);
    expect(state.subscriptions, isEmpty);
    expect(state.delivered, isEmpty);

    await store.writeScopedStringForViewer(
      FollowReminderStore.keyBase,
      const ViewerId('viewer-default'),
      jsonEncode(<String, dynamic>{'version': 1, 'scopes': 'bad'}),
    );
    expect(reminders.load().scopes, isEmpty);
  });

  test('write failure returns false and keeps previous stored value', () async {
    final store = await LocalStore.create();
    final reminders = FollowReminderStore(
      store,
      viewerId: const ViewerId('viewer-default'),
    );
    final state = FollowReminderState.empty();
    state.scopes[_scope] = const FollowReminderScopeSettings(enabled: true);
    expect(await reminders.save(state), isTrue);
    final before = store.readScopedStringForViewer(
      FollowReminderStore.keyBase,
      const ViewerId('viewer-default'),
    );

    store.debugWriteHook = (key, write) async => false;
    final next = FollowReminderState.empty();
    next.scopes[_scope] = const FollowReminderScopeSettings(enabled: false);
    expect(await reminders.save(next), isFalse);
    store.debugWriteHook = null;
    expect(
      store.readScopedStringForViewer(
        FollowReminderStore.keyBase,
        const ViewerId('viewer-default'),
      ),
      before,
    );
  });

  test('fake bridge records calls and only accepts when allowed', () async {
    final bridge = FakeFollowNotificationBridge();
    expect(await bridge.permission(), FollowNotificationPermission.granted);
    expect(await bridge.supportsBackground(), isTrue);
    final item = FollowReminderItem(
      key: 'k',
      scope: _scope,
      workId: _workId,
      workTitle: '合成剧',
      episodeToken: 'S-E17',
      episodeLabel: '第17集',
      schedule: FollowReminderSchedule(
        trust: FollowScheduleTrust.none,
        detectedAt: DateTime(2026, 12, 18, 10),
      ),
      title: '合成剧 有更新',
      body: '第17集',
      kidsMode: false,
    );
    final payload = FollowNotificationPayload(
      scope: _scope,
      workId: _workId,
      episodeToken: 'S-E17',
      reminderKey: 'k',
    );
    expect(await bridge.show(item, payload), isTrue);
    expect(bridge.shown.length, 1);
    expect(bridge.payloads.length, 1);

    bridge.accept = false;
    expect(await bridge.show(item, payload), isFalse);
    expect(bridge.shown.length, 1);

    bridge.accept = true;
    bridge.permissionValue = FollowNotificationPermission.denied;
    expect(await bridge.show(item, payload), isFalse);

    await bridge.cancel(const <String>['a', 'b']);
    expect(bridge.cancelled, <String>['a', 'b']);
    await bridge.cancelAll();
    expect(bridge.cancelAllCalls, 1);
  });
}
