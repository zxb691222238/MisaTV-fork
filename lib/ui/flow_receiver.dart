import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/logging/app_log.dart';
import '../models/site_config.dart';
import '../models/vod.dart';
import '../services/lan/flow_client.dart';
import '../services/lan/flow_payload.dart';
import '../state/app_state.dart';
import 'open_player.dart';
import 'pages/player_page.dart';

/// 接收端：把别的设备推来的流转接住并播放。
///
/// 设计要点：
///   1. **用合成的站点 / 详情**，不依赖本机有没有相同订阅 —— 流转只传地址，
///      所以接收方不需要装同样的源。
///   2. 会话标记为 `ephemeral`：不写观看历史，避免两端各写一份、合并时重复。
///   3. 退出播放时把进度**经局域网回传给推送方**（`/flow-progress`），
///      推送方的历史据此续上；同时照旧触发一次 WebDAV 同步
///      （[AppState.syncHistoryAfterFlow]），让其它设备也能续播。
///
/// [navigatorKey] 用于在没有页面 context 的地方打开播放器（服务端回调没有 context）。
class FlowReceiver {
  const FlowReceiver._();

  /// 安装接收处理器。返回上一次安装的处理器，便于测试或多实例场景还原。
  static Future<String?> Function(FlowPayload, String)? install(
    AppState app, {
    required GlobalKey<NavigatorState> navigatorKey,
    Future<void> Function(FlowPayload payload)? onAfterClose,
  }) {
    final previous = app.onFlowRequest;
    app.onFlowRequest = (payload, remoteHost) async {
      final context = navigatorKey.currentContext;
      if (context == null) return '本机界面尚未就绪，请稍后重试';
      // 正在播放时先让用户确认：直接打断当前播放会很唐突。
      if (app.isPlayingSomething &&
          !await _confirmInterrupt(context, payload)) {
        return '对方已取消';
      }
      if (!context.mounted) return '本机界面已关闭';
      // **开播后立刻应答，不能等播完**：`_openFlow` 会一直等到播放器被关掉，
      // 而推送方只等十几秒 —— 等播完才回 ack 会让推送方超时、误判失败，
      // 于是不退出本机播放器，用户看到的就是「推过去了，但我这台还在播」。
      // 播完后的历史同步放到后台做。
      final playing = _openFlow(context, app, payload, remoteHost);
      unawaited(
        playing.then(
          (_) => _afterFlowClosed(app, payload, onAfterClose),
          onError: (Object e) => AppLog.w('lan', '流转播放结束后的收尾失败', e),
        ),
      );
      // 等播放器真的开起来再确认（最多 2 秒）；交给外部播放器时不会置位
      // isPlayingSomething，到点也照常应答，避免推送方一直挂着。
      for (var i = 0; i < 20 && !app.isPlayingSomething; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    };
    AppLog.i('lan', '设备流转接收器已安装');
    return previous;
  }

  static Future<bool> _confirmInterrupt(
    BuildContext context,
    FlowPayload payload,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('收到设备流转'),
        content: Text(
          '${payload.fromDevice} 想把《${payload.vodName}》'
          '${payload.episodeName.isEmpty ? '' : '· ${payload.episodeName}'}'
          '推送到本机播放。\n\n'
          '本机正在播放，继续会中断当前播放。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('开始播放'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 播放结束（用户退出播放器）后的收尾：同步一次历史，让推送方的进度合并到远端。
  static Future<void> _afterFlowClosed(
    AppState app,
    FlowPayload payload,
    Future<void> Function(FlowPayload payload)? onAfterClose,
  ) async {
    if (payload.sentAtMs.isNegative) return;
    try {
      await app.syncHistoryAfterFlow();
    } catch (_) {
      // 已在内部记日志，这里不再打扰用户
    }
    await onAfterClose?.call(payload);
  }

  static Future<void> _openFlow(
    BuildContext context,
    AppState app,
    FlowPayload payload,
    String remoteHost,
  ) async {
    final episodes = <Episode>[
      Episode(
        name: payload.episodeName.isEmpty ? '流转' : payload.episodeName,
        url: payload.url,
      ),
    ];
    // 合成一个临时站点：key 用流转来源，避免与真实站点冲突；
    // api 为空 => 不会触发任何网络取链。
    final site = SourceBean(
      key: payload.sourceKey.isEmpty
          ? '__flow__'
          : '__flow_${payload.sourceKey}',
      name: payload.sourceName.isEmpty ? '设备流转' : payload.sourceName,
      type: 0,
      api: '',
    );
    final session = PlayerSession(
      detail: payload.toSyntheticDetail(episodes),
      site: site,
      flag: payload.flowFlag,
      episodeIndex: 0,
      episodes: episodes,
      initialPlay: payload.toPlayResult(),
      startPositionMs: payload.positionMs,
      // 不写历史：避免两端各写一份。
      ephemeral: true,
      // 退出播放时把进度回传给推送方（接收端不写本机历史，只能走局域网）。
      onClosedProgress: (positionMs, durationMs) {
        unawaited(
          FlowClient.pushProgress(
            host: remoteHost,
            port: payload.replyPort,
            progress: FlowProgress(
              vodName: payload.vodName,
              episodeName: payload.episodeName,
              episodeIndex: payload.episodeIndex,
              positionMs: positionMs,
              durationMs: durationMs,
              sourceKey: payload.sourceKey,
              vodId: payload.vodId,
              fromDevice: app.syncDeviceName,
            ),
          ),
        );
      },
    );
    await openVodPlayer(context, app, session, rootNavigator: true);
  }
}
