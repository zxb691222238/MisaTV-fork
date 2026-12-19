// MISA-06-02 A1：比配对页面更长寿命的手机协助会话宿主（A 独占）。
//
// 目标：
//   · 扫码/短码配对、手机遥控与订阅预览不再由页面持有，页面退出不会断开
//     已确认的连接；搜索跳到别的页面后仍能用同一会话暂停/继续/切集。
//   · 配对尚未完成时退出面板立即停止；已连接时保留监听，由顶层状态条
//     提供电视本机一键结束。
//   · 当前成员、权限与页面上下文每次动作重新判定；敏感本机确认层打开时，
//     手机的方向、确认、返回与连发按键全部拒绝。
//   · 直播、EPG、字幕与播放推送都先在本机预览并确认，拒绝不覆盖旧配置。
//   · 档案切换、网络变化、应用退出、启动未完成即退出都会释放会话与端口。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/site_config.dart';
import '../../models/tv_assist_contract.dart';
import '../../models/viewer_identity.dart';
import '../../models/vod.dart';
import '../../state/app_state.dart';
import '../../ui/raw_play.dart';
import '../live/epg.dart';
import '../playback/tv_assist_action_router.dart';
import '../subtitle/subtitle_text.dart';
import '../tv_assist/tv_assist_service.dart';
import '../tv_assist/tv_assist_types.dart';
import 'tv_assist_local_confirm_guard.dart';

/// 手机协助会话宿主（进程内单例）。
class TvAssistSessionHost {
  TvAssistSessionHost._();

  static final TvAssistSessionHost instance = TvAssistSessionHost._();

  /// 状态/待确认/连接变化的版本号；页面与顶层状态条监听它重建。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  TvAssistService? _service;
  AppState? _app;
  StreamSubscription<TvAssistSessionState>? _sub;
  List<TvAssistPairRequest> _pending = const <TvAssistPairRequest>[];
  String _error = '';
  bool _starting = false;
  bool _panelOpen = false;
  bool _stopWhenStarted = false;
  bool _sensitiveOpen = false;
  bool _previewing = false;
  bool _presentingOperation = false;
  String _presentedOperationId = '';
  TvAssistLiveCandidate? _pendingLive;
  TvAssistEpgCandidate? _pendingEpg;
  TvAssistPlaybackPush? _pendingPush;
  String _pendingSubtitleContextId = '';
  bool _disposed = false;
  String _memberIdAtStart = '';
  String _profileIdAtStart = '';
  Timer? _networkWatch;
  int _revisionGeneration = 0;

  // ---- MISA-07-01：异步预览/确认与会话、请求、档案、目标绑定 ----

  /// 当前本地预览/确认所绑定的连接与档案；换机、断开、超时、切档后失效。
  _HostBinding? _activeOperationBinding;

  /// 当前打开的本地确认框是否因绑定失效被宿主主动关闭（而非用户取消）。
  bool _confirmInvalidated = false;

  /// 关闭当前本地确认框的回调（只关闭自己的确认层，不误退播放器）。
  void Function()? _activeConfirmDismiss;

  /// 当前正在确认的订阅导入请求编号；只允许最新一次导入请求落盘。
  String _activeImportRequestId = '';

  /// EPG 确认/应用期间绑定的直播源目标（名称+地址+激活键）。
  _EpgTargetSnapshot? _epgGuardTarget;
  _EpgTargetSnapshot? _pendingEpgTarget;

  /// 手机页资源只读一次；重复打开面板不必再等 AssetBundle。
  static Map<String, String>? _cachedAssets;

  /// 仅测试：缩短“等待播放器起播反馈”的窗口，避免真实等待 4 秒。
  @visibleForTesting
  Duration debugPushStartWait = const Duration(seconds: 4);

  /// 仅测试：替换真实播放器打开动作（模拟已打开、失败或延迟起播）。
  @visibleForTesting
  Future<void> Function(BuildContext context, TvAssistPlaybackPush push)?
  debugPlaybackPushOpener;

  bool get isStarting => _starting;
  bool get hasError => _error.isNotEmpty;
  String get error => _error;
  bool get panelOpen => _panelOpen;

  /// 是否存在已确认的手机连接（顶层状态条据此显示）。
  bool get isConnected =>
      _service?.state.phase == TvAssistPhase.connected && !_disposed;

  TvAssistService? get service => _service;

  TvAssistSessionState get state =>
      _service?.state ?? const TvAssistSessionState(phase: TvAssistPhase.off);

  TvAssistPairingInfo? get pairing => _service?.pairing;

  String get qrEntryUrl => _service?.qrEntryUrl ?? '';

  List<TvAssistPairRequest> get pending => _pending;

  String get verifyCode {
    for (final request in _pending) {
      if (request.verifyCode.isNotEmpty) return request.verifyCode;
    }
    return '';
  }

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 打开配对面板：首次启动监听；已连接时直接复用同一服务，不重复监听。
  Future<void> openPanel(
    AppState app, {
    InternetAddress? bindAddress,
    int? port,
  }) async {
    if (_disposed) return;
    _attach(app);
    _panelOpen = true;
    _emit();
    final service = _service;
    if (service != null && service.running) {
      await _refreshPending();
      return;
    }
    if (_starting) return;
    _starting = true;
    _error = '';
    _emit();
    try {
      final assets = await _loadAssets().timeout(
        const Duration(seconds: 5),
        onTimeout: () => const <String, String>{},
      );
      final instance =
          service ??
          TvAssistService(
            currentMemberIdProvider: () => _app?.activeViewerId.value ?? '',
            memberAllowedProvider: _memberAllowed,
            allowsActionProvider: _allowsAction,
            targetAvailableProvider: _targetAvailable,
            localConfirmRequiredProvider: () =>
                _sensitiveOpen || TvAssistLocalConfirmGuard.blocked,
            hasSubscriptionProvider: _hasSubscription,
            defaultPort: port ?? 19880,
          );
      instance.setActionHandler(_handleAction);
      if (_service == null) {
        _service = instance;
        _sub = instance.states.listen((_) {
          _emit();
          unawaited(_refreshPending());
          _maybePresentPendingOperation();
          _checkGuards();
        });
      }
      _memberIdAtStart = app.activeViewerId.value;
      _profileIdAtStart = app.activeProfileId ?? '';
      await instance.start(
        memberId: app.activeViewerId.value,
        tvName: app.syncDeviceName,
        assetReader: (name) => assets[name] ?? '',
        bindAddress: bindAddress,
        port: port,
      );
      _startNetworkWatch();
    } catch (error) {
      _error = '手机协助启动失败：$error';
    } finally {
      _starting = false;
      _emit();
      if (_stopWhenStarted) {
        _stopWhenStarted = false;
        await stop(reason: 'panelClosed');
      }
    }
    await _refreshPending();
  }

