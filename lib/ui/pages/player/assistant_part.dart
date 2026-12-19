part of '../player_page.dart';

/// 03A / 03B 播放器日常交互与辅助工具（与 PlayerPage 同库，复用其私有状态）。
extension _AssistantPart on _PlayerPageState {
  // ---- 03B 作品/选集身份与观看状态 ----

  String _workKeyOf(VodDetail detail) => playbackWorkKey(
    subscriptionKey: _sessionProfileId,
    sourceKey: detail.sourceKey,
    vodId: detail.id,
  );

  double _preferredRateForDetail(VodDetail detail) {
    final remembered = PerSeriesSpeedStore(_app.store)
        .speedFor(_workKeyOf(detail));
    return remembered ?? _app.playerSettings.speed;
  }

  double _initialSeriesRate() => _preferredRateForDetail(_detail);

  ({String key, bool trusted}) _currentEpisodeWatchIdentity() {
    final name = _episodeName.trim().isEmpty ? '正片' : _episodeName;
    final url = _index >= 0 && _index < _episodes.length
        ? _episodes[_index].url
        : '';
    return episodeWatchKeyFor(
      workKey: _workKeyOf(_detail),
      episode: Episode(name: name, url: url),
      index: _index,
      versionId: _episodeVersionId,
    );
  }

  Future<void> _recordEpisodeWatched() async {
    if (_ephemeral || _live || _duration.inMilliseconds <= 0) return;
    if (_mediaItemIdentityAmbiguous) return;
    // 完成事件来自可信内核回调：开始时固定成员、身份与时长再落盘。
    final id = _currentEpisodeWatchIdentity();
    final viewerId = _sessionViewerId;
    final book = _app.followBookForSession(viewerId, _sessionProfileId);
    final store = EpisodeWatchStateStore(_app.store, viewerId: viewerId);
    final workId = _workKeyOf(_detail);
    final alreadyWatched =
        store.statusOf(key: id.key, trustedIdentity: id.trusted) ==
        EpisodeWatchStatus.watched;
    final ref = resolveFollowEpisodeRef(workId, id.key);
    final decision = decideFollowAutoMarkOnFinished(
      book: book,
      playbackCompleted: true,
      // 版本未知不影响“这是第几集”的可信度；只有 IDX/无法解析的集才拒绝。
      trustedEpisode: parseFollowEpisodeToken(ref.token).trusted,
      alreadyWatched: alreadyWatched,
      workId: workId,
      episodeToken: ref.token,
      scope: '${viewerId.value}|$_sessionProfileId',
      activeScope: _app.followScope,
    );
    if (!decision.shouldMark) return;
    final durationMs = _duration.inMilliseconds;
    await store.recordWatched(
      key: id.key,
      durationMs: durationMs,
      incognito: _ephemeral,
    );
  }

  EpisodeWatchStatus _episodeWatchStatus(
    VodDetail detail,
    Episode episode,
    int index,
  ) {
    final versionId =
        detail.sourceKey == _detail.sourceKey && detail.id == _detail.id
        ? _episodeVersionId
        : null;
    final id = episodeWatchKeyFor(
      workKey: _workKeyOf(detail),
      episode: episode,
      index: index,
      versionId: versionId,
    );
    return EpisodeWatchStateStore(
      _app.store,
      viewerId: _sessionViewerId,
    ).statusOf(key: id.key, trustedIdentity: id.trusted);
  }

  String _episodeWatchLabel(EpisodeWatchStatus status) => switch (status) {
    EpisodeWatchStatus.watched => '已看',
    EpisodeWatchStatus.inProgress => '进度',
    EpisodeWatchStatus.unwatched => '未看',
    EpisodeWatchStatus.unknown => '未知',
  };

  // ---- 03B 下一集倒计时 ----

  /// 本次播放会话的令牌：旧会话的迟到完成/片尾事件不能触发新会话。
  String get _advanceToken => '$_openSeq|$_index|${_episodeName.trim()}';

  /// 到期与立即播放前统一重验权限（自动连播设置、下一集、观看权限、一起看观众）。
  bool _canAutoAdvanceNow() {
    if (!mounted || _live) return false;
    if (_sleepEndedEpisode) return false;
    if (!_app.playerSettings.autoPlayNext) return false;
    final next = _index + 1;
    if (next < 0 || next >= _episodes.length) return false;
    if (_app.watchParty.active && !_app.watchParty.isHost) return false;
    final runtime = _app.viewerRuntime;
    if (runtime != null) {
      final viewer = _sessionViewerId;
      if (!runtime.auth.isAuthorized(viewer)) return false;
    }
    return true;
  }

