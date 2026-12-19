// 系统通知点击路由：载荷 -> 当前作用域/家庭权限复核 -> 追剧中心精确打开。
//
// 只在 Windows 有真实点击回调；其它平台流为空，不影响启动。
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../core/logging/app_log.dart';
import '../../core/platform/system_notification_bridge.dart';
import '../../models/vod.dart';
import '../../state/app_state.dart';
import '../../ui/pages/follow_center_page.dart';
import 'follow_reminder_engine.dart';
import 'follow_reminder_models.dart';
import 'follow_reminder_store.dart';
import 'system_follow_notification_bridge.dart';

abstract final class FollowNotificationClickRouter {
  static bool _installed = false;

  static void install(AppState state) {
    if (_installed) return;
    _installed = true;
    SystemNotificationBridge.clicks.listen((raw) {
      unawaited(handle(state, raw));
    });
    AppLog.i('follow', '系统通知点击路由已安装');
  }

  static Future<void> handle(AppState state, String raw) async {
    // Windows 托盘同时存在多条通知时无法可靠判断点击的是哪一条：
    // 打开追剧提醒列表让用户选择，绝不按最后一条通知猜集数。
    if (raw == '__multiple__') {
      final navigator = appNavigatorKey.currentState;
      if (navigator == null) return;
      await navigator.push<void>(
        MaterialPageRoute(builder: (_) => const FollowCenterPage()),
      );
      return;
    }
    final payload = FollowNotificationPayload.tryFromNotificationId(raw);
    if (payload == null) {
      AppLog.w('follow', '通知点击载荷无法解析，已忽略');
      return;
    }
    if (payload.scope != state.followScope) {
      AppLog.i('follow', '通知点击作用域已变化，已忽略');
      return;
    }
    // 先按当前提醒状态复核：提醒已关闭/已退订/集身份不可信时不打开页面。
    final reminderStore = FollowReminderStore(
      state.store,
      viewerId: state.activeViewerId,
    );
    final engine = FollowReminderEngine(
      state: reminderStore.load(),
      bridge: const SystemFollowNotificationBridge(),
    );
    final check = await engine.checkClick(
      payload: payload,
      activeScope: state.followScope,
    );
    if (!check.allowed) {
      AppLog.i('follow', '通知点击已被当前状态拒绝 reason=${check.reason}');
      return;
    }
    final parts = payload.workId.split('|');
    if (parts.length < 2) return;
    final vodId = parts.last;
    final sourceKey = parts[parts.length - 2];
    if (!state.familyAllowsVod(
      VodItem(id: vodId, name: '', sourceKey: sourceKey),
      surface: 'history',
    )) {
      AppLog.i('follow', '通知点击时当前档案已无权查看该作品，已忽略');
      return;
    }
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) {
      AppLog.w('follow', '通知点击时导航尚未就绪，已忽略');
      return;
    }
    await navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => FollowCenterPage(
          initialPayload: payload,
          notificationBridge: const SystemFollowNotificationBridge(),
        ),
      ),
    );
  }
}
