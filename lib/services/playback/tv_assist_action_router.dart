// MISA-06-01 A1 / MISA-07-01 B1：手机遥控动作 -> 当前电视页面/播放器。
//
// 手机只能提交候选；真正执行仍走电视本机导航、搜索、焦点与播放器动作。
// 页面按注册顺序从后往前接收（播放器在顶层时优先），未命中则返回不可用。
//
// 07-01 新增播放推送起播回报约定（B 定义，A 的播放器上报，C 的手机页/电视
// 面板按回执展示）：
//   · 手机提交后服务回 pending（已接收，等待电视本机确认）；
//   · 电视确认后宿主调用 openRawPlayback，此时回执只到 accepted
//     （payload.pushStatus = opening：已接收、正在打开播放器），不报已起播；
//   · 播放器真正起播时调用 [TvAssistActionRouter.reportPushStarted]，回执更新为
//     applied（payload.pushStatus = started, started = true）；
//   · 播放器打开失败/起播失败时调用 [TvAssistActionRouter.reportPushFailed]，
//     回执为 rejected（payload.pushStatus = failed，带脱敏 failureCode）。
// reportPushStarted / reportPushFailed 不传 requestId 时作用于最近一次正在
// 等待起播的推送，方便播放器在统一的首帧/失败出口直接调用。
import 'dart:async';

import '../../models/tv_assist_contract.dart';

abstract interface class TvAssistActionTarget {
  bool canHandle(TvAssistAction action);

  Future<TvAssistActionOutcome> handle(TvAssistActionCommand command);
}

/// 当前顶层播放器向手机协助暴露的媒体上下文（字幕、当前剧集标识）。
///
/// 与 [TvAssistActionTarget] 分开：只有真正的播放器注册，宿主在接收字幕时
/// 记录当时的上下文，本机确认后再次核对，避免把字幕应用到已经切换的剧集。
abstract interface class TvAssistMediaTarget {
  /// 打开会话 + 作品 + 集 + 播放序号；切集/换源后必须变化。
  String get assistMediaContextId;

  /// 人类可读的当前视频/剧集名（只用于电视本机确认框）。
  String get assistMediaLabel;

  /// 当前视频是否能接收外挂字幕（直播、未初始化、非 fvp 内核为 false）。
  bool get assistCanAcceptSubtitle;

  /// 把手机提交的文本字幕只应用到当前视频；不写入字幕记忆。
  Future<TvAssistActionOutcome> assistApplySubtitle({
    required String name,
    required String content,
  });
}

/// 播放推送回执状态（写入回执 payload.pushStatus；A 播放器/C 界面共用）。
abstract final class TvAssistPushStatus {
  /// 手机已提交，等待电视本机确认（响应 result=pending）。
  static const String received = 'received';

  /// 电视已确认并交给播放器打开，尚未收到起播反馈（回执 result=accepted）。
  static const String opening = 'opening';

  /// 播放器已确认起播（回执 result=applied, ok=true）。
  static const String started = 'started';

  /// 打开或起播失败（回执 result=rejected, ok=false）。
  static const String failed = 'failed';
}

/// 播放器上报给宿主的推送结果（只含状态与脱敏失败码，不含地址/标题）。
class TvAssistPushSignal {
  const TvAssistPushSignal.started()
    : started = true,
      failureCode = '',
      message = '';

  const TvAssistPushSignal.failed({
    this.failureCode = 'playerFailed',
    this.message = '',
  }) : started = false;

  final bool started;

  /// 脱敏失败码（如 openFailed / playerFailed / timeout），可直接展示或记录。
  final String failureCode;
  final String message;
}

abstract final class TvAssistActionRouter {
  static final List<TvAssistActionTarget> _targets = <TvAssistActionTarget>[];
  static final List<TvAssistMediaTarget> _mediaTargets =
      <TvAssistMediaTarget>[];

  static final Map<String, _PushWait> _pushWaits = <String, _PushWait>{};
  static String _activePushRequestId = '';