  void _handleNextEpisodeTrigger({required bool fromCompleted}) {
    if (_live) return;
    if (_sleepEndedEpisode) return;
    // 睡眠定时器优先于自动连播。
    if (_sleepTimer.handleVideoEnded()) {
      _sleepEndedEpisode = true;
      _cancelNextCountdown(suppress: true);
      _controller?.pause();
      if (mounted) _setState(() => _playing = false);
      _toast('已播完，睡眠定时器已暂停播放');
      return;
    }
    final token = _advanceToken;
    // 用户取消过本次播放的倒计时/切集：本次播放内不再重开倒计时。
    if (_autoAdvanceSuppressedKey == token) return;
    if (_nextCountdown.active || _switchingFromCountdown) return;
    if (!_canAutoAdvanceNow()) return;
    if (!_assistantPrefs.countdownEnabled) {
      _switchFromCountdownOnce();
      return;
    }
    _countdownTotalSeconds = _assistantPrefs.countdownSeconds;
    _countdownSessionKey = token;
    _nextCountdown.start(seconds: _countdownTotalSeconds);
    if (mounted) _setState(() {});
  }

  void _switchFromCountdownOnce() {
    if (_switchingFromCountdown) return;
    if (!_canAutoAdvanceNow()) {
      AppLog.i('player', '倒计时切集被权限/设置拦截');
      return;
    }
    final token = _advanceToken;
    if (_autoAdvanceSuppressedKey == token) return;
    _switchingFromCountdown = true;
    _countdownSessionKey = '';
    final next = _index + 1;
    AppLog.i('player', '倒计时触发切到下一集 index=$next');
    unawaited(
      _switchTo(next).whenComplete(() {
        _switchingFromCountdown = false;
        if (mounted) _setState(() {});
      }),
    );
  }

  void _onNextCountdownElapsed() {
    if (!mounted || _switchingFromCountdown) return;
    final token = _countdownSessionKey;
    if (token.isEmpty || token != _advanceToken) {
      AppLog.i('player', '忽略旧会话倒计时 token=$token current=$_advanceToken');
      return;
    }
    if (_autoAdvanceSuppressedKey == token) return;
    if (!_canAutoAdvanceNow()) {
      AppLog.i('player', '倒计时到期权限/设置复核未通过');
      _countdownSessionKey = '';
      _nextCountdown.cancel();
      if (mounted) _setState(() {});
      return;
    }
    _switchFromCountdownOnce();
  }

  void _playNextCountdownNow() {
    if (_switchingFromCountdown) return;
    final token = _countdownSessionKey.isNotEmpty
        ? _countdownSessionKey
        : _advanceToken;
    if (_autoAdvanceSuppressedKey == token) return;
    if (!_canAutoAdvanceNow()) {
      _cancelNextCountdown(suppress: true);
      _toast('当前权限或设置不允许自动播放下一集');
      return;
    }
    _nextCountdown.playNow();
  }

  void _cancelNextCountdown({bool suppress = false}) {
    final wasActive = _nextCountdown.active;
    final token = _countdownSessionKey.isNotEmpty
        ? _countdownSessionKey
        : _advanceToken;
    _nextCountdown.cancel();
    _countdownSessionKey = '';
    if (suppress && wasActive) {
      _autoAdvanceSuppressedKey = token;
    }
    if (mounted) _setState(() {});
  }

