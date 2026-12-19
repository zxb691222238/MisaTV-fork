// B 的 FollowNotificationBridge 在 Windows 上的生产实现：转接系统通知桥。
//
// 只有平台确认显示才返回 true；权限、静默时段、去重与儿童脱敏仍由 B 的
// 提醒引擎判断，本文件不重复实现业务规则。
import '../../core/platform/system_notification_bridge.dart';
import 'follow_reminder_models.dart';

class SystemFollowNotificationBridge implements FollowNotificationBridge {
  const SystemFollowNotificationBridge();

  @override
  Future<FollowNotificationPermission> permission() async {
    final granted = await SystemNotificationBridge.requestPermission();
    return granted
        ? FollowNotificationPermission.granted
        : FollowNotificationPermission.denied;
  }

  @override
  Future<bool> supportsBackground() =>
      SystemNotificationBridge.supportsBackground();

  @override
  Future<bool> show(
    FollowReminderItem item,
    FollowNotificationPayload payload,
  ) {
    // 通知 id 必须与取消使用的业务键完全一致：原生按字符串比较，
    // 之前 show 传 JSON、cancel 传业务键，单条取消永远匹配不到。
    final id = item.key.trim().isNotEmpty ? item.key : payload.reminderKey;
    if (id.trim().isEmpty) return Future<bool>.value(false);
    return SystemNotificationBridge.show(
      id: id,
      title: item.title,
      body: item.body,
    );
  }

  @override
  Future<void> cancel(Iterable<String> keys) =>
      SystemNotificationBridge.cancel(keys);

  @override
  Future<void> cancelAll() => SystemNotificationBridge.cancelAll();
}
