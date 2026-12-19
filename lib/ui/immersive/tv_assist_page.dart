// MISA-06-01 A1 / MISA-06-02 A1：电视端「手机协助」宿主页面。
//
// 页面只是会话宿主 [TvAssistSessionHost] 的视图：配对服务、动作分发与本机
// 确认都由比页面更长寿命的宿主持有。页面退出时：
//   · 配对未完成（含启动中）→ 立即停止并释放端口；
//   · 已连接 → 保留连接，顶层状态条显示“手机协助中”并提供本机一键结束。
// 重新打开面板复用同一服务，不会开第二个监听。
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app.dart';
import '../../models/tv_assist_contract.dart';
import '../../services/tv_assist_host/tv_assist_session_host.dart';
import '../../services/tv_assist/tv_assist_service.dart';
import '../../state/app_state.dart';
import '../tv_assist/tv_assist_panel.dart';

export '../../services/tv_assist_host/tv_assist_local_confirm_guard.dart'
    show TvAssistLocalConfirmGuard;

class TvAssistHostPage extends StatefulWidget {
  const TvAssistHostPage({super.key, this.bindAddress, this.port});

  /// 测试可注入回环地址/临时端口；正式入口使用默认任意网卡 + 19880。
  final InternetAddress? bindAddress;
  final int? port;

  @override
  State<TvAssistHostPage> createState() => _TvAssistHostPageState();
}

class _TvAssistHostPageState extends State<TvAssistHostPage> {
  final TvAssistSessionHost _host = TvAssistSessionHost.instance;
  AppState? _app;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (identical(_app, app)) return;
    _app = app;
    unawaited(
      _host.openPanel(app, bindAddress: widget.bindAddress, port: widget.port),
    );
  }

  @override
  void dispose() {
    _host.closePanel();
    super.dispose();
  }

  TvAssistService? get _service => _host.service;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('手机协助'),
      ),
      body: SafeArea(
        child: ValueListenableBuilder<int>(
          valueListenable: _host.revision,
          builder: (context, _, _) {
            if (_host.isStarting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (_host.hasError) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _host.error,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        final app = _app;
                        if (app != null) {
                          unawaited(
                            _host.openPanel(
                              app,
                              bindAddress: widget.bindAddress,
                              port: widget.port,
                            ),
                          );
                        }
                      },
                      child: const Text('重试'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Text('返回遥控器导入'),
                    ),
                  ],
                ),
              );
            }
            final service = _service;
            if (service == null) {
              return const Center(child: Text('手机协助未启动'));
            }
            return TvAssistPanel(
              state: _host.state,
              pairing: _host.pairing,
              // 二维码必须是 B 的真实入口（HTTP 地址 + fragment secret）；
              // contract 的 misatv:// 只是演示格式，手机页无法使用。
              qrPayload: _host.qrEntryUrl,
              pending: _host.pending,
              verifyCode: _host.verifyCode,
              tv: true,
              qrBuilder: (payload) => Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(
                  data: payload,
                  version: QrVersions.auto,
                  size: 220,
                  backgroundColor: Colors.white,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                ),
              ),
              onRefresh: _host.refreshPairing,
              onCancel: _host.cancelPairing,
              onApprove: _host.approve,
              onReject: _host.reject,
              // 结束连接只作废当前会话与令牌，保留监听：手机能收到
              // “已结束”提示，电视也能直接刷新二维码再次配对。
              onEnd: _host.endSession,
              onBack: () async => Navigator.of(context).maybePop(),
            );
          },
        ),
      ),
    );
  }
}

/// 顶层状态条：已连接且配对面板不在前台时显示，提示电视仍在被手机控制。
///
/// 单个可聚焦按钮——遥控器按一次即结束协助；不提供手机代为确认的入口。
class TvAssistControlBanner extends StatelessWidget {
  const TvAssistControlBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: TvAssistSessionHost.instance.revision,
      builder: (context, _, _) {
        final host = TvAssistSessionHost.instance;
        if (!host.isConnected || host.panelOpen) {
          return const SizedBox.shrink();
        }
        final phone = host.state.phoneLabel;
        return Positioned(
          top: 12,
          right: 12,
          child: SafeArea(
            child: Material(
              key: const Key('tv-assist-status-banner'),
              color: Theme.of(context).colorScheme.secondaryContainer,
              elevation: 6,
              borderRadius: BorderRadius.circular(22),
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: () => unawaited(host.endSession()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.phone_android_rounded, size: 18),
                      const SizedBox(width: 8),
                      Text(
                        phone.isEmpty ? '手机协助中' : '手机协助中 · $phone',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '结束',
                        key: const Key('tv-assist-status-end'),
                        style: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 供测试与页面外入口使用的当前会话状态（只读）。
TvAssistSessionState tvAssistSessionSnapshot() =>
    TvAssistSessionHost.instance.state;
