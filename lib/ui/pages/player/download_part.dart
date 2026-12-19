part of '../player_page.dart';

/// 播放器「下载视频」：把当前集保存到边播缓存目录下的 downloads/。
///
/// 下载地址与播放器实际取流地址是同一条：先按播放器的规则包一层本地中继
/// （Referer / UA / Cookie / 网盘凭据都由中继注入），再交给下载任务。
/// 磁力线路则交给已有的 aria2 下载管理器，避免重复建任务。
extension _PlayerDownloadExt on _PlayerPageState {
  Future<void> _downloadCurrentVideo() async {
    if (_app.familyRestrictedActive) {
      _toast('当前档案限制了下载');
      return;
    }
    final cached = _currentPlay;
    // 切集取链过程中 _currentPlay 仍指旧集，按新集重新解析，避免下错文件。
    final current = (cached != null && _currentPlayIndex == _index)
        ? cached
        : await _resolve(_index);
    if (current == null || !current.playable) {
      _toast('还没有可下载的播放地址');
      return;
    }
    if (!mounted) return;
    final rawEpisode = _index >= 0 && _index < _episodes.length
        ? _episodes[_index].url
        : '';
    if (rawEpisode.toLowerCase().startsWith('magnet:')) {
      await _downloadMagnet(rawEpisode);
      return;
    }
    if (_looksLikeDashUrl(current.url)) {
      _toast('DASH 线路暂不支持下载，请换 HLS / MP4 线路');
      return;
    }
    final prepared = _app.preparePlay(current);
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(prepared.url)) {
      _toast('当前线路不是可直接下载的地址');
      return;
    }
    final title = '${_detail.name} $_episodeName'.trim();
    final identity = _downloadIdentityFor(current);
    final VideoDownloadTask task;
    try {
      task = _app.videoDownloads.start(
        title: title,
        url: prepared.url,
        sourceUrl: current.url,
        headers: current.headers,
        provider: _app.providerForPlay(current),
        hls: looksLikeHlsUrl(current.url) || looksLikeHlsUrl(prepared.url),
        identity: identity,
        resourceKind: DownloadResourceKind.offlineCopy,
      );
    } on StateError catch (e) {
      _toast(e.message);
      return;
    } on ArgumentError catch (e) {
      _toast('无法建立可信的下载身份：${e.message}');
      return;
    }
    _toast('开始下载：$title');
    await showVideoDownloadDialog(context, title: title, task: task);
  }

  /// 批量选集下载：按稳定身份入队，成功后可在下载管理中重启恢复。
  Future<void> _downloadSelectedEpisodes() async {
    if (_app.familyRestrictedActive) {
      _toast('当前档案限制了下载');
      return;
    }
    if (_episodes.isEmpty) {
      _toast('当前没有可下载的剧集');
      return;
    }
    if (_live) {
      _toast('直播不支持批量下载');
      return;
    }
    final selected = <int>{if (_index >= 0) _index};
    final picked = await showDialog<Set<int>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('批量下载选集'),
          content: SizedBox(
            width: 520,
            height: 440,
            child: ListView.builder(
              itemCount: _episodes.length,
              itemBuilder: (_, i) {
                final name = _episodes[i].name.trim().isEmpty
                    ? '第 ${i + 1} 集'
                    : _episodes[i].name;
                return CheckboxListTile(
                  dense: true,
                  value: selected.contains(i),
                  title: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onChanged: (value) => setLocal(() {
                    if (value == true) {
                      selected.add(i);
                    } else {
                      selected.remove(i);
                    }
                  }),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(selected),
              child: Text('下载 ${selected.length} 集'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final items = <DownloadBatchItem>[];
    var skipped = 0;
    for (final index in picked.toList()..sort()) {
      if (!mounted) return;
      final rawUrl = _episodes[index].url;
      if (rawUrl.toLowerCase().startsWith('magnet:')) {
        skipped++;
        continue;
      }
      final play =
          (index == _index &&
              _currentPlay != null &&
              _currentPlayIndex == _index)
          ? _currentPlay!
          : await _resolve(index);
      if (play == null || !play.playable || _looksLikeDashUrl(play.url)) {
        skipped++;
        continue;
      }
      final prepared = _app.preparePlay(play);
      if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(prepared.url)) {
        skipped++;
        continue;
      }
      final identity = _downloadIdentityAt(index, play);
      if (identity == null) {
        skipped++;
        continue;
      }
      final name = _episodes[index].name.trim();
      items.add(
        DownloadBatchItem(
          title: '${_detail.name} $name'.trim(),
          url: prepared.url,
          sourceUrl: play.url,
          headers: play.headers,
          provider: _app.providerForPlay(play),
          hls: looksLikeHlsUrl(play.url) || looksLikeHlsUrl(prepared.url),
          identity: identity,
          resourceKind: DownloadResourceKind.offlineCopy,
        ),
      );
    }
    if (items.isEmpty) {
      _toast('没有可加入下载的剧集（跳过 $skipped 集）');
      return;
    }
    final result = _app.videoDownloads.enqueueBatch(items);
    _toast(
      '已加入 ${result.added} 集，重复 ${result.duplicates} 集，'
      '失败 ${result.failed} 集${skipped > 0 ? '，跳过 $skipped 集' : ''}',
    );
  }

  /// 单集下载的稳定身份；剧集 token 不可信时返回 null（记录归为旧任务，
  /// 儿童不可见），绝不用数组下标或标题冒充身份。
  DownloadRequestIdentity? _downloadIdentityFor(PlayResult current) =>
      _downloadIdentityAt(_index, current);

  DownloadRequestIdentity? _downloadIdentityAt(int index, PlayResult play) {
    final siteKey = _detail.sourceKey.isNotEmpty
        ? _detail.sourceKey
        : _site.key;
    final workId = '$siteKey|${_detail.id}';
    final rawName = index >= 0 && index < _episodes.length
        ? _episodes[index].name
        : '';
    final episodeName = rawName.trim().isEmpty ? '正片' : rawName.trim();
    final token = canonicalEpisodeTokenForName(
      episodeName,
      index,
      singleVideo: _episodes.length == 1,
    );
    if (token.isEmpty) return null;
    return DownloadRequestIdentity(
      memberId: _sessionViewerId.value,
      scopeKind: 'subscription',
      subscriptionId: _sessionProfileId.isEmpty ? 'default' : _sessionProfileId,
      workId: workId,
      episodeToken: token,
      versionId: _episodeVersionId,
      sourceKey: siteKey,
      vodId: _detail.id,
      provider: _app.providerForPlay(play),
    );
  }

  Future<void> _downloadMagnet(String magnet) async {
    final manager = _app.downloadManager;
    if (!manager.available) {
      _toast('磁力下载只在桌面版可用');
      return;
    }
    final info = parseMagnet(magnet);
    if (info == null) {
      _toast('磁力链接格式无法识别');
      return;
    }
    final existed = manager.tasks.any(
      (task) => task.infoHash == info.infoHash && !task.isFinished,
    );
    if (existed) {
      _toast('这个磁力已经在下载管理中');
      return;
    }
    try {
      await manager.add(magnet);
      _toast('已加入下载管理：${_detail.name}');
    } catch (e) {
      _toast('加入下载失败：$e');
    }
  }
}
