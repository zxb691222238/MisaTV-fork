part of '../player_page.dart';

/// 「一起看」在播放器里的部分：**只做跟随与广播**。
///
/// 建房 / 加入房间在「功能 → 一起看」，与播放无关。这里保留两件事：
///   · 把自己这一集的进度上报给 Syncplay 房间（1.5 秒节流）；
///   · 收到别人的状态时校正本地进度与播放 / 暂停。
///
/// 与旧局域网实现的差别：Syncplay 的状态带**前向延迟补偿**（发送方的时间戳
/// 到本地收到已经过去了一段时间），位置已经由服务层外推到「当下」，
/// 所以这里的容差可以比旧的 4 秒小得多。
extension _PlayerPartyExt on _PlayerPageState {
  /// 播放器里的一起看入口：房间成员、聊天和房主管理。
  Future<void> _showPartyPanel() => showWatchPartySheet(context, _app);

  /// 播放房主分发过来的地址。
  ///
  /// 直接把地址喂给现有播放器，而不是新开页面：房间同步的是「同一集」，
  /// 换页面会打断进度与弹幕状态。失败时明确告诉用户为什么 ——
  /// 网盘地址 / 已过期是最常见的两种。
  Future<void> _applySharedMedia(PartyMedia media) async {
    if (_index < 0 || _index >= _episodes.length) return;
    _toast('正在播放房主分享的地址…');
    final startMs =
        _app.watchParty.remote?.positionDuration.inMilliseconds ??
        media.positionMs;
    // 走 _openEpisode(play: ...) 而不是自己建 controller：换集、错误归因、
    // 首帧看门狗、中继回落这些都在那条路径上，绕过它会丢一半稳定性。
    final ok = await _openEpisode(
      index: _index,
      play: PlayResult(
        url: media.url,
        flag: media.flag.isEmpty ? '一起看' : media.flag,
        headers: media.headers,
      ),
      startMs: startMs,
    );
    if (!ok) {
      // 网盘地址的常见失败原因是**过期**（签名有时效），不是「绑定了对方账号」。
      // 所以先引导重发，再引导自备片源。
      _toast(
        '房主分享的地址播不了：多半是地址已过期（网盘直链有时效）。'
        '让房主重新播放一次，或自备可播的同一部片。',
      );
    }
  }

  /// 收到房间里其他人的状态：先看有没有共享地址要播，再校正进度。
  ///
  /// 角色边界：
  ///   · 观众的**暂停 / 拖动**带 doSeek 上报，房主跟随；
  ///   · 观众的**播放 / 取消播放**不带 doSeek，房主不受影响；
  ///   · 房主上报完整状态，观众跟随。
  void _onPartyUpdate() {
    if (!mounted) return;
    final party = _app.watchParty;
    if (!party.active) {
      _partyMismatchNotified = false;
      return;
    }
    // 房主只接受观众的显式动作（暂停 / 拖动），它们带 doSeek 标记；
    // 观众心跳、开始播放、退出播放都不带，房主一律忽略 ——
    // 否则观众一按播放 / 一关播放器，房主就跟着动。
    if (party.hosting) {
      final action = party.remote;
      if (action == null || !action.doSeek) return;
      // 同一条状态只消费一次：聊天 / 成员变动也会触发通知，
      // 不能拿旧动作把刚恢复播放的房主又按回暂停。
      if (party.remoteStateSeq <= _partyActionAppliedSeq) return;
      _partyActionAppliedSeq = party.remoteStateSeq;
      final controller = _controller;
      if (controller == null) return;
      final target = action.positionDuration;
      if ((controller.value.position - target).inMilliseconds.abs() > 400) {
        unawaited(controller.seekTo(target));
      }
      // 观众暂停 → 房主暂停。继续播放不放行：何时恢复由房主决定。
      if (action.paused && controller.value.isPlaying) {
        unawaited(controller.pause());
      }
      return;
    }
    // 观众拿到房主分发的播放地址：用当前播放器直接播它。
    // 这一步解决了「没有订阅的观众怎么跟着看」。
    if (!party.hosting && party.sharedMediaSeq != _partyMediaAppliedSeq) {
      final media = party.sharedMedia;
      if (media != null) {
        _partyMediaAppliedSeq = party.sharedMediaSeq;
        unawaited(_applySharedMedia(media));
        return;
      }
    }
    final remote = party.remote;
    if (remote == null) return;
    // 房间在放的不是这一集：只提示一次，不强行切集 ——
    // 观众本地有没有同一部片、第几集，房主无从得知，硬切会让人莫名其妙。
    final file = party.currentFileName;
    if (file.isNotEmpty && !_partyFileMatches(file)) {
      if (!_partyMismatchNotified) {
        _partyMismatchNotified = true;
        _toast('房间里正在放《${_shortFile(file)}》，和当前这不是同一集');
      }
      return;
    }
    _partyMismatchNotified = false;
    final controller = _controller;
    if (controller == null) return;
    final target = remote.positionDuration;
    final drift = (controller.value.position - target).inMilliseconds.abs();
    // 显式操作（拖动 / 播放 / 暂停）直接对齐；日常漂移只在超过 1.5 秒时修，
    // 避免每一帧都 seek 造成抖动。
    final threshold = remote.doSeek ? 400 : 1500;
    if (drift > threshold) {
      unawaited(controller.seekTo(target));
    }
    if (!remote.paused && !controller.value.isPlaying) {
      unawaited(controller.play());
    } else if (remote.paused && controller.value.isPlaying) {
      unawaited(controller.pause());
    }
  }