  /// 面板退出：配对未完成（含启动中）立即停止；已连接保留会话与监听。
  void closePanel() {
    _panelOpen = false;
    _emit();
    if (_starting) {
      _stopWhenStarted = true;
      return;
    }
    final service = _service;
    if (service == null) return;
    if (service.state.phase == TvAssistPhase.connected) return;
    unawaited(stop(reason: 'panelClosed'));
  }

  /// 明确结束协助（电视本机一键结束或面板按钮）：作废连接，面板不在时释放监听。
  Future<void> endSession() async {
    final service = _service;
    if (service == null) return;
    _invalidateActiveConfirm();
    await service.revokeSession(reason: 'tvEnd');
    _emit();
    if (!_panelOpen) await stop(reason: 'tvExit');
  }

  /// 停止监听并作废全部配对/会话；保留服务实例以便下次重新启动。
  Future<void> stop({String reason = 'panelClosed'}) async {
    _invalidateActiveConfirm();
    _networkWatch?.cancel();
    _networkWatch = null;
    _pending = const <TvAssistPairRequest>[];
    _error = '';
    final service = _service;
    if (service != null) {
      try {
        await service.stop(reason: reason);
      } catch (_) {}
    }
    _emit();
  }

  Future<void> refreshPairing() async {
    final service = _service;
    if (service == null) return;
    if (!service.running) {
      final app = _app;
      if (app == null) return;
      await openPanel(app);
      return;
    }
    await service.refreshPairing();
    await _refreshPending();
  }

  Future<void> cancelPairing() async {
    await _service?.stop(reason: 'tvCancel');
    _pending = const <TvAssistPairRequest>[];
    _emit();
  }

  Future<void> approve(String requestId) async {
    await _service?.approve(requestId);
    await _refreshPending();
  }

  Future<void> reject(String requestId) async {
    await _service?.reject(requestId);
    await _refreshPending();
  }

  /// 应用退出/测试收尾：释放端口、订阅与定时器。
  Future<void> shutdown() async {
    _invalidateActiveConfirm();
    _panelOpen = false;
    _networkWatch?.cancel();
    _networkWatch = null;
    _detach();
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    final service = _service;
    _service = null;
    _pending = const <TvAssistPairRequest>[];
    if (service != null) {
      try {
        await service.dispose();
      } catch (_) {}
    }
    _disposed = true;
    _emit();
  }

  /// 仅测试：回到未启动状态，可再次 openPanel。
  Future<void> debugResetForTest() async {
    await shutdown();
    _disposed = false;
    _starting = false;
    _stopWhenStarted = false;
    _sensitiveOpen = false;
    _previewing = false;
    _error = '';
    _memberIdAtStart = '';
    _profileIdAtStart = '';
    _activeOperationBinding = null;
    _activeConfirmDismiss = null;
    _confirmInvalidated = false;
    _activeImportRequestId = '';
    _epgGuardTarget = null;
    _pendingEpgTarget = null;
    debugPushStartWait = const Duration(seconds: 4);
    debugPlaybackPushOpener = null;
    TvAssistLocalConfirmGuard.resetForTest();
    _emit();
  }

  void _attach(AppState app) {
    if (identical(_app, app)) return;
    _detach();
    _app = app;
    app.addListener(_onAppChanged);
  }

  void _detach() {
    _app?.removeListener(_onAppChanged);
    _app = null;
  }

  void _onAppChanged() {
    final app = _app;
    final service = _service;
    if (app == null || service == null) return;
    final member = app.activeViewerId.value;
    final profile = app.activeProfileId ?? '';
    if (_memberIdAtStart.isNotEmpty && member != _memberIdAtStart) {
      _memberIdAtStart = member;
      _profileIdAtStart = profile;
      service.notifyContextChanged(reason: 'memberChanged');
      _pending = const <TvAssistPairRequest>[];
      _emit();
    } else if (profile != _profileIdAtStart) {
      // 订阅档案切换：旧档案上的预览/确认立即失效（不误伤正常遥控）。
      _profileIdAtStart = profile;
    }
    _checkGuards();
  }

  bool _memberAllowed() {
    final app = _app;
    if (app == null) return false;
    if (app.activeViewerId.value.isEmpty) return false;
    return app.activeViewerMember != null;
  }

  /// 只按当前档案权限判断动作（不含宿主内部的预览/敏感层忙状态）。
  bool _memberAllowsAction(TvAssistAction action) {
    final app = _app;
    final member = app?.activeViewerMember;
    if (app == null || member == null || app.activeViewerId.value.isEmpty) {
      return false;
    }
    switch (action) {
      case TvAssistAction.search:
        return member.allowSearch;
      case TvAssistAction.submitImport:
      case TvAssistAction.submitLive:
      case TvAssistAction.submitEpg:
      case TvAssistAction.pushPlayback:
        // 配置变更与任意地址推送不能被儿童档案绕过；家长验证只能在本机完成。
        return member.kind != ViewerKind.child;
      case TvAssistAction.submitSubtitle:
        return true;
      default:
        return true;
    }
  }

