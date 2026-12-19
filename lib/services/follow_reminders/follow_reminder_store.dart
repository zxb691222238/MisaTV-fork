/// Local persistence for follow reminder state (B).
///
/// Uses the same viewer-scoped personal storage as the follow book so two
/// members never share reminders. The platform bridge / permission flow stays
/// with A.
library;

import 'dart:convert';

import '../../models/viewer_identity.dart';
import '../local_store.dart';
import 'follow_reminder_models.dart';

class FollowReminderStore {
  FollowReminderStore(this.store, {this.viewerId});

  final LocalStore store;

  /// Bound viewer; null follows the current viewer scope (legacy callers).
  final ViewerId? viewerId;

  static const String keyBase = 'kniephos.followReminders';

  String? _readRaw() => viewerId == null
      ? store.readScopedString(keyBase)
      : store.readScopedStringForViewer(keyBase, viewerId!);

  Future<bool> _writeRaw(String value) => viewerId == null
      ? store.writeScopedString(keyBase, value)
      : store.writeScopedStringForViewer(keyBase, viewerId!, value);

  FollowReminderState load() {
    final raw = _readRaw();
    if (raw == null || raw.isEmpty) return FollowReminderState.empty();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return FollowReminderState.empty();
      return FollowReminderState.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return FollowReminderState.empty();
    }
  }

  Future<bool> save(FollowReminderState state) =>
      _writeRaw(jsonEncode(state.toJson()));
}

/// In-memory fake bridge for tests (and as a documented reference for A).
/// It records calls and never claims success unless configured to accept.
class FakeFollowNotificationBridge implements FollowNotificationBridge {
  FakeFollowNotificationBridge({
    this.permissionValue = FollowNotificationPermission.granted,
    this.backgroundSupported = true,
    this.accept = true,
  });

  FollowNotificationPermission permissionValue;
  bool backgroundSupported;
  bool accept;

  final List<FollowReminderItem> shown = <FollowReminderItem>[];
  final List<FollowNotificationPayload> payloads =
      <FollowNotificationPayload>[];
  final List<String> cancelled = <String>[];
  int cancelAllCalls = 0;

  @override
  Future<FollowNotificationPermission> permission() async => permissionValue;

  @override
  Future<bool> supportsBackground() async => backgroundSupported;

  @override
  Future<bool> show(
    FollowReminderItem item,
    FollowNotificationPayload payload,
  ) async {
    if (!accept) return false;
    if (permissionValue != FollowNotificationPermission.granted) return false;
    shown.add(item);
    payloads.add(payload);
    return true;
  }

  @override
  Future<void> cancel(Iterable<String> keys) async {
    cancelled.addAll(keys);
  }

  @override
  Future<void> cancelAll() async {
    cancelAllCalls++;
  }
}
