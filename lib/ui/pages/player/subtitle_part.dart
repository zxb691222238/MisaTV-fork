part of '../player_page.dart';

extension _PlayerSubtitleExt on _PlayerPageState {
  String get _subtitleResource => '${_detail.sourceKey}|${_detail.id}';

  /// 偏移键带订阅与稳定集名：同一作品在不同订阅/剧集重排时不串用。
  String get _offsetResource =>
      '$_sessionProfileId|${_detail.sourceKey}|${_detail.id}';
  String get _offsetEpisode =>
      '${_episodeKey(_index)}@${widget.session.persistentEpisodeIndex(_episodes, _index)}';
  int get _subtitleEpisodeNumber =>
      widget.session.persistentEpisodeIndex(_episodes, _index) + 1;
  String get _subtitleEpisode => _subtitleEpisodeNumber.toString();
  bool get _embeddedEnabled => _isDesktop && _mdkEnabled && !_live;

  void _resetSubtitles() {
    _subtitleSeq++;
    _subtitlePreviewSeq++;
    _clearIncognitoSubtitleFiles();
    _clearAssistSubtitleFiles();
    _subtitleTracks = const [];
    _activeSubtitle = null;
    _subtitleMode = 'auto';
    _subtitleStatus = '';
    _subtitleOffsetMs = 0;
    _subtitleSourceText = null;
    _subtitleSourcePath = null;
    _subtitleSourceName = '';
    _subtitleOffsetAvailable = false;
  }

  String _subtitleOffsetKeyFor({
    required String resource,
    required String episode,
    required String? versionId,
  }) => SubtitleOffsetStore.keyFor(
    resource: resource,
    episode: episode,
    versionId: versionId,
  );

  Future<String> _writeShiftedSubtitleFile({
    required String text,
    required int offsetMs,
    required String originalName,
  }) async {
    if (_ephemeral) {
      final path = await SubtitleOffsetFiles.writeEphemeral(
        text: text,
        offsetMs: offsetMs,
        originalName: originalName,
        seq: ++_subtitleShiftSeq,
      );
      _trackIncognitoSubtitle(path);
      return path;
    }
    return SubtitleOffsetFiles.writeShifted(
      text: text,
      offsetMs: offsetMs,
      originalName: originalName,
      seq: ++_subtitleShiftSeq,
    );
  }

  /// 字幕偏移即时预览：生成偏移副本并切到内核外挂字幕（不改写源文件）。
  Future<void> _previewSubtitleOffset(
    VideoPlayerController controller,
    int offsetMs,
  ) async {
    final text = _subtitleSourceText;
    if (text == null) return;
    final token = ++_subtitlePreviewSeq;
    final open = _openSeq;
    final subSeq = _subtitleSeq;
    bool stillCurrent() =>
        mounted &&
        identical(controller, _controller) &&
        token == _subtitlePreviewSeq &&
        open == _openSeq &&
        subSeq == _subtitleSeq;
    if (!stillCurrent()) return;
    try {
      String applyPath;
      if (offsetMs == 0 && _subtitleSourcePath != null) {
        applyPath = _subtitleSourcePath!;
      } else {
        applyPath = await _writeShiftedSubtitleFile(
          text: text,
          offsetMs: offsetMs,
          originalName: _subtitleSourceName,
        );
      }
      if (!stillCurrent()) return;
      PlayerKernelHooks.setExternalSubtitle(controller, applyPath);
      PlayerKernelHooks.setSubtitleTracks(controller, const [0]);
      if (!mounted) return;
      _setState(() => _subtitleOffsetMs = offsetMs);
    } catch (_) {
      if (stillCurrent()) _toast('字幕偏移预览失败，请检查字幕文件与存储权限');
    }
  }

  Future<void> _commitSubtitleOffset(
    VideoPlayerController controller,
    int offsetMs,
  ) async {
    final viewerId = _sessionViewerId;
    final key = _subtitleOffsetKeyFor(
      resource: _offsetResource,
      episode: _offsetEpisode,
      versionId: _episodeVersionId,
    );
    await _previewSubtitleOffset(controller, offsetMs);
    if (!mounted || !identical(controller, _controller)) return;
    if (_ephemeral) {
      _toast('无痕会话不保存字幕偏移（本次播放仍生效）');
      return;
    }
    final ok = await SubtitleOffsetStore(
      _app.store,
      viewerId: viewerId,
    ).setOffset(key, offsetMs, incognito: false);
    if (!mounted) return;
    if (!ok) {
      _toast('字幕偏移已在本次生效，但保存失败');
      return;
    }
    _toast(
      offsetMs == 0
          ? '字幕偏移已归零'
          : '字幕偏移已保存：${offsetMs > 0 ? '+' : ''}$offsetMs ms',
    );
  }