  bool _allowsAction(TvAssistAction action) {
    if (_previewing) return false;
    if ((_sensitiveOpen || TvAssistLocalConfirmGuard.blocked) &&
        action != TvAssistAction.confirm) {
      // confirm 交给服务的本机确认检查返回 targetUnavailable；
      // 其余按键（方向/返回/连发）在敏感层打开时一律不派发。
      return false;
    }
    return _memberAllowsAction(action);
  }

  // ---------------------------------------------------------------------------
  // 07-01：本地确认与会话/请求/档案/目标绑定
  // ---------------------------------------------------------------------------

  _HostBinding? _captureBinding(TvAssistAction action) {
    final service = _service;
    final app = _app;
    if (_disposed || service == null || app == null || !service.running) {
      return null;
    }
    if (service.state.phase != TvAssistPhase.connected) return null;
    return _HostBinding(
      epoch: service.sessionEpoch,
      memberId: app.activeViewerId.value,
      profileId: app.activeProfileId ?? '',
      action: action,
    );
  }

  bool _bindingValid(_HostBinding binding) {
    if (_disposed) return false;
    final service = _service;
    final app = _app;
    if (service == null || app == null || !service.running) return false;
    if (service.sessionEpoch != binding.epoch) return false;
    if (service.state.phase != TvAssistPhase.connected) return false;
    if (app.activeViewerId.value != binding.memberId) return false;
    if ((app.activeProfileId ?? '') != binding.profileId) return false;
    if (!_memberAllowed()) return false;
    return _memberAllowsAction(binding.action);
  }

  bool _epgTargetStillActive(AppState app, _EpgTargetSnapshot target) {
    final live = app.activeLive;
    if (live == null) return false;
    return app.liveKeyOf(live) == target.key &&
        live.url == target.url &&
        live.name == target.name;
  }

  /// 状态流或 AppState 变化时复核：绑定失效或 EPG 目标变更时关闭旧确认。
  void _checkGuards() {
    final binding = _activeOperationBinding;
    if (binding != null && !_bindingValid(binding)) {
      _invalidateActiveConfirm();
    }
    final epgTarget = _epgGuardTarget;
    if (epgTarget != null) {
      final app = _app;
      if (app == null || !_epgTargetStillActive(app, epgTarget)) {
        final service = _service;
        final op = service?.pendingOperation;
        if (op != null && op.action == TvAssistAction.submitEpg) {
          service?.rejectOperation(op.requestId, message: '直播源已切换，请重新提交节目单');
        }
        if (_activeOperationBinding?.action == TvAssistAction.submitEpg) {
          _invalidateActiveConfirm();
        }
      }
    }
  }

  /// 关闭当前本地确认框并标记为“绑定失效”，让等待方不落盘/不执行。
  void _invalidateActiveConfirm() {
    final dismiss = _activeConfirmDismiss;
    if (dismiss == null) return;
    _confirmInvalidated = true;
    try {
      dismiss();
    } catch (_) {}
  }

  bool _targetAvailable(TvAssistAction action) => switch (action) {
    TvAssistAction.pause ||
    TvAssistAction.resume ||
    TvAssistAction.volumeUp ||
    TvAssistAction.volumeDown ||
    TvAssistAction.previousEpisode ||
    TvAssistAction.nextEpisode => TvAssistActionRouter.hasTarget,
    TvAssistAction.submitSubtitle =>
      TvAssistActionRouter.mediaTarget?.assistCanAcceptSubtitle == true,
    _ => true,
  };