  Widget _nextCountdownOverlay(BuildContext context) {
    if (!_nextCountdown.active || _mini) return const SizedBox.shrink();
    final remaining = _nextCountdown.remainingSeconds;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 156 + MediaQuery.paddingOf(context).bottom,
      child: Center(
        child: Material(
          key: const Key('next-countdown-overlay'),
          color: Colors.black.withValues(alpha: 0.84),
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '下一集将在 $remaining 秒后播放',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
                const SizedBox(width: 8),
                TextButton(
                  key: const Key('next-countdown-cancel'),
                  onPressed: () => _cancelNextCountdown(suppress: true),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const Key('next-countdown-play-now'),
                  onPressed: _playNextCountdownNow,
                  child: const Text('立即播放'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- 03B 视频帧截图（仅 fvp 桌面等可用内核显示入口） ----

  bool get _frameCaptureAvailable =>
      _isDesktop && _mdkEnabled && !_live && !_ephemeral;

  Future<void> _captureCurrentFrame() async {
    if (!_frameCaptureAvailable || _capturingFrame) return;
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      _toast('播放器还没准备好，暂时无法截图');
      return;
    }
    final openSeq = _openSeq;
    final title = _detail.name;
    var width = controller.value.size.width.round();
    var height = controller.value.size.height.round();
    if (width <= 0 || height <= 0) {
      try {
        final info = compatMediaInfo(controller.getMediaInfo());
        final video = info?.video.isNotEmpty == true ? info!.video.first : null;
        width = video?.width ?? 0;
        height = video?.height ?? 0;
      } catch (_) {
        // 非 fvp 内核读不到 MediaInfo，按未知尺寸失败提示。
      }
    }
    if (width <= 0 || height <= 0) {
      _toast('无法确定当前视频帧尺寸，未写出截图');
      return;
    }
    // 限制最长边 1920，保留宽高比与横竖方向，避免 4K 原始帧占用过大。
    const maxEdge = 1920;
    final scale = width > maxEdge || height > maxEdge
        ? maxEdge / (width > height ? width : height)
        : 1.0;
    final targetW = (width * scale).round().clamp(1, maxEdge);
    final targetH = (height * scale).round().clamp(1, maxEdge);
    _capturingFrame = true;
    try {
      final result = await captureFrameToPng(
        title: title,
        snapshot: () async {
          final bytes = await PlayerKernelHooks.snapshot(
            controller,
            width: targetW,
            height: targetH,
          );
          if (bytes == null) return null;
          return RawVideoFrame(rgba: bytes, width: targetW, height: targetH);
        },
      );
      if (!mounted) return;
      if (openSeq != _openSeq || !identical(controller, _controller)) {
        _toast('已切换播放，本次截图已取消');
        return;
      }
      if (!result.ok) {
        _toast(result.message.isEmpty ? '截图失败' : result.message);
        return;
      }
      final path = result.path ?? '';
      AppLog.i(
        'player',
        '视频帧截图已保存 ${result.width}x${result.height} ${result.bytes}B '
            '${p.basename(path)}',
      );
      _toast('已保存截图：${p.basename(path)}（${result.width}×${result.height}）');
    } finally {
      _capturingFrame = false;
    }
  }

  // ---- 03B 视频书签 ----

  Future<String?> _promptBookmarkText({
    required String title,
    required String initial,
    required Key fieldKey,
  }) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: fieldKey,
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(hintText: '书签名称'),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('bookmark-name-confirm'),
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    // 等弹窗退场动画结束再释放输入控制器。
    Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
    final text = (result ?? '').trim();
    return text;
  }

  Future<void> _showBookmarks() async {
    if (!mounted) return;
    final workKey = _workKeyOf(_detail);
    final episodeKey = _currentEpisodeWatchIdentity().key;
    final episodeName = _episodeName.isEmpty ? '正片' : _episodeName;
    final currentViewer = _sessionViewerId;
    final store = VideoBookmarkStore(_app.store, viewerId: currentViewer);
    await showPlayerSheet<void>(
      context,
      title: '视频书签',
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final items = store.forEpisode(workKey, episodeKey);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_live)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('直播流无法定位时间轴，不提供书签操作。'),
                )
              else if (_ephemeral)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('临时 / 无痕会话不保存视频书签。'),
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$episodeName · 书签 ${items.length} 个',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ),
                    FilledButton.icon(
                      key: const Key('bookmark-add-current'),
                      onPressed: () async {
                        // 命名弹框开始时绑定成员/作品/集/位置/时长：弹框期间切成员、
                        // 进度前进或切集都不影响这张书签的归属。
                        final pos = _position.inMilliseconds;
                        final durationMs = _duration.inMilliseconds;
                        if (durationMs <= 0) {
                          _toast('当前时长未知，暂不能添加书签');
                          return;
                        }
                        final boundViewer = _sessionViewerId;
                        final boundWorkKey = _workKeyOf(_detail);
                        final boundIdentity = _currentEpisodeWatchIdentity();
                        final boundEpisodeName = _episodeName.isEmpty
                            ? '正片'
                            : _episodeName;
                        final label = await _promptBookmarkText(
                          title: '添加书签（${_fmt(Duration(milliseconds: pos))}）',
                          initial: '书签 ${items.length + 1}',
                          fieldKey: const Key('bookmark-name-field'),
                        );
                        if (label == null) return;
                        final bm = VideoBookmark(
                          id: 'bm-${DateTime.now().microsecondsSinceEpoch}-${++_bookmarkSeq}',
                          workKey: boundWorkKey,
                          episodeKey: boundIdentity.key,
                          episodeName: boundEpisodeName,
                          positionMs: pos,
                          durationMs: durationMs,
                          label: label.isEmpty ? '书签' : label,
                          createdAtMs: DateTime.now().millisecondsSinceEpoch,
                        );
                        await VideoBookmarkStore(
                          _app.store,
                          viewerId: boundViewer,
                        ).add(bm, incognito: _ephemeral);
                        if (_ephemeral) {
                          _toast('临时 / 无痕会话不保存视频书签');
                          return;
                        }
                        if (ctx.mounted) setSheetState(() {});
                        _toast('已添加书签「${bm.label}」');
                      },
                      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                      label: const Text('添加当前时间'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('当前集还没有书签。'),
                  ),
                for (final b in items)
                  PlayerSheetTile(
                    key: ValueKey('bookmark-row-${b.id}'),
                    leading: const Icon(Icons.bookmark_rounded),
                    title: b.label,
                    subtitle: _fmt(Duration(milliseconds: b.positionMs)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: ValueKey('bookmark-jump-${b.id}'),
                          tooltip: '跳转',
                          icon: const Icon(Icons.play_arrow_rounded),
                          onPressed: () async {
                            final current = _duration.inMilliseconds;
                            final crossVersion = b.episodeKey != episodeKey;
                            final uncertain =
                                crossVersion ||
                                (current > 0 &&
                                    b.durationMs > 0 &&
                                    (current - b.durationMs).abs() >
                                        (b.durationMs * 0.1 > 120000
                                            ? b.durationMs * 0.1
                                            : 120000));
                            if (uncertain) {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (dctx) => AlertDialog(
                                  title: const Text('时间轴可能不同'),
                                  content: const Text(
                                    '书签记录的片长与当前版本差异明显，跳转位置可能不准确，是否仍要跳转？',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(dctx).pop(false),
                                      child: const Text('取消'),
                                    ),
                                    FilledButton(
                                      key: const Key('bookmark-jump-confirm'),
                                      onPressed: () =>
                                          Navigator.of(dctx).pop(true),
                                      child: const Text('仍要跳转'),
                                    ),
                                  ],
                                ),
                              );
                              if (ok != true) return;
                            }
                            if (mounted) {
                              _seekTo(Duration(milliseconds: b.positionMs));
                            }
                            if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                          },
                        ),
                        IconButton(
                          key: ValueKey('bookmark-rename-${b.id}'),
                          tooltip: '改名',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () async {
                            final label = await _promptBookmarkText(
                              title: '书签改名',
                              initial: b.label,
                              fieldKey: const Key('bookmark-rename-field'),
                            );
                            if (label == null || label.isEmpty) return;
                            await store.rename(
                              b.id,
                              label,
                              incognito: _ephemeral,
                            );
                            if (ctx.mounted) setSheetState(() {});
                            _toast('已改名为「$label」');
                          },
                        ),
                        IconButton(
                          key: ValueKey('bookmark-delete-${b.id}'),
                          tooltip: '删除',
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () async {
                            await store.remove(b.id, incognito: _ephemeral);
                            if (ctx.mounted) setSheetState(() {});
                            _toast('已删除书签');
                          },
                        ),
                      ],
                    ),
                    onTap: () {
                      if (mounted) {
                        _seekTo(Duration(milliseconds: b.positionMs));
                      }
                      if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                    },
                  ),
              ],
            ],
          );
        },
      ),
    );
  }

  Future<void> _toggleTimelinePreviewPref() async {
    final next = _assistantPrefs.copyWith(
      timelinePreview: !_assistantPrefs.timelinePreview,
    );
    _assistantPrefs = next;
    await next.save(_app.store);
    if (!mounted) return;
    _setState(() {});
    _toast(next.timelinePreview ? '已开启时间轴缩略图预览' : '已关闭时间轴预览（保留时间提示与定位）');
  }

  // ---- 03B 暂停简介 ----

  Future<void> _togglePauseIntroPref() async {
    final next = _assistantPrefs.copyWith(
      pauseIntro: !_assistantPrefs.pauseIntro,
    );
    _assistantPrefs = next;
    await next.save(_app.store);
    if (!mounted) return;
    _setState(() {});
    _toast(next.pauseIntro ? '已开启暂停时显示简介' : '已关闭暂停简介，恢复原暂停行为');
  }

  Widget _pauseIntroOverlay(BuildContext context) {
    if (!_assistantPrefs.pauseIntro ||
        _mini ||
        _live ||
        _gestureLocked ||
        _resolving ||
        _buffering ||
        _playing ||
        _duration.inMilliseconds <= 0 ||
        _error.isNotEmpty ||
        _pauseIntroDismissed) {
      return const SizedBox.shrink();
    }
    final hasMeta =
        _detail.des.trim().isNotEmpty ||
        _detail.actor.trim().isNotEmpty ||
        _detail.director.trim().isNotEmpty;
    if (!hasMeta) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 150 + MediaQuery.paddingOf(context).bottom,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Material(
              key: const Key('pause-intro-panel'),
              color: Colors.black.withValues(alpha: 0.86),
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.info_outline_rounded,
                          color: Colors.white70,
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '已暂停 · ${_detail.name}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_detail.des.trim().isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        _detail.des.trim(),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          height: 1.5,
                        ),
                      ),
                    ],
                    if (_detail.director.trim().isNotEmpty)
                      Text(
                        '导演：${_detail.director.trim()}',
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                    if (_detail.actor.trim().isNotEmpty)
                      Text(
                        '演员：${_detail.actor.trim()}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        FilledButton.icon(
                          key: const Key('pause-intro-continue'),
                          onPressed: () {
                            _pauseIntroDismissed = true;
                            _togglePlay();
                          },
                          icon: const Icon(Icons.play_arrow_rounded, size: 18),
                          label: const Text('继续播放'),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          key: const Key('pause-intro-close'),
                          onPressed: () =>
                              _setState(() => _pauseIntroDismissed = true),
                          child: const Text('关闭简介'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- 03A 手机手势锁 ----

  void _lockGestures() {
    // 锁定前先恢复普通倍速，避免临时加速状态被锁在后台。
    unawaited(_endHoldRate());
    _cancelNextCountdown(suppress: true);
    _setState(() {
      _gestureLocked = true;
      _controls = false;
    });
    _chromeAutoHide.cancel();
    _releaseChromeFocus();
  }

  void _unlockGestures() {
    _setState(() {
      _gestureLocked = false;
      _controls = true;
    });
    _showControls();
  }

  Widget _gestureLockOverlay(BuildContext context) {
    if (!_gestureLocked) return const SizedBox.shrink();
    return Positioned.fill(
      child: Material(
        color: Colors.black.withValues(alpha: 0.35),
        child: SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_rounded, color: Colors.white70, size: 18),
                      SizedBox(width: 8),
                      Text(
                        '已锁定手势，切集 / 拖动 / 双击已禁用',
                        style: TextStyle(color: Colors.white, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  key: const Key('player-unlock-button'),
                  onPressed: _unlockGestures,
                  icon: const Icon(Icons.lock_open_rounded),
                  label: const Text('解锁'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const Key('player-lock-exit'),
                  onPressed: _requestExit,
                  icon: const Icon(Icons.exit_to_app_rounded),
                  label: const Text('退出播放'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- 03A 快捷键 ----

  bool _textInputHasFocus() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  PlayerShortcutId? _shortcutActionFor(LogicalKeyboardKey key) =>
      _shortcuts.actionForKeyId(key.keyId);

  PlayerKeyAction _playerKeyActionForShortcut(PlayerShortcutId id) =>
      switch (id) {
        PlayerShortcutId.togglePlay => PlayerKeyAction.togglePlay,
        PlayerShortcutId.seekBackward => PlayerKeyAction.seekBackward,
        PlayerShortcutId.seekForward => PlayerKeyAction.seekForward,
        PlayerShortcutId.volumeUp => PlayerKeyAction.volumeUp,
        PlayerShortcutId.volumeDown => PlayerKeyAction.volumeDown,
        PlayerShortcutId.toggleMute => PlayerKeyAction.toggleMute,
        PlayerShortcutId.toggleFullscreen => PlayerKeyAction.toggleFullscreen,
        PlayerShortcutId.showHelp => PlayerKeyAction.showHelp,
        PlayerShortcutId.back => PlayerKeyAction.back,
        PlayerShortcutId.nextEpisode => PlayerKeyAction.nextEpisode,
        PlayerShortcutId.previousEpisode => PlayerKeyAction.previousEpisode,
      };

  // ---- 03A 可配置控制栏 + 更多菜单 + 快捷键设置 ----

  String _chromeActionLabel(ChromeActionId id) => switch (id) {
    ChromeActionId.episodes => '选集',
    ChromeActionId.lines => '线路',
    ChromeActionId.danmaku => '弹幕',
    ChromeActionId.subtitles => '字幕',
    ChromeActionId.audio => '音轨',
    ChromeActionId.skip => '跳过',
    ChromeActionId.details => '详情',
    ChromeActionId.diagnosis => '诊断',
    ChromeActionId.settings => '播放设置',
    ChromeActionId.speed => '倍速',
    ChromeActionId.refresh => '刷新取流',
    ChromeActionId.volume => '音量',
  };

  IconData _chromeActionIcon(ChromeActionId id) => switch (id) {
    ChromeActionId.episodes => Icons.format_list_bulleted_rounded,
    ChromeActionId.lines => Icons.swap_horiz_rounded,
    ChromeActionId.danmaku => Icons.chat_bubble_outline_rounded,
    ChromeActionId.subtitles => Icons.subtitles_outlined,
    ChromeActionId.audio => Icons.graphic_eq_rounded,
    ChromeActionId.skip => Icons.content_cut_rounded,
    ChromeActionId.details => Icons.analytics_outlined,
    ChromeActionId.diagnosis => Icons.monitor_heart_outlined,
    ChromeActionId.settings => Icons.tune_rounded,
    ChromeActionId.speed => Icons.speed_rounded,
    ChromeActionId.refresh => Icons.refresh_rounded,
    ChromeActionId.volume => Icons.volume_up_rounded,
  };

  bool _chromeActionAvailable(ChromeActionId id) {
    switch (id) {
      case ChromeActionId.danmaku:
        return !_live;
      case ChromeActionId.subtitles:
        return _mdkEnabled && !_live;
      case ChromeActionId.audio:
        return _mdkEnabled && !_live && _audioOptions.length > 1;
      case ChromeActionId.skip:
        return !_live;
      case ChromeActionId.speed:
        return !_live;
      case ChromeActionId.lines:
        return true;
      default:
        return true;
    }
  }

  void _runChromeAction(ChromeActionId id) {
    switch (id) {
      case ChromeActionId.episodes:
        unawaited(_showEpisodes(restoreFocus: _chromeActionFocus[id]));
      case ChromeActionId.lines:
        unawaited(_showLines(restoreFocus: _chromeActionFocus[id]));
      case ChromeActionId.danmaku:
        unawaited(_toggleDanmaku());
      case ChromeActionId.subtitles:
        unawaited(_showSubtitlePanel());
      case ChromeActionId.audio:
        unawaited(_showAudioTracks());
      case ChromeActionId.skip:
        unawaited(_showSkipSettings());
      case ChromeActionId.details:
        _toggleDetails();
      case ChromeActionId.diagnosis:
        _showPlayDiagnosis();
      case ChromeActionId.settings:
        unawaited(_showPlaybackSettings());
      case ChromeActionId.speed:
        unawaited(_showSpeed());
      case ChromeActionId.refresh:
        unawaited(_refreshPlayback());
      case ChromeActionId.volume:
        unawaited(_showVolume());
    }
  }

  Widget _buildChromeAction(ChromeActionId id, {required bool compact}) {
    if (!_chromePrefs.isVisible(id) || !_chromeActionAvailable(id)) {
      return const SizedBox.shrink();
    }
    // TV / 沉浸语义下选集与线路由遥控器菜单面板承载（避免与菜单重复入口）。
    if (_tvSemantics &&
        (id == ChromeActionId.episodes || id == ChromeActionId.lines)) {
      return const SizedBox.shrink();
    }
    final active = switch (id) {
      ChromeActionId.danmaku => _danmakuEnabled,
      ChromeActionId.subtitles => _subtitleStatus.isNotEmpty,
      ChromeActionId.skip => _skipIntro > 0 || _skipOutro > 0,
      ChromeActionId.details => _detailsVisible,
      _ => false,
    };
    final label = switch (id) {
      ChromeActionId.speed =>
        '${_rate.toStringAsFixed(_rate % 1 == 0 ? 0 : 2)}x',
      ChromeActionId.skip => '跳过',
      ChromeActionId.details => '详情',
      _ => _chromeActionLabel(id),
    };
    return KeyedSubtree(
      key: ValueKey('chrome-action-${id.name}'),
      child: _barAction(
        icon: _chromeActionIcon(id),
        label: label,
        active: active,
        compact: compact,
        highlight: id == ChromeActionId.speed && _holdingRate,
        focusNode: _chromeActionFocus.putIfAbsent(
          id,
          () => FocusNode(debugLabel: 'chrome-action-${id.name}'),
        ),
        onTap: () => _runChromeAction(id),
        onLongPress: id == ChromeActionId.danmaku
            ? _showDanmakuPanel
            : (id == ChromeActionId.details ? _showDetailsSettings : null),
      ),
    );
  }

  Future<void> _showMoreMenu() {
    return showPlayerSheet<void>(
      context,
      title: '更多',
      builder: (ctx) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final id in _chromePrefs.visibleOrder)
              if (_chromeActionAvailable(id))
                PlayerSheetTile(
                  key: ValueKey('more-action-${id.name}'),
                  leading: Icon(_chromeActionIcon(id)),
                  title: _chromeActionLabel(id),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _runChromeAction(id);
                  },
                ),
            PlayerSheetTile(
              key: const ValueKey('more-action-bookmarks'),
              leading: const Icon(Icons.bookmark_outline_rounded),
              title: '视频书签',
              subtitle: _live ? '直播不可用' : '当前集书签与改名 / 跳转',
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_showBookmarks());
              },
            ),
            if (_frameCaptureAvailable)
              PlayerSheetTile(
                key: const ValueKey('more-action-screenshot'),
                leading: const Icon(Icons.photo_camera_outlined),
                title: '保存当前画面',
                subtitle: '仅保存当前视频帧（不截控件树），写入应用截图目录',
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_captureCurrentFrame());
                },
              ),
            PlayerSheetTile(
              key: const ValueKey('more-action-pause-intro'),
              leading: const Icon(Icons.info_outline_rounded),
              title: '暂停时显示简介',
              subtitle: _assistantPrefs.pauseIntro ? '已开启' : '已关闭（保持原暂停行为）',
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_togglePauseIntroPref());
              },
            ),
            PlayerSheetTile(
              key: const ValueKey('more-action-timeline-preview'),
              leading: const Icon(Icons.photo_library_outlined),
              title: '时间轴缩略图预览',
              subtitle: _assistantPrefs.timelinePreview
                  ? '已开启（悬停/拖动显示预览图）'
                  : '已关闭（保留时间提示与定位）',
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_toggleTimelinePreviewPref());
              },
            ),
            if (_isDesktop)
              PlayerSheetTile(
                key: const ValueKey('more-action-always-on-top'),
                leading: Icon(
                  _alwaysOnTop
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                ),
                title: _alwaysOnTop ? '取消窗口置顶' : '窗口置顶',
                subtitle: '仅本次播放',
                onTap: () {
                  Navigator.of(ctx).pop();
                  _toggleAlwaysOnTop();
                },
              ),
            if (!_live && !kMisaTv)
              PlayerSheetTile(
                key: const ValueKey('more-action-flow'),
                leading: const Icon(Icons.devices_rounded),
                title: '流转到设备',
                subtitle: '把这一集推给局域网内另一台 MisaTV',
                onTap: () {
                  Navigator.of(ctx).pop();
                  _flowToDevice();
                },
              ),
            PlayerSheetTile(
              key: const ValueKey('more-action-playback-settings'),
              leading: const Icon(Icons.tune_rounded),
              title: '播放设置',
              subtitle: '画面比例 / 长按快进倍率 / 音轨 / 下载与无痕',
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_showPlaybackSettings());
              },
            ),
            PlayerSheetTile(
              key: const ValueKey('more-action-shortcuts'),
              leading: const Icon(Icons.keyboard_alt_outlined),
              title: '界面与快捷键',
              subtitle: '按钮显隐 / 顺序 / 快捷键 / 恢复默认',
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_showChromeAndShortcutSettings());
              },
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      if (mounted) _showControls();
    });
  }

  Future<void> _showChromeAndShortcutSettings() async {
    await showPlayerSheet<void>(
      context,
      title: '界面与快捷键',
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> persistChrome(PlayerChromePrefs next) async {
            _chromePrefs = next;
            await next.save(_app.store);
            if (mounted) _setState(() {});
            if (ctx.mounted) setSheetState(() {});
          }

          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '控制栏按钮（顺序 / 显隐）',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                const Text(
                  '返回、解锁与设置入口不可移除；默认顺序与旧版一致。',
                  style: TextStyle(fontSize: 12),
                ),
                for (final id in _chromePrefs.effectiveOrder)
                  Row(
                    children: [
                      Expanded(child: Text(_chromeActionLabel(id))),
                      IconButton(
                        key: ValueKey('chrome-up-${id.name}'),
                        icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                        onPressed: () {
                          unawaited(persistChrome(_chromePrefs.move(id, -1)));
                        },
                      ),
                      IconButton(
                        key: ValueKey('chrome-down-${id.name}'),
                        icon: const Icon(
                          Icons.arrow_downward_rounded,
                          size: 18,
                        ),
                        onPressed: () {
                          unawaited(persistChrome(_chromePrefs.move(id, 1)));
                        },
                      ),
                      Switch(
                        key: ValueKey('chrome-visible-${id.name}'),
                        value: _chromePrefs.isVisible(id),
                        onChanged: id == ChromeActionId.settings
                            ? null
                            : (v) {
                                unawaited(
                                  persistChrome(_chromePrefs.setVisible(id, v)),
                                );
                              },
                      ),
                    ],
                  ),
                const Divider(),
                Text('播放器快捷键', style: Theme.of(ctx).textTheme.titleMedium),
                for (final id in PlayerShortcutId.values)
                  Row(
                    children: [
                      Expanded(child: Text(playerShortcutLabel(id))),
                      Text(
                        logicalKeyDisplayName(_shortcuts.bindings[id] ?? 0),
                        key: ValueKey('shortcut-label-${id.name}'),
                      ),
                      TextButton(
                        key: ValueKey('shortcut-edit-${id.name}'),
                        onPressed: () async {
                          // 捕获按键：弹窗内临时监听键盘事件。
                          await _CaptureShortcutDialog.show(
                            context: ctx,
                            id: id,
                            shortcuts: _shortcuts,
                            store: _app.store,
                            onSaved: (next) {
                              _setState(() => _shortcuts = next);
                              if (ctx.mounted) setSheetState(() {});
                            },
                          );
                        },
                        child: const Text('修改'),
                      ),
                    ],
                  ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    key: const Key('shortcut-restore-defaults'),
                    onPressed: () async {
                      _shortcuts = PlayerShortcuts.defaults();
                      await _shortcuts.save(_app.store);
                      _chromePrefs = const PlayerChromePrefs();
                      await _chromePrefs.save(_app.store);
                      if (mounted) _setState(() {});
                      if (ctx.mounted) setSheetState(() {});
                      _toast('已恢复默认按钮与快捷键');
                    },
                    child: const Text('恢复默认'),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Expanded(child: Text('暂停时显示简介')),
                    Switch(
                      key: const Key('pause-intro-toggle'),
                      value: _assistantPrefs.pauseIntro,
                      onChanged: (v) async {
                        _assistantPrefs = _assistantPrefs.copyWith(
                          pauseIntro: v,
                        );
                        await _assistantPrefs.save(_app.store);
                        if (!mounted) return;
                        _setState(() {});
                        if (ctx.mounted) setSheetState(() {});
                      },
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() {
      if (mounted) _showControls();
    });
  }
}

/// 快捷键捕获弹窗（单独控件便于挂载 Focus 监听物理按键）。
class _CaptureShortcutDialog extends StatefulWidget {
  const _CaptureShortcutDialog({
    required this.id,
    required this.shortcuts,
    required this.store,
    required this.onSaved,
  });

  final PlayerShortcutId id;
  final PlayerShortcuts shortcuts;
  final LocalStore store;
  final void Function(PlayerShortcuts) onSaved;

  static Future<void> show({
    required BuildContext context,
    required PlayerShortcutId id,
    required PlayerShortcuts shortcuts,
    required LocalStore store,
    required void Function(PlayerShortcuts) onSaved,
  }) => showDialog<void>(
    context: context,
    builder: (_) => _CaptureShortcutDialog(
      id: id,
      shortcuts: shortcuts,
      store: store,
      onSaved: onSaved,
    ),
  );

  @override
  State<_CaptureShortcutDialog> createState() => _CaptureShortcutDialogState();
}

class _CaptureShortcutDialogState extends State<_CaptureShortcutDialog> {
  int? _pendingKeyId;
  String? _conflictText;
  late final FocusNode _focus = FocusNode(debugLabel: 'shortcut-capture');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 修饰键单独按下不绑定；等待主键。
    if (key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight) {
      return KeyEventResult.handled;
    }
    setState(() {
      _pendingKeyId = key.keyId;
      _conflictText = null;
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pendingKeyId;
    return AlertDialog(
      key: const Key('shortcut-capture-dialog'),
      title: Text('修改快捷键 · ${playerShortcutLabel(widget.id)}'),
      content: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('请直接按下新的按键（单键）'),
            const SizedBox(height: 8),
            Text(
              pending == null
                  ? '等待按键…'
                  : '当前捕获：${logicalKeyDisplayName(pending)}',
              key: const Key('shortcut-capture-current'),
            ),
            if (_conflictText != null) ...[
              const SizedBox(height: 8),
              Text(
                _conflictText!,
                key: const Key('shortcut-conflict-warning'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('shortcut-capture-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('shortcut-capture-confirm'),
          onPressed: pending == null
              ? null
              : () async {
                  final conflict = widget.shortcuts.conflictOf(
                    widget.id,
                    pending,
                  );
                  if (conflict != null) {
                    setState(() {
                      _conflictText =
                          '与「${playerShortcutLabel(conflict)}」冲突，未保存，请换一个按键';
                    });
                    return;
                  }
                  final next = widget.shortcuts.rebind(widget.id, pending);
                  await next.save(widget.store);
                  widget.onSaved(next);
                  if (context.mounted) Navigator.of(context).pop();
                },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