  /// 把本地状态上报给房间。[force] 表示这是用户自己的显式操作。
  ///
  /// 同时把**本集可播地址**分发出去：房间只同步进度时，没有订阅的观众
  /// 根本没法和房主看同一部，功能就废了。地址取原始直链（不 forceRelay），
  /// 因为 127.0.0.1 的中继地址在别人机器上没有意义。
  Future<void> _publishPartyState({bool force = false}) async {
    final party = _app.watchParty;
    if (!party.active) return;
    if (!party.hosting) {
      // 观众心跳只复述房主状态；暂停 / 拖动由 _publishPartyAction 单独上报。
      await party.publishPassive();
      return;
    }
    final controller = _controller;
    final position = controller?.value.position ?? _position;
    await party.publish(
      title: _detail.name,
      episodeName: _episodeName,
      positionSeconds: position.inMilliseconds / 1000.0,
      paused: !(controller?.value.isPlaying ?? _playing),
      force: force,
      media: _buildPartyMedia(),
    );
  }

  /// 观众显式操作（暂停 / 拖动）上报：这类动作会真正影响房主。
  ///
  /// 只有暂停和拖动会走这里；继续播放、退出播放不调用，房主不受影响。
  /// 观众在看别的集时也不上报：位置和片名对不上，会把房主拽到错误进度。
  Future<void> _publishPartyAction({
    required double positionSeconds,
    required bool paused,
  }) async {
    final party = _app.watchParty;
    if (!party.active || party.hosting || _live) return;
    final file = party.currentFileName;
    if (file.isNotEmpty && !_partyFileMatches(file)) return;
    await party.publishActive(positionSeconds: positionSeconds, paused: paused);
  }

  /// 把当前这一集打包成可发给房间的载荷。
  ///
  /// 只在房主侧有意义（观众没有取链能力）；观众侧返回 null。
  ///
  /// **网盘源照发。** 取链确实要 Cookie，但拿到的是 CDN 签名直链，签名在
  /// URL 自己身上，播放阶段通常不再校验账号 Cookie。真正会失效的是时效
  /// （几十分钟到几小时）与会话刷新，那是「可能过期」，不是「一定播不了」，
  /// 不能因此把整个网盘场景砍掉。风险由 UI 提示 + 观众侧失败提示兜住。
  PartyMedia? _buildPartyMedia() {
    final play = _currentPlay;
    if (play == null || play.url.trim().isEmpty) return null;
    final url = play.url.trim();
    // 本机中继地址在别人机器上无效，不发。
    if (LocalRelay.instance.isRelayUrl(url)) return null;
    if (url.contains('127.0.0.1') || url.contains('localhost')) return null;
    // 记下本集是不是网盘源：只用于提示风险，不阻止发送。
    _partyMediaBlocked = _app.providerForPlay(play);
    final media = PartyMedia(
      url: url,
      headers: PartyMedia.sanitizeHeaders(play.headers),
      title: _detail.name,
      episodeName: _episodeName,
      flag: _flag,
      // 位置由 State 同步；这里固定 0，避免每 1.5 秒把带位置的编码串当成
      // 「文件名变化」重新 Set 一次（协议里 file.name 是用来识别同一集的）。
      positionMs: 0,
    );
    // 网盘直链：提醒房主有时效，观众打不开就重发一次。
    if (_partyMediaBlocked.isNotEmpty && !_partyMediaDriveNotified) {
      _partyMediaDriveNotified = true;
      _toast('已分享网盘地址；这类地址通常几十分钟后失效，观众打不开时重新播放一次即可');
    }
    // 地址过长塞不进协议字段时，明确让房主知道要手动发。
    if (!_app.watchParty.mediaSharedAutomatically) {
      if (!_partyMediaTooLongNotified) {
        _partyMediaTooLongNotified = true;
        _toast('播放地址太长，没能随房间自动分享；请在本页手动发给朋友');
      }
    }
    return media;
  }

  /// 房间里的文件名与当前这一集是否匹配。
  ///
  /// Syncplay 的 file 字段只有一个名字，我们往里塞的是「剧名 · 集名」。
  /// 只做包含匹配：名字格式各端可能略有差异，严格相等会一直误判。
  bool _partyFileMatches(String file) {
    final me = _episodeName.isEmpty
        ? _detail.name
        : '$_detail.name · $_episodeName';
    return _samePartyShow(file, me);
  }

  /// 房间文件名去掉剧名前缀，用于提示文案。
  String _shortFile(String file) {
    final parts = file.split(' · ');
    return parts.length > 1 ? parts.last : file;
  }

  /// 片名宽松匹配（两边有一边包含另一边即视为同一部）。
  bool _samePartyShow(String a, String b) {
    final x = a.trim().toLowerCase();
    final y = b.trim().toLowerCase();
    if (x.isEmpty || y.isEmpty) return true;
    return x.contains(y) || y.contains(x);
  }
}
