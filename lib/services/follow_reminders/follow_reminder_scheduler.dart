// MISA-05-01 A3：应用运行中即使用户没打开追剧页，也按订阅检查更新并投递提醒。
//
// 只在用户已开启本地提醒时工作；权限、静默时段、去重与儿童脱敏仍由 B 的
// 引擎判断。主窗口运行，独立播放器窗口不重复调度。
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../core/logging/app_log.dart';
import '../../models/viewer_identity.dart';
import '../../state/app_state.dart';
import 'follow_reminder_engine.dart';
import 'follow_reminder_store.dart';
import 'system_follow_notification_bridge.dart';

class FollowReminderScheduler with WidgetsBindingObserver {
  FollowReminderScheduler._(this.state);

  static FollowReminderScheduler? _instance;
  static const Duration interval = Duration(minutes: 5);

  final AppState state;
  // ignore: unused_field
  Timer? _timer;
  String? _lastScope;
  ViewerId? _lastViewerId;
  bool _running = false;

  static void install(AppState state) {
    if (_instance != null) return;
    final scheduler = FollowReminderScheduler._(state);
    _instance = scheduler;
    WidgetsBinding.instance.addObserver(scheduler);
    scheduler._timer = Timer.periodic(interval, (_) {
      unawaited(scheduler.run());
    });
    unawaited(scheduler.run());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(run());
  }

  Future<void> run() async {
    if (_running) return;
    if (state.viewerRuntime?.secondaryWindow == true) return;
    _running = true;
    try {
      final scope = state.followScope;
      final viewer = state.activeViewerId;
      final store = FollowReminderStore(state.store, viewerId: viewer);
      final bridge = const SystemFollowNotificationBridge();

      // 切档后先取消旧范围；即使新成员关闭提醒，也不能留下旧成员的通知。
      if (_lastScope != null && _lastScope != scope) {
        final oldViewer = _lastViewerId;
        if (oldViewer != null) {
          final oldStore = FollowReminderStore(
            state.store,
            viewerId: oldViewer,
          );
          final oldEngine = FollowReminderEngine(
            state: oldStore.load(),
            bridge: bridge,
          );
          await oldEngine.cancelScope(_lastScope!, using: bridge);
          await oldStore.save(oldEngine.state);
        }
      }
      _lastScope = scope;
      _lastViewerId = viewer;

      final engine = FollowReminderEngine(state: store.load(), bridge: bridge);
      final settings = engine.state.settingsFor(scope);
      if (!settings.enabled) return;
      final permission = await bridge.permission();
      final supportsBackground = await bridge.supportsBackground();
      // 尊重 AppState 的节流；用户开启提醒即视为允许检查收藏更新。
      await state.checkFavoriteUpdates();
      if (state.followScope != scope || state.activeViewerId != viewer) {
        // 等待网络期间切档/换成员：不把旧结果投给新成员。
        await engine.cancelScope(scope, using: bridge);
        await store.save(engine.state);
        return;
      }
      final book = state.loadFollowBook();
      final works = state.buildFollowWorks();
      final now = DateTime.now();
      final plan = engine.plan(
        scope: scope,
        book: book,
        works: works,
        now: now,
        permission: permission,
        activeScope: scope,
        kidsMode: state.familyRestrictedActive,
        supportsBackground: supportsBackground,
      );
      await engine.deliver(
        plan: plan,
        now: now,
        foreground: true,
        supportsBackground: supportsBackground,
        activeScope: scope,
        scope: scope,
      );
      await store.save(engine.state);
    } catch (error) {
      AppLog.w('follow', '后台更新/提醒检查失败：$error');
    } finally {
      _running = false;
    }
  }
}