  // 历史字幕写文件、打开选择器期间可能切集、换源或再次选轨。
  bool Function() _subtitleGuard(VideoPlayerController controller) {
    final open = _openSeq;
    final seq = _subtitleSeq;
    return () =>
        mounted &&
        open == _openSeq &&
        seq == _subtitleSeq &&
        identical(controller, _controller);
  }

  void _readSubtitleTracks(VideoPlayerController controller) {
    try {
      final streams = compatMediaInfo(controller.getMediaInfo())?.subtitle;
      if (streams == null || streams.isEmpty) return;
      _subtitleTracks = [
        for (final (index, stream) in streams.indexed)
          EmbeddedSubtitle(index, stream.metadata, stream.codec),
      ];
      AppLog.i(
        'subtitle',
        '内嵌字幕 ${_subtitleTracks.length} 条：'
            '${_subtitleTracks.map((t) => "${t.index}:${t.language}/${t.codec}").join(", ")}',
      );
    } catch (e) {
      AppLog.i('subtitle', '无法读取内嵌字幕：${e.runtimeType}');
    }
  }

  Future<void> _autoRestoreSubtitle(VideoPlayerController controller) async {
    if (!mounted || controller != _controller) return;
    if (_embeddedEnabled) _readSubtitleTracks(controller);
    final choice = _embeddedEnabled
        ? _app.playerSubtitleChoiceFor(_subtitleResource, _subtitleEpisode)
        : _app.subtitleChoiceFor(_subtitleResource, _subtitleEpisode);
    if (!_embeddedEnabled && (choice == null || !choice.containsKey('p'))) {
      return;
    }
    await _selectSubtitle(
      controller,
      choice ?? const {'mode': 'auto'},
      restore: true,
    );
  }

