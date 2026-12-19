// MISA-06-01 手机协助电视：Web 预览平台的可构建降级实现。
//
// 浏览器不能监听局域网端口；保留与 IO 版一致的公开接口，start 时给出
// 可读提示，供 Web 预览构建与宿主降级提示使用。
import 'dart:async';

import '../../models/tv_assist_contract.dart';
import 'tv_assist_types.dart';

class TvAssistService {
  TvAssistService({
    DateTime Function()? now,
    this.currentMemberIdProvider,
    this.memberAllowedProvider,
    this.allowsActionProvider,
    this.targetAvailableProvider,
    this.localConfirmRequiredProvider,
    this.hasSubscriptionProvider,
    this.scanTtl = kTvAssistScanTtl,
    this.idleTtl = kTvAssistIdleTtl,
    this.sessionTtl = kTvAssistSessionTtl,
    this.limits = const TvAssistLimits(),
    this.defaultPort = 19880,
    TvAssistServiceMetrics? metrics,
  }) : metrics = metrics ?? TvAssistServiceMetrics();

  final String Function()? currentMemberIdProvider;
  final bool Function()? memberAllowedProvider;
  final bool Function(TvAssistAction action)? allowsActionProvider;
  final bool Function(TvAssistAction action)? targetAvailableProvider;
  final bool Function()? localConfirmRequiredProvider;
  final bool Function()? hasSubscriptionProvider;
  final Duration scanTtl;
  final Duration idleTtl;
  final Duration sessionTtl;
  final TvAssistLimits limits;
  final int defaultPort;
  final TvAssistServiceMetrics metrics;

  static const String unsupportedMessage =
      '浏览器预览版不能开启手机协助本机服务，请在桌面或电视端使用；遥控器操作不受影响';

  bool get running => false;
  int get port => 0;
  String get tvName => 'MisaTV';
  int get sessionEpoch => 0;
  String get pairingUrl => '';
  String? get qrEntryUrl => null;

  TvAssistSessionState get state =>
      const TvAssistSessionState(phase: TvAssistPhase.off, tvName: 'MisaTV');

  Stream<TvAssistSessionState> get states =>
      const Stream<TvAssistSessionState>.empty();

  TvAssistPairingInfo? get pairing => null;

  void setActionHandler(
    Future<TvAssistActionOutcome> Function(TvAssistActionCommand) handler,
  ) {}

  Future<TvAssistSessionState> start({
    required String memberId,
    required String tvName,
    String Function(String path)? assetReader,
    Object? bindAddress,
    int? port,
    String? hostAddress,
  }) => throw UnsupportedError(unsupportedMessage);

  Future<void> stop({String reason = 'user'}) async {}

  Future<void> dispose() async {}

  Future<TvAssistSessionState> refreshPairing() async => state;

  Future<List<TvAssistPairRequest>> pendingRequests() async =>
      const <TvAssistPairRequest>[];

  bool isSwitchRequest(String requestId) => false;

  Future<TvAssistSessionState> approve(String requestId) async => state;

  Future<TvAssistSessionState> reject(String requestId) async => state;

  Future<TvAssistSessionState> revokeSession({
    String reason = 'endedByTv',
  }) async => state;

  void notifyContextChanged({
    String reason = 'contextChanged',
    bool subscriptionChanged = false,
    String? memberId,
  }) {}

  void checkExpiry() {}

  /// Web 预览不监听本机端口，不存在待确认受限操作与回执。
  TvAssistPendingOperation? get pendingOperation => null;

  Future<TvAssistOperationReceipt?> approveOperation(String requestId) async =>
      null;

  Future<TvAssistOperationReceipt?> rejectOperation(
    String requestId, {
    String message = '',
  }) async => null;

  TvAssistOperationReceipt? operationReceipt(String requestId) => null;

  bool updateOperationReceipt(
    String requestId, {
    required bool ok,
    required String result,
    String message = '',
    TvAssistRejectReason reason = TvAssistRejectReason.none,
    bool retryable = false,
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) => false;

  void invalidatePendingOperation({
    String reason = 'contextChanged',
    String message = '',
  }) {}

  Future<TvAssistResponse> submitFromPhone(TvAssistRequest request) async =>
      TvAssistResponse.rejected(
        requestId: request.requestId,
        reason: TvAssistRejectReason.unsupported,
        message: unsupportedMessage,
        state: state,
      );
}