  static void register(TvAssistActionTarget target) {
    _targets.remove(target);
    _targets.add(target);
  }

  static void unregister(TvAssistActionTarget target) {
    _targets.remove(target);
  }

  static void registerMedia(TvAssistMediaTarget target) {
    _mediaTargets.remove(target);
    _mediaTargets.add(target);
  }

  static void unregisterMedia(TvAssistMediaTarget target) {
    _mediaTargets.remove(target);
  }

  static TvAssistMediaTarget? get mediaTarget =>
      _mediaTargets.isEmpty ? null : _mediaTargets.last;

  static bool get hasTarget => _targets.isNotEmpty;

  static Future<TvAssistActionOutcome> dispatch(
    TvAssistActionCommand command,
  ) async {
    for (final target in _targets.reversed) {
      if (!target.canHandle(command.action)) continue;
      return target.handle(command);
    }
    return TvAssistActionOutcome.reject(
      reason: TvAssistRejectReason.targetUnavailable,
      message: '电视当前页面不支持该操作',
    );
  }

  // ---------------------------------------------------------------------------
  // 播放推送起播回报（A 的播放器调用；宿主等待并据此生成/更新回执）
  // ---------------------------------------------------------------------------

  /// 宿主在调用 openRawPlayback 前登记等待；返回的 future 在播放器上报
  /// 起播/失败时完成。同一 requestId 重复登记复用同一等待（不重复执行）。
  static Future<TvAssistPushSignal> beginPushWait(String requestId) {
    final key = requestId.trim();
    if (key.isEmpty) {
      return Future<TvAssistPushSignal>.value(
        const TvAssistPushSignal.failed(failureCode: 'invalidRequest'),
      );
    }
    final existing = _pushWaits[key];
    if (existing != null) return existing.completer.future;
    final wait = _PushWait();
    _pushWaits[key] = wait;
    _activePushRequestId = key;
    return wait.completer.future;
  }

  /// 结束等待并释放登记（不改变已完成的信号）。
  static void endPushWait(String requestId) {
    final key = requestId.trim();
    _pushWaits.remove(key);
    if (_activePushRequestId == key) {
      _activePushRequestId = _pushWaits.isEmpty ? '' : _pushWaits.keys.last;
    }
  }

  /// 播放器确认推送已真正起播（首帧/播放状态进入 playing）。
  ///
  /// [requestId] 为空时作用于最近一次等待起播的推送。返回是否命中等待。
  static bool reportPushStarted({String? requestId}) {
    final wait = _resolvePushWait(requestId);
    if (wait == null) return false;
    if (!wait.completer.isCompleted) {
      wait.completer.complete(const TvAssistPushSignal.started());
    }
    return true;
  }

  /// 播放器打开失败/起播失败/被取消；[code] 为脱敏失败码。
  static bool reportPushFailed({
    String? requestId,
    String code = 'playerFailed',
    String message = '',
  }) {
    final wait = _resolvePushWait(requestId);
    if (wait == null) return false;
    if (!wait.completer.isCompleted) {
      wait.completer.complete(
        TvAssistPushSignal.failed(failureCode: code, message: message),
      );
    }
    return true;
  }

  static bool get hasPendingPushWait => _pushWaits.isNotEmpty;

  static _PushWait? _resolvePushWait(String? requestId) {
    final explicit = (requestId ?? '').trim();
    if (explicit.isNotEmpty) return _pushWaits[explicit];
    final active = _activePushRequestId;
    if (active.isNotEmpty) return _pushWaits[active];
    if (_pushWaits.isEmpty) return null;
    return _pushWaits.values.last;
  }

  static void clearForTest() {
    _targets.clear();
    _mediaTargets.clear();
    _pushWaits.clear();
    _activePushRequestId = '';
  }
}

class _PushWait {
  final Completer<TvAssistPushSignal> completer =
      Completer<TvAssistPushSignal>();
}