  Future<void> _showSubtitlePanel() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      _toast('播放器还没准备好，稍后再试');
      return;
    }
    final current = _subtitleGuard(controller);
    var choice = <String, String>{'mode': 'online'};
    if (_embeddedEnabled) {
      if (_subtitleTracks.isEmpty) _readSubtitleTracks(controller);
      final originalOffset = _subtitleOffsetMs;
      final hadExternal = _subtitleSourceText != null;
      final selected = await showPlayerSubtitleMenu(
        context,
        tracks: _subtitleTracks,
        mode: _subtitleMode,
        activeIndex: _activeSubtitle,
        status: _subtitleStatus,
        offsetMs: originalOffset,
        offsetEnabled: _subtitleOffsetAvailable,
        onOffsetPreview: (ms) {
          unawaited(_previewSubtitleOffset(controller, ms));
        },
      );
      if (!current()) return;
      if (selected == null) {
        // 取消/关闭菜单：把试听偏移恢复到打开菜单前的状态。
        if (hadExternal) {
          unawaited(_previewSubtitleOffset(controller, originalOffset));
        }
        return;
      }
      if (selected['mode'] == 'offset') {
        final ms = int.tryParse(selected['ms'] ?? '') ?? originalOffset;
        await _commitSubtitleOffset(controller, ms);
        return;
      }
      choice = selected;
    }
    SubtitleFile? file;
    if (choice['mode'] == 'local') {
      try {
        final path = await FileDialogService.pickFile(
          types: const [
            XTypeGroup(label: '字幕', extensions: ['srt', 'ass', 'ssa', 'vtt']),
          ],
        );
        if (path == null || !current()) return;
        choice['path'] = path;
      } catch (_) {
        if (current()) _toast('无法打开字幕文件选择器');
        return;
      }
    } else if (choice['mode'] == 'online') {
      if (!mounted) return;
      final pick = await showSubtitlePanel(
        context,
        service: _app.subtitleService,
        query: SubtitleQuery(
          title: _detail.name,
          year: int.tryParse(_detail.year),
          episode: int.tryParse(epOf(_episodeName)) ?? _subtitleEpisodeNumber,
          rawName: _episodeName,
        ),
        currentName: _subtitleStatus,
        onClear: () {
          if (!current()) return;
          if (_embeddedEnabled) {
            unawaited(_selectSubtitle(controller, const {'mode': 'off'}));
            return;
          }
          // 移动端仍只清除本次外挂字幕，不把关闭状态写入跨集记忆。
          try {
            PlayerKernelHooks.setExternalSubtitle(controller, '');
            PlayerKernelHooks.setSubtitleTracks(controller, const []);
          } catch (_) {
            // 非 fvp 内核没有字幕轨接口。
          }
          _setState(_resetSubtitles);
        },
      );
      if (pick == null || !current()) return;
      file = pick.file;
      choice.addAll({
        'p': pick.candidate.providerId,
        'i': pick.candidate.id,
        'n': file.name,
      });
    }
    await _selectSubtitle(controller, choice, file: file);
  }

  SubtitleFile? _cachedSubtitle(Map<String, String> choice) {
    final candidate = SubtitleCandidate(
      providerId: choice['p'] ?? '',
      providerName: '',
      id: choice['i'] ?? '',
      title: choice['n'] ?? '',
      language: '',
      format: '',
      downloadUrl: '',
    );
    if (candidate.id.isEmpty || candidate.providerId.isEmpty) return null;
    final cached = _app.subtitleService.cachedChoices(candidate);
    return SubtitleChoice.restoreFile(cached, candidate.title);
  }

  Future<String> _writeOnlineSubtitle(SubtitleFile file) async {
    if (_ephemeral) {
      // 无痕：写系统临时目录、文件名不含原字幕名，由播放页在切轨/退出时删除。
      final path = await SubtitleOffsetFiles.writeEphemeral(
        text: file.text,
        offsetMs: 0,
        originalName: file.name,
        seq: ++_subtitleShiftSeq,
      );
      _trackIncognitoSubtitle(path);
      return path;
    }
    final support = await getApplicationSupportDirectory();
    final dir = await Directory(p.join(support.path, 'subtitles'))
        .create(recursive: true);
    final ext = switch (file.format.toLowerCase()) {
      'ass' || 'ssa' => 'ass',
      'vtt' => 'vtt',
      _ => 'srt',
    };
    final target = File(
      p.join(dir.path, 'current-${DateTime.now().microsecondsSinceEpoch}.$ext'),
    );
    await target.writeAsString(file.text);
    return target.path;
  }

  Future<void> _selectSubtitle(
    VideoPlayerController controller,
    Map<String, String> choice, {
    SubtitleFile? file,
    bool restore = false,
  }) async {
    _subtitleSeq++;
    _clearAssistSubtitleFiles();
    final current = _subtitleGuard(controller);
    final mode = choice['mode'] ?? 'online';
    final resource = _subtitleResource;
    final episode = _subtitleEpisode;
    final versionId = _episodeVersionId;
    final boundViewer = _sessionViewerId;
    try {
      if (mode == 'local' || mode == 'online') {
        String? path;
        String? rawText;
        String displayName = '';
        if (mode == 'local') {
          final sourcePath = choice['path'] ?? '';
          try {
            final text = await SubtitleOffsetFiles.readSubtitleText(sourcePath);
            if (text != null && text.isNotEmpty) {
              path = sourcePath;
              displayName = p.basename(sourcePath);
              rawText = text;
            }
          } catch (_) {
            // 文件不存在/不可读：按字幕已失效处理。
            rawText = null;
          }
        } else {
          file ??= _cachedSubtitle(choice);
          if (file != null) {
            path = await _writeOnlineSubtitle(file);
            rawText = file.text;
            displayName = file.name;
          }
        }
        if (!current()) return;
        if (path == null) throw const FormatException('字幕文件已失效');
        if (displayName.isEmpty) displayName = p.basename(path);
        // 偏移按成员 + 订阅 + 作品/稳定集名/可信版本读取；
        // 换集/换版本/换成员/换订阅互不串用。旧键（source|id + 集号）只做迁移读取。
        final offsetKey = _subtitleOffsetKeyFor(
          resource: _offsetResource,
          episode: _offsetEpisode,
          versionId: versionId,
        );
        final legacyOffsetKey = _subtitleOffsetKeyFor(
          resource: resource,
          episode: episode,
          versionId: versionId,
        );
        final offsetStore = SubtitleOffsetStore(
          _app.store,
          viewerId: boundViewer,
        );
        var storedOffset = rawText == null
            ? 0
            : offsetStore.offsetMsFor(offsetKey);
        if (storedOffset == 0 && rawText != null) {
          final legacy = offsetStore.offsetMsFor(legacyOffsetKey);
          if (legacy != 0) {
            storedOffset = legacy;
            // 旧键迁移到新键，之后切订阅/重排不会读错。
            unawaited(offsetStore.setOffset(offsetKey, legacy));
          }
        }
        final applyPath = storedOffset != 0 && rawText != null
            ? await _writeShiftedSubtitleFile(
                text: rawText,
                offsetMs: storedOffset,
                originalName: displayName,
              )
            : path;
        if (!current()) return;
        _subtitleSourceText = rawText;
        _subtitleSourcePath = path;
        _subtitleSourceName = displayName;
        _subtitleOffsetAvailable = rawText != null;
        _subtitleOffsetMs = rawText != null ? storedOffset : 0;
        PlayerKernelHooks.setExternalSubtitle(controller, applyPath);
        // 外挂源的序号独立于内嵌字幕，不能沿用之前的中文轨序号。
        PlayerKernelHooks.setSubtitleTracks(controller, const [0]);
        _setState(() {
          _activeSubtitle = null;
          _subtitleMode = mode;
          final baseName = file?.name ?? displayName;
          _subtitleStatus = baseName.isEmpty ? '外挂字幕' : baseName;
          if (_subtitleOffsetMs != 0) {
            final sign = _subtitleOffsetMs > 0 ? '+' : '';
            _subtitleStatus =
                '$_subtitleStatus · 偏移 $sign${_subtitleOffsetMs}ms';
          }
        });
        final health = file?.health;
        if (health != null && health.isLikelySummary) {
          _toast(
            '字幕已载入，但这是摘要字幕（${health.averageGapSeconds.round()}s/条，'
            '共 ${health.entries} 条），画面与文字可能不同步',
          );
        } else if (!restore) {
          _toast('字幕已载入：$_subtitleStatus');
        }
      } else {
        _selectEmbedded(controller, choice);
      }
    } catch (error) {
      if (!current()) return;
      AppLog.i('subtitle', '字幕选择失败 mode=$mode ${error.runtimeType}');
      if (!restore) {
        _toast('字幕切换失败，请检查文件或选择其他轨道');
      } else if (_embeddedEnabled && (mode == 'local' || mode == 'online')) {
        await _selectSubtitle(controller, const {
          'mode': 'auto',
        }, restore: true);
      }
      return;
    }
    if (!restore && current()) {
      try {
        await _app.savePlayerSubtitleChoice(resource, episode, choice);
      } catch (_) {
        if (current()) _toast('字幕已切换，但未能保存选择');
      }
    }
  }

  void _selectEmbedded(
    VideoPlayerController controller,
    Map<String, String> choice,
  ) {
    _clearAssistSubtitleFiles();
    final track = EmbeddedSubtitle.select(_subtitleTracks, choice);
    final off = choice['mode'] == 'off';
    final external = _subtitleMode == 'online' || _subtitleMode == 'local';
    if (external) PlayerKernelHooks.setExternalSubtitle(controller, '');
    if (track != null || off || external) {
      PlayerKernelHooks.setSubtitleTracks(
        controller,
        track == null ? const [] : [track.index],
      );
    }
    _subtitleSourceText = null;
    _subtitleSourcePath = null;
    _subtitleSourceName = '';
    _subtitleOffsetAvailable = false;
    _subtitleOffsetMs = 0;
    _setState(() {
      _activeSubtitle = track?.index;
      _subtitleStatus = track == null
          ? ''
          : '${track.displayName(_subtitleTracks)} · 轨道 ${track.index + 1}';
      _subtitleMode = off
          ? 'off'
          : choice['mode'] == 'embedded' &&
                track != null &&
                mapEquals(track.choice(_subtitleTracks), choice)
          ? 'embedded'
          : 'auto';
    });
    AppLog.i('subtitle', '选轨 mode=$_subtitleMode index=$_activeSubtitle');
  }
}