  void _startNetworkWatch() {
    _networkWatch?.cancel();
    _networkWatch = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(_checkNetwork());
    });
  }

  Future<void> _checkNetwork() async {
    final service = _service;
    if (service == null || !service.running) return;
    final host = Uri.tryParse(service.pairingUrl)?.host ?? '';
    if (host.isEmpty || host == '127.0.0.1' || host == '::1') return;
    try {
      final interfaces = await NetworkInterface.list(
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      final present = interfaces.any(
        (entry) => entry.addresses.any((address) => address.address == host),
      );
      if (present) return;
      service.notifyContextChanged(reason: 'networkChanged');
      _pending = const <TvAssistPairRequest>[];
      _emit();
      if (!_panelOpen) await stop(reason: 'networkChanged');
    } catch (_) {
      // 枚举失败不误判网络变化，下一轮再检查。
    }
  }

  Future<Map<String, String>> _loadAssets() async {
    final cached = _cachedAssets;
    if (cached != null && cached.isNotEmpty) return cached;
    final out = <String, String>{};
    try {
      out['index.html'] = await rootBundle.loadString(
        'assets/tv_assist/index.html',
      );
      out['app.css'] = await rootBundle.loadString('assets/tv_assist/app.css');
      out['phone.js'] = await rootBundle.loadString(
        'assets/tv_assist/phone.js',
      );
    } catch (_) {}
    if (out.isNotEmpty) _cachedAssets = Map<String, String>.unmodifiable(out);
    return out;
  }

  Future<void> _refreshPending() async {
    final service = _service;
    if (service == null) return;
    try {
      final list = await service.pendingRequests();
      _pending = list;
      _emit();
    } catch (_) {}
  }

  void _emit() {
    if (_disposed && _service == null) {
      // 关闭后仍允许最后一次状态刷新被界面读到。
    }
    revision.value = ++_revisionGeneration;
  }

  // ---------------------------------------------------------------------------
  // 动作分发
  // ---------------------------------------------------------------------------

  Future<TvAssistActionOutcome> _handleAction(
    TvAssistActionCommand command,
  ) async {
    final app = _app;
    if (app == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.internal,
        message: '电视尚未就绪',
      );
    }
    if (_sensitiveOpen || _previewing) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '电视正在等待本机确认，请用遥控器操作',
      );
    }
    switch (command.action) {
      case TvAssistAction.search:
        final query = command.query ?? '';
        if (query.isEmpty) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.invalidParams,
            message: '搜索词为空',
          );
        }
        if (!_allowsAction(TvAssistAction.search)) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.unauthorized,
            message: '当前档案已关闭搜索',
          );
        }
        app.requestSearch(query);
        return TvAssistActionOutcome.done(message: '已在电视打开搜索');
      case TvAssistAction.direction:
        final direction = command.direction;
        if (direction == null) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.invalidParams,
            message: '方向参数无效',
          );
        }
        final focus = FocusManager.instance.primaryFocus;
        if (focus == null || focus.context == null) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.targetUnavailable,
            message: '电视当前没有可用焦点',
          );
        }
        focus.focusInDirection(switch (direction) {
          TvAssistDirection.up => TraversalDirection.up,
          TvAssistDirection.down => TraversalDirection.down,
          TvAssistDirection.left => TraversalDirection.left,
          TvAssistDirection.right => TraversalDirection.right,
        });
        return TvAssistActionOutcome.done();
      case TvAssistAction.confirm:
        if (_sensitiveOpen || TvAssistLocalConfirmGuard.blocked) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.unauthorized,
            message: '需要电视遥控器确认',
          );
        }
        final focus = FocusManager.instance.primaryFocus;
        if (focus?.context == null) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.targetUnavailable,
            message: '电视当前没有可确认的焦点',
          );
        }
        try {
          Actions.invoke(focus!.context!, const ActivateIntent());
        } catch (_) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.targetUnavailable,
            message: '当前焦点不支持确认',
          );
        }
        return TvAssistActionOutcome.done();
      case TvAssistAction.back:
        if (_sensitiveOpen) {
          return TvAssistActionOutcome.reject(
            reason: TvAssistRejectReason.unauthorized,
            message: '需要先在电视上处理当前确认框',
          );
        }
        final navigator = appNavigatorKey.currentState;
        if (navigator != null && navigator.canPop()) {
          navigator.maybePop();
          return TvAssistActionOutcome.done(message: '已返回');
        }
        return TvAssistActionOutcome.reject(
          reason: TvAssistRejectReason.targetUnavailable,
          message: '已经在电视首页',
        );
      case TvAssistAction.submitImport:
        return _startImport(command);
      case TvAssistAction.submitLive:
        return _applyLive(command);
      case TvAssistAction.submitEpg:
        return _applyEpg(command);
      case TvAssistAction.submitSubtitle:
        return _applySubtitle(command);
      case TvAssistAction.pushPlayback:
        return _applyPlaybackPush(command);
      default:
        return TvAssistActionRouter.dispatch(command);
    }
  }

  // ---------------------------------------------------------------------------
  // 新内容：本机预览 + 本机确认
  // ---------------------------------------------------------------------------

  TvAssistActionOutcome _busyPreview() => TvAssistActionOutcome.reject(
    reason: TvAssistRejectReason.busy,
    retryable: true,
    message: '电视正在处理上一条预览',
  );

  TvAssistActionOutcome _startImport(TvAssistActionCommand command) {
    if (_previewing) return _busyPreview();
    final candidate = TvAssistImportCandidate.tryFromParams(command.params);
    if (candidate == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.invalidParams,
        message: '订阅地址为空或过长',
      );
    }
    final binding = _captureBinding(TvAssistAction.submitImport);
    if (binding == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.unauthorized,
        message: '连接已结束，订阅导入未开始',
      );
    }
    _previewing = true;
    _activeImportRequestId = command.requestId;
    _activeOperationBinding = binding;
    unawaited(
      _runImport(candidate, binding, command.requestId).whenComplete(() {
        _previewing = false;
        if (_activeImportRequestId == command.requestId) {
          _activeImportRequestId = '';
        }
        if (_activeOperationBinding?.action == TvAssistAction.submitImport) {
          _activeOperationBinding = null;
        }
        _emit();
      }),
    );
    return TvAssistActionOutcome.done(message: '已收到，请在电视上确认导入预览');
  }

  Future<void> _runImport(
    TvAssistImportCandidate candidate,
    _HostBinding binding,
    String requestId,
  ) async {
    final app = _app;
    if (app == null) return;
    // 预览、确认、写入都绑定同一有效会话、请求与档案；任一失效即撤销旧申请，
    // 关闭确认层，配置保持原值。
    bool stillValid() =>
        identical(app, _app) &&
        _bindingValid(binding) &&
        _activeImportRequestId == requestId;
    const invalidMessage = '手机连接或档案已变化，订阅导入已作废，原配置未改变';
    if (!stillValid()) {
      _toast(invalidMessage);
      return;
    }
    final ImportPreview preview;
    try {
      preview = await _withProgress(
        '电视正在读取订阅预览…',
        () => app.previewImportFromUrl(candidate.url),
      );
    } catch (error) {
      _toast('订阅预览失败：$error');
      return;
    }
    if (!stillValid()) {
      _toast(invalidMessage);
      return;
    }
    final confirmed = await _confirm(
      title: '确认导入订阅',
      details: [
        '来源：${candidate.displaySource}',
        '名称：${preview.name}',
        '点播源 ${preview.siteCount} · 直播源 ${preview.liveCount}',
        '新增 ${preview.added} · 更新 ${preview.changed} · 移除 ${preview.removed}',
        ...preview.warnings.take(3).map((warning) => '· $warning'),
        '需要电视遥控器确认；手机确认不能代替此步骤。',
      ],
      confirmLabel: '确认导入',
      binding: binding,
    );
    if (!confirmed) {
      _toast(
        _confirmInvalidated || !stillValid() ? invalidMessage : '已取消导入，原配置未改变',
      );
      return;
    }
    // 写入前最后复核：会话、请求、档案与权限必须仍与预览时一致。
    if (!stillValid()) {
      _toast(invalidMessage);
      return;
    }
    try {
      final outcome = await app.commitImportPreview(preview);
      if (!identical(app, _app)) return;
      _service?.notifyContextChanged(subscriptionChanged: true);
      _toast('订阅已导入：${outcome.profile.name} · ${outcome.siteCount} 个站点');
    } catch (error) {
      _toast('订阅导入失败：$error');
    }
  }

  // ---------------------------------------------------------------------------
  // B 的受限操作：服务端先进入待确认，电视预览后 approveOperation
  // ---------------------------------------------------------------------------

  bool _hasSubscription() {
    final app = _app;
    if (app == null) return false;
    final config = app.config;
    return (config != null && config.sites.isNotEmpty) || app.lives.isNotEmpty;
  }

  void _maybePresentPendingOperation() {
    if (_disposed) return;
    final service = _service;
    if (service == null) return;
    final op = service.pendingOperation;
    if (op == null) {
      if (_presentedOperationId.isNotEmpty) _presentedOperationId = '';
      return;
    }
    if (_presentedOperationId == op.requestId) return;
    _presentedOperationId = op.requestId;
    unawaited(_presentPendingOperation(op));
  }

  Future<void> _presentPendingOperation(TvAssistPendingOperation op) async {
    final service = _service;
    final app = _app;
    if (service == null || app == null) return;
    if (_previewing || _presentingOperation) {
      await service.rejectOperation(op.requestId, message: '电视正忙，请稍后重新提交');
      _presentedOperationId = '';
      return;
    }
    final binding = _captureBinding(op.action);
    if (binding == null) {
      await service.rejectOperation(op.requestId, message: '连接已结束，操作已失效');
      _presentedOperationId = '';
      return;
    }
    _presentingOperation = true;
    _activeOperationBinding = binding;
    _emit();
    try {
      switch (op.action) {
        case TvAssistAction.submitLive:
          await _presentLiveOperation(op, binding);
        case TvAssistAction.submitEpg:
          await _presentEpgOperation(op, binding);
        case TvAssistAction.submitSubtitle:
          await _presentSubtitleOperation(op, binding);
        case TvAssistAction.pushPlayback:
          await _presentPushOperation(op, binding);
        default:
          await service.rejectOperation(op.requestId, message: '当前电视版本不支持该操作');
      }
    } finally {
      _presentingOperation = false;
      _activeOperationBinding = null;
      _epgGuardTarget = null;
      _pendingEpgTarget = null;
      _pendingLive = null;
      _pendingEpg = null;
      _pendingPush = null;
      _pendingSubtitleContextId = '';
      _emit();
    }
  }

  Future<void> _presentLiveOperation(
    TvAssistPendingOperation op,
    _HostBinding binding,
  ) async {
    final service = _service;
    final app = _app;
    if (service == null || app == null) return;
    final candidate = op.live;
    if (candidate == null) {
      await service.rejectOperation(op.requestId, message: '直播地址无效');
      return;
    }
    final name = candidate.name.trim().isEmpty
        ? (Uri.tryParse(candidate.url)?.host ?? '手机直播源')
        : candidate.name.trim();
    final bean = LiveBean(name: name, api: '', type: '0', url: candidate.url);
    final int groupCount;
    final int channelCount;
    try {
      final groups = await _withProgress(
        '电视正在读取直播源预览…',
        () => app.liveService.load(
          bean,
          sites: app.config?.sites ?? const <SourceBean>[],
          headerRules: app.liveHeaderRules,
        ),
      );
      groupCount = groups.length;
      channelCount = groups.fold<int>(
        0,
        (sum, group) => sum + group.channels.length,
      );
    } catch (error) {
      await service.rejectOperation(op.requestId, message: '直播源预览失败，未修改配置');
      _toast('直播源预览失败：$error');
      return;
    }
    if (!_bindingValid(binding)) {
      await service.rejectOperation(op.requestId, message: '连接已变化，操作未生效');
      return;
    }
    if (channelCount <= 0) {
      await service.rejectOperation(op.requestId, message: '没有解析到频道');
      _toast('直播源没有解析到频道，未修改配置');
      return;
    }
    final conflict = app.localLives.any((entry) => entry.name == name);
    final confirmed = await _confirm(
      title: conflict ? '确认替换直播源' : '确认新增直播源',
      details: [
        '来源：${candidate.displaySource}',
        '名称：$name',
        '分组 $groupCount · 频道 $channelCount',
        conflict ? '将替换同名本地直播源；取消会保留原配置。' : '将新增为本地直播源；取消不会修改配置。',
        '需要电视遥控器确认；手机确认不能代替此步骤。',
      ],
      confirmLabel: conflict ? '替换直播源' : '新增直播源',
      binding: binding,
    );
    if (!confirmed) {
      final invalid = _confirmInvalidated || !_bindingValid(binding);
      await service.rejectOperation(
        op.requestId,
        message: invalid ? '连接或档案已变化，操作已取消' : '电视已取消该操作',
      );
      _toast(invalid ? '连接或档案已变化，直播配置未改变' : '已取消，直播配置未改变');
      return;
    }
    if (!_bindingValid(binding)) {
      await service.rejectOperation(op.requestId, message: '连接或档案已变化，操作未生效');
      _toast('连接或档案已变化，直播配置未改变');
      return;
    }
    _pendingLive = candidate;
    final receipt = await service.approveOperation(op.requestId);
    _showOperationReceipt(receipt, '直播源已更新：$name');
  }

  Future<void> _presentEpgOperation(
    TvAssistPendingOperation op,
    _HostBinding binding,
  ) async {
    final service = _service;
    final app = _app;
    if (service == null || app == null) return;
    final candidate = op.epg;
    final live = app.activeLive;
    if (candidate == null || live == null) {
      await service.rejectOperation(
        op.requestId,
        message: live == null ? '当前没有直播源' : 'EPG 地址无效',
      );
      return;
    }
    // 绑定用户此刻看到并确认的直播源：名称相同但来源不同、列表重排后激活源
    // 变化、切换直播源，都必须在确认前/应用前重新预览，不能写到别的频道源。
    final target = _EpgTargetSnapshot(
      key: app.liveKeyOf(live),
      name: live.name,
      url: live.url,
    );
    _epgGuardTarget = target;
    final ParsedXmltv parsed;
    try {
      parsed = await _withProgress('电视正在读取节目单预览…', () async {
        final response = await app.http.getText(
          candidate.url,
          timeout: const Duration(seconds: 20),
        );
        final doc = parseXmltv(response.body);
        if (doc.programmes.isEmpty && doc.channels.isEmpty) {
          throw const FormatException('不是有效的 XMLTV 节目单');
        }
        return doc;
      });
    } catch (error) {
      await service.rejectOperation(op.requestId, message: '节目单预览失败，未修改配置');
      _toast('EPG 预览失败：$error');
      return;
    }
    if (!_bindingValid(binding) || !_epgTargetStillActive(app, target)) {
      final targetChanged = !_epgTargetStillActive(app, target);
      await service.rejectOperation(
        op.requestId,
        message: targetChanged ? '直播源已切换，请重新提交节目单' : '连接已变化，操作未生效',
      );
      _toast(targetChanged ? '直播源已切换，节目单未绑定' : '连接已变化，节目单未绑定');
      return;
    }
    final hasOld = live.epg.trim().isNotEmpty;
    final confirmed = await _confirm(
      title: hasOld ? '确认替换节目单' : '确认绑定节目单',
      details: [
        '来源：${Uri.tryParse(candidate.url)?.host ?? '未识别的节目单地址'}',
        '直播源：${live.name}',
        '频道 ${parsed.channels.length} · 节目 ${parsed.programmes.length}',
        hasOld ? '将替换当前节目单；取消会保留原节目单。' : '将绑定到当前直播源；取消不会修改配置。',
        '需要电视遥控器确认；手机确认不能代替此步骤。',
      ],
      confirmLabel: hasOld ? '替换节目单' : '绑定节目单',
      binding: binding,
    );
    if (!confirmed) {
      final invalid = _confirmInvalidated || !_bindingValid(binding);
      final targetChanged = !_epgTargetStillActive(app, target);
      await service.rejectOperation(
        op.requestId,
        message: targetChanged
            ? '直播源已切换，请重新提交节目单'
            : (invalid ? '连接或档案已变化，操作已取消' : '电视已取消该操作'),
      );
      _toast(
        targetChanged
            ? '直播源已切换，节目单未绑定'
            : (invalid ? '连接或档案已变化，节目单未改变' : '已取消，节目单未改变'),
      );
      return;
    }
    if (!_bindingValid(binding) || !_epgTargetStillActive(app, target)) {
      final targetChanged = !_epgTargetStillActive(app, target);
      await service.rejectOperation(
        op.requestId,
        message: targetChanged ? '直播源已切换，请重新提交节目单' : '连接或档案已变化，操作未生效',
      );
      _toast(targetChanged ? '直播源已切换，节目单未绑定' : '连接或档案已变化，节目单未绑定');
      return;
    }
    _pendingEpg = candidate;
    _pendingEpgTarget = target;
    final receipt = await service.approveOperation(op.requestId);
    _showOperationReceipt(receipt, '节目单已绑定：${live.name}');
  }

  Future<void> _presentSubtitleOperation(
    TvAssistPendingOperation op,
    _HostBinding binding,
  ) async {
    final service = _service;
    final app = _app;
    if (service == null || app == null) return;
    final target = TvAssistActionRouter.mediaTarget;
    if (target == null || !target.assistCanAcceptSubtitle) {
      await service.rejectOperation(op.requestId, message: '当前没有可接收字幕的视频');
      _toast('当前没有可接收字幕的视频');
      return;
    }
    final contextId = target.assistMediaContextId;
    final label = target.assistMediaLabel;
    final kb = (op.subtitleBytes / 1024).ceil();
    final confirmed = await _confirm(
      title: '确认使用手机字幕',
      details: [
        '文件：${op.subtitleName.isEmpty ? '手机字幕' : op.subtitleName}'
            '（约 $kb KB）',
        if (op.subtitlePreview.isNotEmpty) '预览：${op.subtitlePreview}',
        '当前视频：$label',
        '只应用于当前视频与剧集；切集后自动移除，不写入字幕记忆。',
        '需要电视遥控器确认；手机确认不能代替此步骤。',
      ],
      confirmLabel: '使用字幕',
      binding: binding,
    );
    if (!confirmed) {
      final invalid = _confirmInvalidated || !_bindingValid(binding);
      await service.rejectOperation(
        op.requestId,
        message: invalid ? '连接或档案已变化，操作已取消' : '电视已取消该操作',
      );
      _toast(invalid ? '连接或档案已变化，字幕未应用' : '已取消，字幕未应用');
      return;
    }
    if (!_bindingValid(binding)) {
      await service.rejectOperation(op.requestId, message: '连接或档案已变化，操作未生效');
      _toast('连接或档案已变化，字幕未应用');
      return;
    }
    _pendingSubtitleContextId = contextId;
    final receipt = await service.approveOperation(op.requestId);
    _showOperationReceipt(receipt, '字幕已应用');
  }

  Future<void> _presentPushOperation(
    TvAssistPendingOperation op,
    _HostBinding binding,
  ) async {
    final service = _service;
    final app = _app;
    if (service == null || app == null) return;
    final push = op.playback;
    if (push == null) {
      await service.rejectOperation(op.requestId, message: '播放地址无效');
      return;
    }
    final playing = app.isPlayingSomething || TvAssistActionRouter.hasTarget;
    final uri = Uri.tryParse(push.url);
    final position = push.positionMs > 0
        ? '从 ${Duration(milliseconds: push.positionMs).inMinutes} 分 '
              '${Duration(milliseconds: push.positionMs).inSeconds % 60} 秒开始'
        : '从头播放';
    final confirmed = await _confirm(
      title: '确认播放手机推送',
      details: [
        '标题：${push.title}',
        if (push.episodeName.isNotEmpty) '剧集：${push.episodeName}',
        '地址：${uri?.scheme ?? ''}://${uri?.host ?? ''}',
        position,
        if (playing) '将中断电视上正在播放的内容。',
        '需要电视遥控器确认；手机确认不能代替此步骤。',
      ],
      confirmLabel: '开始播放',
      binding: binding,
    );
    if (!confirmed) {
      final invalid = _confirmInvalidated || !_bindingValid(binding);
      await service.rejectOperation(
        op.requestId,
        message: invalid ? '连接或档案已变化，操作已取消' : '电视已取消该操作',
      );
      _toast(invalid ? '连接或档案已变化，当前播放未改变' : '已取消，当前播放未改变');
      return;
    }
    if (!_bindingValid(binding)) {
      await service.rejectOperation(op.requestId, message: '连接或档案已变化，操作未生效');
      _toast('连接或档案已变化，当前播放未改变');
      return;
    }
    _pendingPush = push;
    final receipt = await service.approveOperation(op.requestId);
    _showOperationReceipt(receipt, '电视已接收播放请求');
  }

  void _showOperationReceipt(
    TvAssistOperationReceipt? receipt,
    String fallback,
  ) {
    if (receipt == null) {
      _toast('操作已过期或已失效，未执行');
      return;
    }
    if (receipt.ok) {
      _toast(receipt.message.isNotEmpty ? receipt.message : fallback);
      return;
    }
    _toast(receipt.message.isNotEmpty ? receipt.message : '电视已拒绝该操作');
  }

  // ---------------------------------------------------------------------------
  // 已获电视批准的受限操作：只执行，不再弹第二个确认框
  // ---------------------------------------------------------------------------

  Future<TvAssistActionOutcome> _applyLive(
    TvAssistActionCommand command,
  ) async {
    final app = _app;
    final candidate =
        _pendingLive ?? TvAssistLiveCandidate.tryFromParams(command.params);
    if (app == null || candidate == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.internal,
        message: '直播预览已失效，未应用',
      );
    }
    final name = candidate.name.trim().isEmpty
        ? (Uri.tryParse(candidate.url)?.host ?? '手机直播源')
        : candidate.name.trim();
    try {
      await app.upsertLocalLive(
        LiveBean(name: name, api: '', type: '0', url: candidate.url),
        activate: true,
      );
      _service?.notifyContextChanged(subscriptionChanged: true);
      return TvAssistActionOutcome.done(message: '直播源已更新：$name');
    } catch (error) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.internal,
        message: '直播源保存失败：$error',
      );
    }
  }

  Future<TvAssistActionOutcome> _applyEpg(TvAssistActionCommand command) async {
    final app = _app;
    final candidate =
        _pendingEpg ?? TvAssistEpgCandidate.tryFromParams(command.params);
    final target = _pendingEpgTarget;
    if (app == null || candidate == null || target == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.internal,
        message: '节目单预览已失效，未应用',
      );
    }
    // 应用前再次核对目标：必须仍是预览时确认的那条激活直播源。
    if (!_epgTargetStillActive(app, target)) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '直播源已变化，请重新预览节目单',
      );
    }
    final index = app.activeLiveIndex;
    if (index < 0 || index >= app.lives.length) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '当前没有直播源',
      );
    }
    final current = app.lives[index];
    if (app.liveKeyOf(current) != target.key || current.url != target.url) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '直播源已变化，请重新预览节目单',
      );
    }
    final updated = LiveBean(
      name: current.name,
      api: current.api,
      type: current.type,
      url: current.url,
      jar: current.jar,
      ext: current.ext,
      epg: candidate.url,
      playerType: current.playerType,
      timeZone: current.timeZone,
      timeout: current.timeout,
      header: current.header,
      ua: current.ua,
      core: current.core,
    );
    try {
      final ok = await app.updateLiveSource(index, updated);
      if (!ok) {
        return TvAssistActionOutcome.reject(
          reason: TvAssistRejectReason.internal,
          message: '节目单保存失败，原配置未改变',
        );
      }
      _service?.notifyContextChanged(subscriptionChanged: true);
      return TvAssistActionOutcome.done(message: '节目单已绑定：${current.name}');
    } catch (error) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.internal,
        message: '节目单保存失败：$error',
      );
    }
  }

  Future<TvAssistActionOutcome> _applySubtitle(
    TvAssistActionCommand command,
  ) async {
    final candidate = TvAssistSubtitleCandidate.tryFromParams(command.params);
    if (candidate == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.invalidParams,
        message: '字幕内容为空或格式不受支持',
      );
    }
    final target = TvAssistActionRouter.mediaTarget;
    if (target == null || !target.assistCanAcceptSubtitle) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '当前没有可接收字幕的视频',
      );
    }
    if (_pendingSubtitleContextId.isNotEmpty &&
        target.assistMediaContextId != _pendingSubtitleContextId) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '播放已切换，字幕未应用',
      );
    }
    final cues = parseSubtitleFile(candidate.name, candidate.content);
    if (cues.isEmpty) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.invalidParams,
        message: '字幕解析为空，未应用',
      );
    }
    return target.assistApplySubtitle(
      name: candidate.name,
      content: candidate.content,
    );
  }

  Future<TvAssistActionOutcome> _applyPlaybackPush(
    TvAssistActionCommand command,
  ) async {
    final app = _app;
    final push =
        _pendingPush ?? TvAssistPlaybackPush.tryFromParams(command.params);
    final requestId = command.requestId;
    if (app == null || push == null) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.internal,
        message: '播放推送已失效，未执行',
      );
    }
    final context =
        appNavigatorKey.currentState?.overlay?.context ??
        appNavigatorKey.currentContext;
    if (context == null || !context.mounted) {
      return TvAssistActionOutcome.reject(
        reason: TvAssistRejectReason.targetUnavailable,
        message: '电视界面未就绪',
      );
    }
    // 先登记等待播放器的真实起播/失败反馈；openRawPlayback 只是把播放器
    // 页面推入/交给外部播放器，调用发出本身不等于已起播。
    final waitFuture = TvAssistActionRouter.beginPushWait(requestId);
    try {
      final opener = debugPlaybackPushOpener;
      final Future<void> openFuture = opener != null
          ? opener(context, push)
          : openRawPlayback(
              context,
              title: push.title,
              subtitle: push.episodeName.isNotEmpty ? push.episodeName : '手机推送',
              episodes: [
                Episode(
                  name: push.episodeName.isNotEmpty
                      ? push.episodeName
                      : push.title,
                  url: push.url,
                ),
              ],
              startPositionMs: push.positionMs,
              sourceKey: 'tvassist',
              flag: '手机推送',
            );
      unawaited(
        openFuture.catchError((Object error, StackTrace _) {
          TvAssistActionRouter.reportPushFailed(
            requestId: requestId,
            code: 'openFailed',
          );
        }),
      );
    } catch (_) {
      TvAssistActionRouter.reportPushFailed(
        requestId: requestId,
        code: 'openFailed',
      );
    }
    TvAssistPushSignal? signal;
    try {
      // 在服务单次动作超时（8s）内等待真实起播反馈；等不到只回“已接收”。
      signal = await waitFuture.timeout(debugPushStartWait);
    } on TimeoutException {
      signal = null;
    } catch (_) {
      signal = const TvAssistPushSignal.failed();
    }
    if (signal == null) {
      // 尚未确认起播：回执 accepted/opening，后续反馈到达时更新同一回执。
      unawaited(_watchPushSignal(waitFuture, requestId, push.title));
      return TvAssistOperationResult.accepted(
        message: '电视已接收，正在打开播放器',
        payload: const <String, dynamic>{
          'pushStatus': TvAssistPushStatus.opening,
          'started': false,
        },
      );
    }
    TvAssistActionRouter.endPushWait(requestId);
    if (signal.started) {
      return TvAssistOperationResult.applied(
        message: '已开始播放：${push.title}',
        payload: const <String, dynamic>{
          'pushStatus': TvAssistPushStatus.started,
          'started': true,
        },
      );
    }
    return TvAssistOperationResult(
      executed: false,
      reason: TvAssistRejectReason.internal,
      retryable: true,
      message: '播放器未能开始播放，当前播放未改变',
      payload: <String, dynamic>{
        'pushStatus': TvAssistPushStatus.failed,
        'started': false,
        'failureCode': signal.failureCode,
      },
    );
  }

  /// accepted 回执之后继续等待播放器反馈：起播→applied，失败→rejected；
  /// 30 秒仍无反馈则保留 accepted（已接收、尚未确认起播），不虚报成功。
  Future<void> _watchPushSignal(
    Future<TvAssistPushSignal> waitFuture,
    String requestId,
    String title,
  ) async {
    TvAssistPushSignal signal;
    try {
      signal = await waitFuture.timeout(const Duration(seconds: 30));
    } catch (_) {
      TvAssistActionRouter.endPushWait(requestId);
      return;
    }
    TvAssistActionRouter.endPushWait(requestId);
    final service = _service;
    if (service == null) return;
    if (signal.started) {
      service.updateOperationReceipt(
        requestId,
        ok: true,
        result: TvAssistResult.applied,
        message: '已开始播放：$title',
        payload: const <String, dynamic>{
          'pushStatus': TvAssistPushStatus.started,
          'started': true,
        },
      );
    } else {
      service.updateOperationReceipt(
        requestId,
        ok: false,
        result: TvAssistResult.rejected,
        reason: TvAssistRejectReason.internal,
        retryable: true,
        message: '播放器未能开始播放，当前播放未改变',
        payload: <String, dynamic>{
          'pushStatus': TvAssistPushStatus.failed,
          'started': false,
          'failureCode': signal.failureCode,
        },
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 本机确认 UI（只关闭自己的层，不误退播放器）
  // ---------------------------------------------------------------------------

  Future<bool> _confirm({
    required String title,
    required List<String> details,
    required String confirmLabel,
    String cancelLabel = '取消',
    _HostBinding? binding,
  }) async {
    final navigator = appNavigatorKey.currentState;
    final dialogContext = navigator?.overlay?.context;
    if (navigator == null || dialogContext == null) return false;
    if (binding != null && !_bindingValid(binding)) return false;
    _sensitiveOpen = true;
    TvAssistLocalConfirmGuard.blocked = true;
    _confirmInvalidated = false;
    _emit();
    BuildContext? innerContext;
    final route = DialogRoute<bool>(
      context: dialogContext,
      barrierDismissible: false,
      builder: (ctx) {
        innerContext = ctx;
        return AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in details)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(line),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const Key('tv-assist-local-cancel'),
              autofocus: true,
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(cancelLabel),
            ),
            FilledButton(
              key: const Key('tv-assist-local-confirm'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        );
      },
    );
    // 会话/档案/目标失效时由宿主关闭本确认层（返回 false，不执行任何写入）。
    _activeConfirmDismiss = () {
      final ctx = innerContext;
      if (ctx != null && ctx.mounted) {
        Navigator.of(ctx).pop(false);
      }
    };
    try {
      final result = await navigator.push<bool>(route);
      return result == true;
    } finally {
      _activeConfirmDismiss = null;
      _sensitiveOpen = false;
      TvAssistLocalConfirmGuard.blocked = false;
      _emit();
    }
  }

  Future<T> _withProgress<T>(String message, Future<T> Function() task) async {
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) return task();
    _sensitiveOpen = true;
    TvAssistLocalConfirmGuard.blocked = true;
    _emit();
    final route = DialogRoute<void>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 14),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    );
    navigator.push(route);
    try {
      return await task();
    } finally {
      try {
        if (route.isActive) navigator.removeRoute(route);
      } catch (_) {}
      _sensitiveOpen = false;
      TvAssistLocalConfirmGuard.blocked = false;
      _emit();
    }
  }

  void _toast(String message) {
    final context = appNavigatorKey.currentState?.overlay?.context;
    if (context == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

/// 本地预览/确认绑定的连接与档案（连接代号 + 成员 + 订阅档案 + 动作）。
class _HostBinding {
  const _HostBinding({
    required this.epoch,
    required this.memberId,
    required this.profileId,
    required this.action,
  });

  final int epoch;
  final String memberId;
  final String profileId;
  final TvAssistAction action;
}

/// EPG 确认时用户看到并确认的直播源快照（激活键 = 名称|地址）。
class _EpgTargetSnapshot {
  const _EpgTargetSnapshot({
    required this.key,
    required this.name,
    required this.url,
  });

  final String key;
  final String name;
  final String url;
}
