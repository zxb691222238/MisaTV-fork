import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../core/errors/app_error.dart';
import '../../models/media_server.dart';
import '../../models/viewer_identity.dart';
import '../../models/vod.dart';
import '../../services/file_dialog_service.dart';
import '../../services/media/local_media_scan_source.dart';
import '../../services/media/media_library_index.dart';
import '../../services/media/media_library_service.dart';
import '../../services/media/media_server_service.dart';
import '../../services/media/media_server_playback.dart';
import '../../services/media/media_server_sync.dart';
import '../../services/media/media_server_sync_service.dart';
import '../../services/viewer/member_runtime.dart';
import '../../state/app_state.dart';
import '../raw_play.dart';
import '../widgets/app_title_bar.dart';
import '../widgets/empty_state.dart';
import '../widgets/media_library/local_media_playback.dart';
import 'media_library_index_page.dart';

/// 媒体库：Emby / Jellyfin 服务器 + 本地文件夹。
class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({super.key});

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage> {
  bool _localTab = false;

  String? _serverId;
  String _libraryId = '';
  List<MediaLibrary> _libraries = const [];
  List<MediaItem> _items = const [];
  bool _loading = false;
  String _error = '';
  String _search = '';

  final TextEditingController _searchController = TextEditingController();

  MediaLibraryController? _local;
  MediaServerSyncService? _sync;
  MediaServerBinding? _binding;
  bool _syncBusy = false;
  String _lastMemberId = '';
  bool _seeded = false;
  AppState? _app;

  @override
  void dispose() {
    _searchController.dispose();
    _app?.removeListener(_onAppChanged);
    _local?.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    final app = AppScope.of(context);
    _app = app;
    _lastMemberId = app.activeViewerId.value;
    _local = MediaLibraryController(
      repository: MediaLibraryRepository(app.store),
      libraryId: 'local',
      memberProvider: () => _currentMember(app),
      directoriesProvider: () => app.localMedia.dirs,
      sourceFactory: (directory, {authorized}) =>
          LocalDirectoryScanSource(directory, authorized: authorized),
    )..load();
    _sync = MediaServerSyncService(app.store, app.mediaServers);
    app.addListener(_onAppChanged);
    if (app.mediaServers.servers.isNotEmpty) {
      _openServer(app, app.mediaServers.servers.first);
    }
  }

  ViewerMemberRecord _currentMember(AppState app) {
    final runtime = app.viewerRuntime;
    final record = runtime?.memberById(app.activeViewerId);
    if (record != null) return record;
    return ViewerMemberRecord(
      id: app.activeViewerId,
      displayName: app.activeViewerId.isDefaultMember ? '默认成员' : '成员',
    );
  }

  void _onAppChanged() {
    final app = _app;
    if (app == null) return;
    _local?.refreshMember();
    final memberId = app.activeViewerId.value;
    if (memberId == _lastMemberId) return;
    // 切档：立即清掉上一成员的服务器内容与绑定视图，避免串档展示。
    _lastMemberId = memberId;
    setState(() {
      _serverId = null;
      _libraryId = '';
      _libraries = const [];
      _items = const [];
      _search = '';
      _searchController.clear();
      _error = '';
      _binding = null;
    });
  }

  String _describe(Object error) {
    if (error is MediaServerException ||
        error is AppException ||
        error is FormatException) {
      return '$error';
    }
    return describeAppError(error).message;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _refreshBinding(AppState app, MediaServer? server) {
    final sync = _sync;
    if (sync == null || server == null) {
      setState(() => _binding = null);
      return;
    }
    setState(
      () => _binding = sync.bindingFor(
        memberId: app.activeViewerId.value,
        serverId: server.id,
      ),
    );
  }

  Future<void> _openServer(AppState app, MediaServer server) async {
    setState(() {
      _serverId = server.id;
      _libraryId = '';
      _libraries = const [];
      _items = const [];
      _search = '';
      _searchController.clear();
      _loading = true;
      _error = '';
    });
    _refreshBinding(app, server);
    try {
      final libraries = await app.mediaServers.libraries(server);
      if (!mounted || _serverId != server.id) return;
      setState(() => _libraries = libraries);
      final first = libraries.isNotEmpty ? libraries.first.id : '';
      await _loadItems(app, server, parentId: first);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _describe(e);
      });
    }
  }

  Future<void> _loadItems(
    AppState app,
    MediaServer server, {
    required String parentId,
    String search = '',
  }) async {
    setState(() {
      if (search.isEmpty) _libraryId = parentId;
      _loading = true;
      _error = '';
    });
    try {
      final items = await app.mediaServers.items(
        server,
        parentId: parentId,
        search: search,
      );
      if (!mounted || _serverId != server.id) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _describe(e);
      });
    }
  }

  Future<void> _openSeries(
    AppState app,
    MediaServer server,
    MediaItem series,
  ) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final episodes = await app.mediaServers.episodes(server, series.id);
      if (!mounted) return;
      setState(() => _loading = false);
      if (episodes.isEmpty) {
        _toast('这部剧还没有可播放的集');
        return;
      }
      final picked = await showModalBottomSheet<MediaItem>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(series.name),
                  subtitle: Text('${episodes.length} 集'),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView.builder(
                    itemCount: episodes.length,
                    itemBuilder: (context, index) {
                      final episode = episodes[index];
                      return ListTile(
                        dense: true,
                        title: Text(_episodeTitle(episode)),
                        subtitle: episode.played
                            ? const Text('已看完')
                            : (episode.positionMs > 0
                                  ? Text(
                                      '上次看到 ${_durationText(episode.positionMs)}',
                                    )
                                  : null),
                        onTap: () => Navigator.of(ctx).pop(episode),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      if (picked == null || !mounted) return;
      await _play(app, server, picked, siblings: episodes, title: series.name);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _toast('读取剧集失败：${_describe(e)}');
    }
  }

  Future<void> _play(
    AppState app,
    MediaServer server,
    MediaItem item, {
    List<MediaItem>? siblings,
    String? title,
  }) async {
    if (!(_local?.allowed ?? false)) {
      _toast(_local?.blockedReason ?? '当前档案无权访问媒体库');
      return;
    }
    final list = (siblings ?? [item]).where((e) => e.isPlayable).toList();
    if (list.isEmpty) {
      _toast('该条目没有可播放的媒体');
      return;
    }
    final index = list.indexWhere((e) => e.id == item.id);
    final episodes = [
      for (final entry in list)
        Episode(
          name: _episodeTitle(entry),
          url: app.mediaServers.streamUrl(server, entry),
        ),
    ];
    final binding = _binding;
    var startPositionMs = 0;
    final sync = _sync;
    final local = localProgressOf(
      app.history,
      serverId: server.id,
      itemId: item.id,
    );
    final canSync =
        sync != null &&
        binding != null &&
        sync.isEnabled(binding.bindingId) &&
        !(_local?.incognito ?? false);
    if (canSync) {
      final remote = await sync.pull(
        server: server,
        bindingId: binding.bindingId,
        itemId: item.id,
        expectedMemberId: app.activeViewerId.value,
        stillAuthorized: () => _local?.allowed ?? false,
        allowReport: !(_local?.incognito ?? false),
      );
      if (!mounted) return;
      final decision = sync.decide(
        bindingId: binding.bindingId,
        itemId: item.id,
        remote: remote,
        localPositionMs: local?.positionMs ?? 0,
        localUpdatedAtMs: local?.updatedAtMs ?? 0,
        localPlayed: local?.played ?? false,
      );
      final plan = planMediaServerResume(decision: decision, local: local);
      if (plan.needsChoice) {
        final picked = await _showResumeChoice(
          item: item,
          local: plan.local,
          remote: plan.remote,
          reason: plan.reason,
        );
        if (!mounted || picked == null) return;
        startPositionMs = picked;
      } else {
        startPositionMs = plan.positionMs;
        if (plan.action == MediaServerResumeAction.useRemote) {
          _toast('已按远端进度继续：${_durationText(plan.positionMs)}');
        }
      }
    } else if (local != null && local.hasProgress && !local.played) {
      startPositionMs = local.positionMs;
    }
    final capture = _ServerPlayCapture(
      memberId: app.activeViewerId.value,
      serverId: server.id,
      bindingId: binding?.bindingId ?? '',
      itemIds: {for (final entry in list) entry.id},
      itemLabels: {for (final entry in list) entry.id: _episodeTitle(entry)},
      startedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await openRawPlayback(
      context,
      title: title ?? item.seriesName.ifEmpty(item.name),
      subtitle: '${server.kind.label} · ${server.name}',
      episodes: episodes,
      initialIndex: index < 0 ? 0 : index,
      sourceKey: 'media:${server.id}',
      flag: server.name,
      startPositionMs: startPositionMs < 0 ? 0 : startPositionMs,
    );
    if (!mounted) return;
    await _reportAfterPlayback(app, server, capture);
  }

  /// 冲突或远端已看时由用户选择起播位置；取消返回 null，不播放。
  Future<int?> _showResumeChoice({
    required MediaItem item,
    required MediaServerLocalProgress? local,
    required MediaServerRemoteProgress? remote,
    required String reason,
  }) async {
    final options = <({String label, int position})>[];
    if (remote != null && !remote.played && remote.positionMs > 0) {
      options.add((
        label: '按远端进度继续 ${_durationText(remote.positionMs)}',
        position: remote.positionMs,
      ));
    }
    if (local != null && local.hasProgress && !local.played) {
      options.add((
        label: '按本机进度继续 ${_durationText(local.positionMs)}',
        position: local.positionMs,
      ));
    }
    options.add((label: '从头播放', position: 0));
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('media-server-resume-choice'),
        title: Text('「${item.name}」从哪里继续？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              reason.isEmpty ? '本地与远端进度不一致，请选择。' : reason,
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final option in options)
              ListTile(
                dense: true,
                title: Text(option.label),
                onTap: () => Navigator.of(ctx).pop(option.position),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    return picked;
  }

  /// 播放返回后只认本次开始之后写入的实际条目；旧历史不算本次观看结束。
  Future<void> _reportAfterPlayback(
    AppState app,
    MediaServer server,
    _ServerPlayCapture capture,
  ) async {
    final sync = _sync;
    final binding = _binding;
    if (sync == null || binding == null) return;
    if (capture.bindingId.isEmpty || binding.bindingId != capture.bindingId) {
      return;
    }
    if (app.activeViewerId.value != capture.memberId ||
        binding.memberId != capture.memberId) {
      return;
    }
    if (!sync.isEnabled(binding.bindingId)) return;
    if (!(_local?.allowed ?? false)) return;
    final outcome = resolveMediaServerPlaybackOutcome(
      history: app.history,
      serverId: server.id,
      itemIds: capture.itemIds,
      startedAtMs: capture.startedAtMs,
      episodeLabels: capture.itemLabels,
    );
    if (outcome == null) return;
    final flush = await sync.reportPlaybackEnded(
      server: server,
      binding: binding,
      memberId: capture.memberId,
      itemId: outcome.itemId,
      positionMs: outcome.positionMs,
      played: outcome.played,
      allowReport: !(_local?.incognito ?? false),
      stillAuthorized: () => _local?.allowed ?? false,
    );
    if (!mounted) return;
    setState(() {});
    if (flush.sent > 0) _toast('已同步 ${flush.sent} 条观看进度');
  }

  Future<void> _addLocalDir(AppState app) async {
    final dir = await FileDialogService.pickDirectory();
    if (dir == null || !mounted) return;
    try {
      await app.addLocalMediaDir(dir);
      _local?.refreshMember();
      setState(() {});
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _bindServer(AppState app, MediaServer server) async {
    final sync = _sync;
    if (sync == null) return;
    if (server.userId.trim().isEmpty) {
      _toast('先填写服务器用户 ID，才能把服务器账号绑定到当前成员');
      return;
    }
    final binding = await sync.bind(
      memberId: app.activeViewerId.value,
      server: server,
      serverUserId: server.userId,
      serverUserName: server.userName,
    );
    if (!mounted) return;
    setState(() => _binding = binding);
    _toast('已绑定当前成员；进度同步保持关闭，需手动开启');
  }

  Future<void> _unbindServer(AppState app) async {
    final sync = _sync;
    final binding = _binding;
    if (sync == null || binding == null) return;
    await sync.unbind(binding.bindingId);
    if (!mounted) return;
    setState(() => _binding = null);
    _toast('已解绑，待发送队列已丢弃');
  }

  Future<void> _toggleSync(bool enabled) async {
    final sync = _sync;
    final binding = _binding;
    if (sync == null || binding == null) return;
    await sync.setEnabled(binding.bindingId, enabled);
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _flushSync(AppState app, MediaServer server) async {
    final sync = _sync;
    final binding = _binding;
    if (sync == null || binding == null || _syncBusy) return;
    setState(() => _syncBusy = true);
    final outcome = await sync.flush(
      server: server,
      bindingId: binding.bindingId,
      expectedMemberId: app.activeViewerId.value,
      stillAuthorized: () => _local?.allowed ?? false,
      allowReport: !(_local?.incognito ?? false),
    );
    if (!mounted) return;
    setState(() => _syncBusy = false);
    final status = sync.statusOf(binding.bindingId);
    _toast(
      outcome.skipped
          ? (outcome.reason.isNotEmpty
                ? outcome.reason
                : (status.lastSkippedReason.isEmpty
                      ? '同步已关闭'
                      : status.lastSkippedReason))
          : '发送 ${outcome.sent}，失败 ${outcome.failed}，待发 ${outcome.remaining}',
    );
  }

  Future<void> _pullSync(MediaServer server) async {
    final sync = _sync;
    final binding = _binding;
    if (sync == null || binding == null || _syncBusy) return;
    MediaItem? target;
    for (final item in _items) {
      if (item.isPlayable) {
        target = item;
        break;
      }
    }
    if (target == null) {
      _toast('当前列表没有可拉取进度的条目');
      return;
    }
    setState(() => _syncBusy = true);
    final remote = await sync.pull(
      server: server,
      bindingId: binding.bindingId,
      itemId: target.id,
      expectedMemberId: _lastMemberId,
      stillAuthorized: () => _local?.allowed ?? false,
      allowReport: !(_local?.incognito ?? false),
    );
    if (!mounted) return;
    setState(() => _syncBusy = false);
    if (remote == null) {
      _toast('拉取失败：${sync.statusOf(binding.bindingId).lastError}');
      return;
    }
    _toast(
      remote.played
          ? '远端已看完「${target.name}」'
          : '远端进度 ${_durationText(remote.positionMs)}'
                '${remote.durationMs > 0 ? ' / ${_durationText(remote.durationMs)}' : ''}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final servers = app.mediaServers.servers;
    MediaServer? server;
    for (final item in servers) {
      if (item.id == _serverId) {
        server = item;
        break;
      }
    }
    final local = _local;
    final blocked = local != null && !local.allowed;
    return Scaffold(
      appBar: AppBar(
        title: _localTab
            ? const Text('本地视频')
            : (server == null ? const Text('媒体库') : Text(server.name)),
        actions: [
          if (!_localTab && server != null && !blocked)
            IconButton(
              tooltip: '返回服务器列表',
              onPressed: () => setState(() {
                _serverId = null;
                _items = const [];
                _libraries = const [];
                _binding = null;
              }),
              icon: const Icon(Icons.dns_outlined),
            ),
          if (_localTab && !blocked)
            IconButton(
              tooltip: '稳定索引与纠错',
              onPressed: () => openMediaLibraryIndexPage(context),
              icon: const Icon(Icons.auto_awesome_motion_outlined),
            ),
          if (_localTab && !blocked)
            IconButton(
              tooltip: '添加文件夹',
              onPressed: () => _addLocalDir(app),
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
          if (!_localTab && !blocked)
            IconButton(
              tooltip: '添加服务器',
              onPressed: () => _editServer(app),
              icon: const Icon(Icons.add_rounded),
            ),
          const WindowChromeButtons(),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(52),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: false,
                  label: Text('媒体服务器'),
                  icon: Icon(Icons.dns_outlined, size: 18),
                ),
                ButtonSegment(
                  value: true,
                  label: Text('本地视频'),
                  icon: Icon(Icons.folder_outlined, size: 18),
                ),
              ],
              selected: {_localTab},
              onSelectionChanged: (value) {
                setState(() => _localTab = value.first);
              },
            ),
          ),
        ),
      ),
      body: blocked
          ? _buildBlocked(app, theme)
          : (_localTab
                ? _buildLocal(app, theme)
                : _buildServers(app, theme, servers, server)),
    );
  }

  Widget _buildBlocked(AppState app, ThemeData theme) {
    final local = _local;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 40),
      children: [
        EmptyState(
          icon: Icons.lock_outline_rounded,
          title: '私人媒体库已隐藏',
          message: local?.blockedReason ?? '当前档案无权访问私人媒体库',
        ),
        if (local != null && local.member?.kind != ViewerKind.child)
          SwitchListTile(
            key: const Key('media-allow-child-members'),
            title: const Text('允许儿童档案查看私人媒体库'),
            subtitle: const Text('默认关闭'),
            value: local.settings.allowChildMembers,
            onChanged: (value) => local.setAllowChildMembers(value),
          ),
      ],
    );
  }

  Widget _buildServers(
    AppState app,
    ThemeData theme,
    List<MediaServer> servers,
    MediaServer? server,
  ) {
    if (server == null) {
      if (servers.isEmpty) {
        return EmptyState(
          icon: Icons.dns_outlined,
          title: '还没有媒体服务器',
          message:
              '支持 Emby 与 Jellyfin：填写服务器地址与 API Key 后即可浏览、'
              '搜索并原画直通播放。',
          action: FilledButton.icon(
            onPressed: () => _editServer(app),
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加服务器'),
          ),
        );
      }
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          for (final item in servers)
            Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.4,
              ),
              child: ListTile(
                leading: Icon(
                  Icons.dns_outlined,
                  color: theme.colorScheme.primary,
                ),
                title: Text(item.name),
                subtitle: Text(
                  '${item.kind.label} · ${item.baseUrl}'
                  '${item.userName.isEmpty ? '' : ' · ${item.userName}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'edit') _editServer(app, item);
                    if (value == 'delete') _deleteServer(app, item);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'edit', child: Text('编辑')),
                    PopupMenuItem(value: 'delete', child: Text('删除')),
                  ],
                ),
                onTap: () => _openServer(app, item),
              ),
            ),
        ],
      );
    }

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error.isNotEmpty) {
      return EmptyState(
        icon: Icons.cloud_off_rounded,
        title: '读取失败',
        message: _error,
        action: FilledButton.tonalIcon(
          onPressed: () => _openServer(app, server),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('重试'),
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: _buildSyncCard(app, server, theme),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            controller: _searchController,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              hintText: '搜索媒体库',
              border: const OutlineInputBorder(),
              suffixIcon: _search.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清除搜索',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _search = '');
                        _loadItems(app, server, parentId: _libraryId);
                      },
                    ),
            ),
            onSubmitted: (value) {
              _search = value.trim();
              _loadItems(
                app,
                server,
                parentId: _search.isEmpty ? _libraryId : '',
                search: _search,
              );
            },
          ),
        ),
        if (_libraries.isNotEmpty && _search.isEmpty)
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _libraries.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final library = _libraries[index];
                return ChoiceChip(
                  label: Text(library.name),
                  selected: library.id == _libraryId,
                  onSelected: (_) =>
                      _loadItems(app, server, parentId: library.id),
                );
              },
            ),
          ),
        const SizedBox(height: 4),
        Expanded(
          child: _items.isEmpty
              ? const EmptyState(
                  icon: Icons.movie_outlined,
                  title: '这个媒体库是空的',
                  message: '换个媒体库，或用上方搜索。',
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 160,
                    childAspectRatio: 0.60,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemCount: _items.length,
                  itemBuilder: (context, index) {
                    final item = _items[index];
                    final image = app.mediaServers.imageUrl(server, item);
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        if (item.isSeries) {
                          _openSeries(app, server, item);
                        } else {
                          _play(
                            app,
                            server,
                            item,
                            siblings: _items
                                .where((e) => e.isPlayable)
                                .toList(),
                          );
                        }
                      },
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: image.isEmpty
                                  ? _PosterPlaceholder(theme: theme)
                                  : Image.network(
                                      image,
                                      headers: app.mediaServers.imageHeaders(
                                        server,
                                      ),
                                      fit: BoxFit.cover,
                                      width: double.infinity,
                                      errorBuilder: (_, _, _) =>
                                          _PosterPlaceholder(theme: theme),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                          if (item.subtitle.isNotEmpty)
                            Text(
                              item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.55,
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildSyncCard(AppState app, MediaServer server, ThemeData theme) {
    final sync = _sync;
    final binding = _binding;
    if (sync == null) return const SizedBox.shrink();
    final enabled = binding == null ? false : sync.isEnabled(binding.bindingId);
    final status = binding == null
        ? const MediaServerSyncStatus(bindingId: '')
        : sync.statusOf(binding.bindingId);
    final pending = binding == null ? 0 : sync.pendingCount(binding.bindingId);
    return Card(
      key: const Key('media-server-sync-card'),
      elevation: 0,
      margin: EdgeInsets.zero,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.sync_rounded, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    binding == null
                        ? '观看进度同步：未绑定（默认关闭）'
                        : '观看进度同步：${enabled ? '已开启' : '已关闭'} · '
                              '待发 $pending',
                    style: theme.textTheme.labelMedium,
                  ),
                ),
                Switch(
                  key: const Key('media-server-sync-toggle'),
                  value: enabled,
                  onChanged: binding == null
                      ? null
                      : (value) => _toggleSync(value),
                ),
              ],
            ),
            Text(
              binding == null
                  ? '当前成员 ${app.activeViewerMember?.displayName ?? app.activeViewerId.value} '
                        '尚未绑定服务器用户；绑定后仍需手动开启，才会发送进度。'
                  : '当前成员 ↔ ${binding.serverUserName.isEmpty ? binding.serverUserId : binding.serverUserName}'
                        '（${binding.serverUserId}）',
              key: const Key('media-server-sync-status'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
              ),
            ),
            if (binding != null && status.lastError.isNotEmpty)
              Text(
                status.lastError,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                if (binding == null)
                  TextButton(
                    key: const Key('media-server-bind'),
                    onPressed: server.userId.trim().isEmpty
                        ? null
                        : () => _bindServer(app, server),
                    child: const Text('绑定当前成员'),
                  )
                else
                  TextButton(
                    key: const Key('media-server-unbind'),
                    onPressed: () => _unbindServer(app),
                    child: const Text('解绑'),
                  ),
                TextButton(
                  key: const Key('media-server-sync-now'),
                  onPressed: binding == null || _syncBusy
                      ? null
                      : () => _flushSync(app, server),
                  child: const Text('立即同步'),
                ),
                TextButton(
                  key: const Key('media-server-pull'),
                  onPressed: binding == null || _syncBusy
                      ? null
                      : () => _pullSync(server),
                  child: const Text('拉取首个条目进度'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocal(AppState app, ThemeData theme) {
    final local = _local;
    if (local == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListenableBuilder(
      listenable: local,
      builder: (context, _) {
        final dirs = app.localMedia.dirs;
        final roots = local.roots;
        final works = local.works;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            SwitchListTile(
              key: const Key('media-allow-child-members'),
              contentPadding: EdgeInsets.zero,
              title: const Text('允许儿童档案查看私人媒体库'),
              subtitle: const Text('默认关闭；关闭时儿童档案看不到条目也无法播放'),
              value: local.settings.allowChildMembers,
              onChanged: (value) => local.setAllowChildMembers(value),
            ),
            Text(
              '扫描本机文件夹里的视频，用内置播放器或外部播放器打开。'
              '文件不会被移动或转码；离线或权限撤销不会清空已有索引。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 12),
            if (dirs.isEmpty)
              Text(
                '还没有添加文件夹。点右上角「新建文件夹」图标选择目录。',
                style: theme.textTheme.bodySmall,
              )
            else
              for (final dir in dirs)
                Card(
                  elevation: 0,
                  margin: const EdgeInsets.only(bottom: 8),
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.35,
                  ),
                  child: ListTile(
                    dense: true,
                    leading: const Icon(Icons.folder_outlined, size: 20),
                    title: Text(
                      dir,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: '移除',
                      onPressed: () async {
                        await app.removeLocalMediaDir(dir);
                        local.refreshMember();
                      },
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
                  ),
                ),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: local.scanning || dirs.isEmpty
                      ? null
                      : () => local.scan(),
                  icon: local.scanning
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded),
                  label: Text(local.scanning ? '扫描中…' : '增量扫描'),
                ),
                const SizedBox(width: 12),
                if (local.scanning)
                  TextButton(
                    key: const Key('media-local-cancel'),
                    onPressed: local.cancelScan,
                    child: const Text('取消'),
                  ),
                const SizedBox(width: 12),
                Text(
                  '${works.length} 个作品 · ${local.entries.length} 个文件',
                  style: theme.textTheme.labelSmall,
                ),
              ],
            ),
            if (local.message.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  local.message,
                  key: const Key('media-local-message'),
                  style: theme.textTheme.labelSmall,
                ),
              ),
            if (roots.isNotEmpty) ...[
              const SizedBox(height: 10),
              for (final root in roots)
                Padding(
                  key: Key('media-local-root-${root.rootKey}'),
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '${root.label} · ${root.stateLabel}'
                    '${root.message.isEmpty ? '' : ' · ${root.message}'}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: root.state.isAvailable
                          ? null
                          : theme.colorScheme.error,
                    ),
                  ),
                ),
            ],
            if (local.moveCandidates.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '检测到疑似移动，打开「稳定索引与纠错」确认后才能迁移历史。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (works.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 40),
                child: EmptyState(
                  icon: Icons.video_library_outlined,
                  title: '没有索引到视频',
                  message: '支持 mp4 / mkv / avi / ts / rmvb 等常见格式。',
                ),
              )
            else
              for (final work in works)
                Card(
                  elevation: 0,
                  margin: const EdgeInsets.only(bottom: 8),
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.3,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          work.episodeToken.isEmpty
                              ? work.title
                              : '${work.title} · ${work.episodeToken}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        for (final entry in work.versions)
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  [
                                    entry.versionLabel,
                                    if (entry.rootLabel.isNotEmpty)
                                      entry.rootLabel,
                                    _rootStateText(local, entry),
                                  ].where((e) => e.isNotEmpty).join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurface
                                        .withValues(alpha: 0.6),
                                  ),
                                ),
                              ),
                              TextButton(
                                key: Key(
                                  'media-local-play-${entry.resourceRef}',
                                ),
                                onPressed: () async {
                                  final message = await playLocalMediaEntry(
                                    context,
                                    app,
                                    local,
                                    entry,
                                  );
                                  if (message.isNotEmpty) {
                                    local.setMessage(message);
                                  }
                                },
                                child: const Text('播放'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }

  static String _rootStateText(
    MediaLibraryController controller,
    LocalMediaEntry entry,
  ) {
    final state = controller.rootStateOf(entry);
    if (state == MediaRootState.unreachable) return '目录离线';
    if (state == MediaRootState.partialFailure) return '部分扫描';
    if (state == MediaRootState.unknown) return '未扫描';
    return '';
  }

  Future<void> _deleteServer(AppState app, MediaServer server) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除「${server.name}」？'),
        content: const Text('只删除本机保存的服务器配置，不影响服务器上的数据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await app.removeMediaServer(server.id);
    if (!mounted) return;
    setState(() {
      if (_serverId == server.id) {
        _serverId = null;
        _items = const [];
        _libraries = const [];
      }
    });
  }

  Future<void> _editServer(AppState app, [MediaServer? existing]) async {
    final name = TextEditingController(text: existing?.name ?? '');
    final url = TextEditingController(text: existing?.baseUrl ?? '');
    final key = TextEditingController(text: existing?.apiKey ?? '');
    final user = TextEditingController(text: existing?.userId ?? '');
    var kind = existing?.kind ?? MediaServerKind.jellyfin;
    String testResult = '';
    var testing = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          MediaServer draft() => MediaServer(
            id: existing?.id ?? '',
            kind: kind,
            name: name.text.trim(),
            baseUrl: url.text.trim(),
            apiKey: key.text.trim(),
            userId: user.text.trim(),
          );
          return AlertDialog(
            title: Text(existing == null ? '添加媒体服务器' : '编辑媒体服务器'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SegmentedButton<MediaServerKind>(
                      segments: [
                        for (final item in MediaServerKind.values)
                          ButtonSegment(value: item, label: Text(item.label)),
                      ],
                      selected: {kind},
                      onSelectionChanged: (value) =>
                          setState(() => kind = value.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(labelText: '名称（可留空）'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: url,
                      decoration: const InputDecoration(
                        labelText: '服务器地址',
                        hintText: 'http://192.168.1.10:8096',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: key,
                      obscureText: false,
                      decoration: const InputDecoration(
                        labelText: 'API Key',
                        hintText: '在服务器控制台创建的 API 密钥',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: user,
                      decoration: const InputDecoration(
                        labelText: '用户 ID（可选）',
                        hintText: '填了才会按用户维度显示媒体库与已看进度',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        FilledButton.tonal(
                          onPressed: testing
                              ? null
                              : () async {
                                  setState(() {
                                    testing = true;
                                    testResult = '正在连接…';
                                  });
                                  try {
                                    final info = await app.mediaServers.test(
                                      draft(),
                                    );
                                    setState(() {
                                      testResult =
                                          '连接成功：${info.name.isEmpty ? kind.label : info.name}'
                                          '${info.version.isEmpty ? '' : ' · ${info.version}'}';
                                    });
                                  } catch (e) {
                                    setState(
                                      () => testResult = '连接失败：${_describe(e)}',
                                    );
                                  } finally {
                                    setState(() => testing = false);
                                  }
                                },
                          child: const Text('测试连接'),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            testResult,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.labelSmall,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    final draft = MediaServer(
      id: existing?.id ?? '',
      kind: kind,
      name: name.text.trim(),
      baseUrl: url.text.trim(),
      apiKey: key.text.trim(),
      userId: user.text.trim(),
    );
    name.dispose();
    url.dispose();
    key.dispose();
    user.dispose();
    if (saved != true || !mounted) return;
    try {
      final server = await app.saveMediaServer(draft);
      if (!mounted) return;
      await _openServer(app, server);
    } catch (e) {
      _toast('保存失败：${_describe(e)}');
    }
  }

  static String _episodeTitle(MediaItem item) {
    if (item.kind == 'Episode') {
      final season = item.seasonNumber.toString().padLeft(2, '0');
      final episode = item.episodeNumber.toString().padLeft(2, '0');
      return 'S$season E$episode · ${item.name}';
    }
    return item.name;
  }

  static String _durationText(int ms) {
    final total = (ms / 1000).round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    String two(int value) => value.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }
}

class _ServerPlayCapture {
  const _ServerPlayCapture({
    required this.memberId,
    required this.serverId,
    required this.bindingId,
    required this.itemIds,
    required this.itemLabels,
    required this.startedAtMs,
  });

  final String memberId;
  final String serverId;
  final String bindingId;
  final Set<String> itemIds;
  final Map<String, String> itemLabels;
  final int startedAtMs;
}

class _PosterPlaceholder extends StatelessWidget {
  const _PosterPlaceholder({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: 28,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.35),
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
