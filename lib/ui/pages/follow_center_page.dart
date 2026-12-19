// MISA-04-02 B: follow center host page.
//
// Replaces the 04A placeholder open path:
// * builds a trusted episode catalog from current detail lines (merged across
//   lines, never storing URLs / headers / credentials) and merges it with the
//   player-shared watch states;
// * card / calendar / reminder clicks all go through one launch path that
//   plans openable / needsChoice / unavailable, re-fetches current detail,
//   re-verifies the exact line + episode index and only then opens the player
//   at the matched episode with startMs (never `autoPlay=true` alone);
// * all writes are bound to the scope captured at start so a profile switch
//   mid-write cannot leave a half batch or show B's state as A's;
// * local reminder subscriptions / pending / delivery use B's engine and an
//   injectable platform notification bridge (A owns the real bridge).
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../core/app_variant.dart';
import '../../models/site_config.dart';
import '../../models/user_data.dart';
import '../../models/viewer_identity.dart';
import '../../models/vod.dart';
import '../../services/follow_center/follow_catalog.dart';
import '../../services/follow_center/follow_host_store.dart';
import '../../services/follow_reminders/follow_reminder_engine.dart';
import '../../services/follow_reminders/follow_reminder_models.dart';
import '../../services/follow_reminders/follow_reminder_store.dart';
import '../../services/follow_reminders/system_follow_notification_bridge.dart';
import '../../services/local_store.dart';
import '../../services/player/player_assistant_prefs.dart';
import '../../state/app_state.dart';
import '../open_player.dart';
import '../pages/player_page.dart';
import 'detail_page.dart';

import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';
import 'package:kniephos/ui/widgets/follow_reminders/follow_reminder_panel.dart';

/// Fetches current detail for a favorite. Defaults to the real source service.
typedef FollowCatalogFetcher = Future<VodDetail?> Function(
  SourceBean site,
  String vodId,
  String name,
);

/// Opens the prepared player session. Defaults to the real [openVodPlayer].
typedef FollowPlayerLauncher = Future<void> Function(
  BuildContext context,
  AppState app,
  PlayerSession session,
);

Future<void> openFollowCenterPage(BuildContext context) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => const FollowCenterPage(
        notificationBridge: SystemFollowNotificationBridge(),
      ),
    ),
  );
}

class FollowCenterPage extends StatefulWidget {
  const FollowCenterPage({
    super.key,
    this.catalogFetcher,
    this.playerLauncher,
    this.notificationBridge,
    this.clock,
    this.catalogTimeout = const Duration(seconds: 20),
    this.initialPayload,
  });

  final FollowCatalogFetcher? catalogFetcher;
  final FollowPlayerLauncher? playerLauncher;
  final FollowNotificationBridge? notificationBridge;
  final DateTime Function()? clock;
  final Duration catalogTimeout;

  /// 系统通知点击带入的目标：页面绑定作用域后按与卡片/日历相同的路径打开。
  final FollowNotificationPayload? initialPayload;

  @override
  State<FollowCenterPage> createState() => _FollowCenterPageState();
}

class _FollowCenterPageState extends State<FollowCenterPage>
    with WidgetsBindingObserver {
  AppState? _app;
  String? _scope;
  int _epoch = 0;

  FollowBook _book = FollowBook.empty();
  bool _corrupt = false;
  final Map<String, FollowCatalog> _catalogs = {};
  Map<String, FollowWork> _legacyWorks = const {};
  List<FollowWork> _works = const <FollowWork>[];
  Map<String, EpisodeWatchRecord> _watchRecords = const {};
  bool _loadingCatalogs = false;

  String? _launchNotice;
  bool _showReminders = false;

  FollowReminderStore? _reminderStore;
  FollowReminderEngine? _reminderEngine;
  FollowNotificationPermission _permission =
      FollowNotificationPermission.notDetermined;
  bool _supportsBackground = false;
  FollowReminderHint _reminderHint = FollowReminderHint.none;
  String _reminderDeliveryMessage = '';

  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  FollowScopedStore _storeOf(AppState app) => FollowScopedStore(app.store);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final payload = widget.initialPayload;
    if (payload != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final app = _app;
        final scope = _scope;
        if (!mounted || app == null || scope == null) return;
        unawaited(_openInitialPayload(app, scope, _epoch, payload));
      });
    }
  }

  /// 通知点击：先复核当前作用域与权限，再走与卡片/日历相同的打开路径。
  Future<void> _openInitialPayload(
    AppState app,
    String scope,
    int epoch,
    FollowNotificationPayload payload,
  ) async {
    if (scope != app.followScope || payload.scope != scope) {
      if (mounted && epoch == _epoch) {
        setState(() => _launchNotice = '通知属于其他档案，已忽略');
      }
      return;
    }
    // 等首轮目录请求结束：点击可能发生在页面刚挂载、目录尚未回来时。
    for (var i = 0; i < 60 && _loadingCatalogs; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!mounted || epoch != _epoch) return;
    }
    final engine = _reminderEngine;
    if (engine == null) return;
    final check = await engine.checkClick(
      payload: payload,
      activeScope: app.followScope,
    );
    if (!mounted || epoch != _epoch || scope != _scope) return;
    if (!check.allowed) {
      setState(() => _launchNotice = check.message);
      return;
    }
    await _onOpen(app, scope, payload.workId, payload.episodeToken, 0);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    final scope = app.followScope;
    if (!identical(app, _app) || scope != _scope) {
      _app = app;
      _bindScope(app, scope);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final app = _app;
    final scope = _scope;
    if (app == null || scope == null) return;
    if (app.followScope != scope) return;
    unawaited(_onAppResumed(app, scope, _epoch));
  }

  void _bindScope(AppState app, String scope) {
    final oldScope = _scope;
    if (oldScope != null && oldScope != scope) {
      // Switching profile/subscription cancels the old scope's posted
      // notifications (dedupe records stay in state so they never re-fire).
      final previous = _reminderEngine;
      if (previous != null) {
        unawaited(previous.cancelScope(oldScope));
      }
    }
    _epoch++;
    final epoch = _epoch;
    _scope = scope;
    _catalogs.clear();
    _legacyWorks = const {};
    _watchRecords = const {};
    _works = const <FollowWork>[];
    _launchNotice = null;
    _loadingCatalogs = false;
    _showReminders = false;
    _reminderDeliveryMessage = '';
    _reminderHint = FollowReminderHint.none;
    _permission = FollowNotificationPermission.notDetermined;
    _supportsBackground = false;

    final parts = parseFollowScope(scope);
    final store = _storeOf(app);
    final loaded = store.loadBook(
      viewer: parts.viewerId,
      profileId: parts.profileId,
    );
    _corrupt = loaded == null;
    _book = loaded ?? FollowBook.empty();
    _watchRecords = store.loadWatchRecords(parts.viewerId);
    final legacy = app.followScope == scope
        ? app.buildFollowWorks()
        : const <FollowWork>[];
    _legacyWorks = <String, FollowWork>{
      for (final work in legacy) work.id: work,
    };
    _reminderStore = FollowReminderStore(app.store, viewerId: parts.viewerId);
    _reminderEngine = FollowReminderEngine(
      state: _reminderStore!.load(),
      bridge: widget.notificationBridge,
    );
    _works = _buildWorks(app, scope, store, parts.viewerId);
    unawaited(_initReminderBridge(epoch));
    unawaited(_loadCatalogs(app, scope, epoch));
  }

  // -------------------------------------------------------------------------
  // Catalog / snapshot building
  // -------------------------------------------------------------------------

  List<FollowCatalogRawLine> _rawLinesFromDetail(VodDetail detail) {
    final flags = detail.flags.isNotEmpty
        ? detail.flags
        : detail.episodes.keys.toList();
    return <FollowCatalogRawLine>[
      for (final flag in flags)
        FollowCatalogRawLine(
          flag: flag,
          episodes: <FollowCatalogRawEpisode>[
            for (final episode in detail.episodes[flag] ?? const <Episode>[])
              FollowCatalogRawEpisode(episode.name),
          ],
        ),
    ];
  }

  FollowCatalog _fallbackCatalog(
    FavoriteItem fav,
    String workId,
    FollowWork? legacy,
  ) {
    final lines = legacy == null
        ? const <FollowCatalogRawLine>[]
        : <FollowCatalogRawLine>[
            FollowCatalogRawLine(
              flag: 'legacy',
              episodes: <FollowCatalogRawEpisode>[
                for (final episode in legacy.episodes)
                  FollowCatalogRawEpisode(
                    episode.label,
                    scheduledAt: episode.scheduledAt,
                    estimated: episode.estimated,
                    token: resolveFollowEpisodeRef(workId, episode.id).token,
                  ),
              ],
            ),
          ];
    return buildFollowCatalogFromLines(
      workId: workId,
      title: fav.displayTitle,
      subtitle: fav.remarks.trim().isEmpty ? null : fav.remarks.trim(),
      remarks: fav.remarks,
      lines: lines,
    );
  }

  String _workIdFor(String profileId, FavoriteItem fav) => playbackWorkKey(
    subscriptionKey: profileId,
    sourceKey: fav.sourceKey,
    vodId: fav.vodId,
  );

  List<FavoriteItem> _favorites(AppState app) => <FavoriteItem>[
    for (final fav in app.favorites)
      if (app.familyAllowsFavorite(fav) && fav.vodId.trim().isNotEmpty) fav,
  ];

  FollowCatalogFetcher _fetcher(AppState app) =>
      widget.catalogFetcher ??
      (site, vodId, name) => app.sourceService.detail(site, vodId, name: name);

  SourceBean? _siteFor(AppState app, String sourceKey) {
    for (final site in app.config?.sites ?? const <SourceBean>[]) {
      if (site.key == sourceKey) return site;
    }
    return null;
  }

  Future<void> _loadCatalogs(AppState app, String scope, int epoch) async {
    if (!mounted || epoch != _epoch || scope != _scope) return;
    final parts = parseFollowScope(scope);
    final favs = _favorites(app);
    final fetcher = _fetcher(app);
    _loadingCatalogs = favs.isNotEmpty;
    final sites = <String, SourceBean>{
      for (final site in app.config?.sites ?? const <SourceBean>[])
        site.key: site,
    };
    await Future.wait(
      favs.map((fav) async {
        final workId = _workIdFor(parts.profileId, fav);
        final site = sites[fav.sourceKey];
        final previous = _catalogs[workId];
        final title = fav.displayTitle;
        final subtitle = fav.remarks.trim().isEmpty ? null : fav.remarks.trim();
        VodDetail? detail;
        if (site != null) {
          try {
            detail = await fetcher(
              site,
              fav.vodId,
              fav.name,
            ).timeout(widget.catalogTimeout);
          } catch (_) {
            detail = null;
          }
        }
        if (!mounted || epoch != _epoch || scope != _scope) return;
        FollowCatalog next;
        if (detail == null) {
          next =
              previous?.withStale() ??
              _fallbackCatalog(fav, workId, _legacyWorks[workId]);
        } else {
          final lines = _rawLinesFromDetail(detail);
          final hasEpisodes = lines.any((line) => line.episodes.isNotEmpty);
          if (!hasEpisodes) {
            // Empty detail: keep the remembered catalog, never wipe it and
            // never fabricate new episodes/updates.
            next =
                previous?.withStale() ??
                buildFollowCatalogFromLines(
                  workId: workId,
                  title: title,
                  subtitle: subtitle,
                  remarks: fav.remarks,
                  lines: const <FollowCatalogRawLine>[],
                );
          } else {
            next = buildFollowCatalogFromLines(
              workId: workId,
              title: title,
              subtitle: subtitle,
              remarks: fav.remarks,
              lines: lines,
              previous: previous,
            );
          }
        }
        _catalogs[workId] = next;
      }),
    );
    if (!mounted || epoch != _epoch || scope != _scope) return;
    setState(() {
      _loadingCatalogs = false;
      _watchRecords = _storeOf(app).loadWatchRecords(parts.viewerId);
      _works = _buildWorks(app, scope, _storeOf(app), parts.viewerId);
    });
  }

  List<FollowWork> _buildWorks(
    AppState app,
    String scope,
    FollowScopedStore store,
    ViewerId viewerId,
  ) {
    final parts = parseFollowScope(scope);
    final watch = _watchRecords.isEmpty
        ? store.loadWatchRecords(viewerId)
        : _watchRecords;
    final works = <FollowWork>[];
    for (final fav in _favorites(app)) {
      final workId = _workIdFor(parts.profileId, fav);
      final legacy = _legacyWorks[workId];
      final catalog =
          _catalogs[workId] ?? _fallbackCatalog(fav, workId, legacy);
      final marks = store.watchMarksFor(viewerId, workId, records: watch);
      final work = buildFollowWorkFromCatalog(
        catalog: catalog,
        watchMarks: marks,
        legacyEpisodes: legacy?.episodes ?? const <FollowEpisode>[],
      );
      works.add((
        id: work.id,
        title: fav.displayTitle,
        subtitle: fav.remarks.trim().isEmpty ? null : fav.remarks.trim(),
        ended: work.ended,
        episodes: work.episodes,
      ));
    }
    return List<FollowWork>.unmodifiable(works);
  }

  // -------------------------------------------------------------------------
  // Host writes (scope-bound, atomic)
  // -------------------------------------------------------------------------

  Future<bool> _onSave(AppState app, String scope, FollowBook next) async {
    if (_corrupt) {
      if (mounted) {
        setState(() => _launchNotice = '追剧数据损坏，已保留原文并停止写回');
      }
      return false;
    }
    final parts = parseFollowScope(scope);
    final ok = await _storeOf(
      app,
    ).saveBook(viewer: parts.viewerId, profileId: parts.profileId, book: next);
    if (!mounted || scope != _scope) return ok;
    if (ok) {
      setState(() => _book = next);
    }
    return ok;
  }

  Future<bool> _onMark(
    AppState app,
    String scope,
    String workId,
    Map<String, bool?> changes,
  ) async {
    final parts = parseFollowScope(scope);
    final store = _storeOf(app);
    final ok = await store.applyWatchChanges(
      viewer: parts.viewerId,
      workId: workId,
      changes: changes,
      nowMs: _now().millisecondsSinceEpoch,
    );
    if (!mounted || scope != _scope) return ok;
    if (ok) {
      final viewerId = parts.viewerId;
      final watch = store.loadWatchRecords(viewerId);
      setState(() {
        _watchRecords = watch;
        _works = _buildWorks(app, scope, store, viewerId);
      });
    }
    return ok;
  }

  Future<void> _onRefresh(AppState app, String scope, int epoch) async {
    if (scope != app.followScope) return;
    try {
      await app.checkFavoriteUpdates(force: true);
    } catch (_) {
      // Keep current snapshot; catalog reload below still runs.
    }
    if (!mounted || epoch != _epoch || scope != _scope) return;
    final parts = parseFollowScope(scope);
    final store = _storeOf(app);
    final loaded = store.loadBook(
      viewer: parts.viewerId,
      profileId: parts.profileId,
    );
    if (!mounted || epoch != _epoch || scope != _scope) return;
    final legacy = app.followScope == scope
        ? app.buildFollowWorks()
        : const <FollowWork>[];
    setState(() {
      _corrupt = loaded == null;
      if (loaded != null) _book = loaded;
      _legacyWorks = <String, FollowWork>{
        for (final work in legacy) work.id: work,
      };
      _watchRecords = store.loadWatchRecords(parts.viewerId);
    });
    await _loadCatalogs(app, scope, epoch);
  }

  // -------------------------------------------------------------------------
  // Launch path (card / calendar / reminder click share this)
  // -------------------------------------------------------------------------

  FavoriteItem? _favoriteFor(AppState app, String profileId, String workId) {
    for (final fav in _favorites(app)) {
      if (_workIdFor(profileId, fav) == workId) return fav;
    }
    return null;
  }

  Future<void> _pushDetail(FavoriteItem fav) async {
    final item = VodItem(
      id: fav.vodId,
      name: fav.name,
      pic: fav.pic,
      remarks: fav.remarks,
      year: fav.year,
      type: fav.type,
      sourceKey: fav.sourceKey,
      sourceName: fav.sourceName,
    );
    // Needs explicit choice: never autoPlay, so the old history index is not
    // silently opened.
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => DetailPage(item: item)));
    if (mounted) setState(() {});
  }

  Future<void> _onOpen(
    AppState app,
    String scope,
    String workId,
    String? episodeId,
    int startMs,
  ) async {
    final epoch = _epoch;
    if (!mounted || scope != _scope || scope != app.followScope) {
      if (mounted) setState(() => _launchNotice = '已切换档案，已取消打开');
      return;
    }
    final parts = parseFollowScope(scope);
    final fav = _favoriteFor(app, parts.profileId, workId);
    if (fav == null) {
      setState(() => _launchNotice = '作品已不在收藏中');
      return;
    }
    FollowWork? work;
    for (final item in _works) {
      if (item.id == workId) {
        work = item;
        break;
      }
    }
    final catalog =
        _catalogs[workId] ??
        _fallbackCatalog(fav, workId, _legacyWorks[workId]);
    work ??= buildFollowWorkFromCatalog(
      catalog: catalog,
      watchMarks: _storeOf(app)
          .watchMarksFor(parts.viewerId, workId, records: _watchRecords),
      legacyEpisodes: _legacyWorks[workId]?.episodes ?? const <FollowEpisode>[],
    );
    final plan = planFollowLaunch(
      scope: scope,
      catalog: catalog,
      work: work,
      book: _book,
      episodeToken: episodeId,
      requestedStartMs: startMs,
      now: _now(),
    );
    if (plan.needsChoice) {
      await _pushDetail(fav);
      return;
    }
    if (!plan.openable) {
      if (mounted && epoch == _epoch) {
        setState(() => _launchNotice = plan.message);
      }
      return;
    }
    final site = _siteFor(app, fav.sourceKey);
    if (site == null) {
      setState(() => _launchNotice = '找不到对应站点，请重新选择站点');
      return;
    }
    VodDetail? fresh;
    try {
      fresh = await _fetcher(app)(
        site,
        fav.vodId,
        fav.name,
      ).timeout(widget.catalogTimeout);
    } catch (_) {
      fresh = null;
    }
    if (!mounted || epoch != _epoch || scope != _scope) return;
    if (fresh == null) {
      // Keep the remembered catalog; do not wipe or fake updates.
      setState(() => _launchNotice = '当前详情暂不可用，请稍后重试');
      return;
    }
    final lines = _rawLinesFromDetail(fresh);
    final freshCatalog = buildFollowCatalogFromLines(
      workId: workId,
      title: fav.displayTitle,
      subtitle: fav.remarks.trim().isEmpty ? null : fav.remarks.trim(),
      remarks: fav.remarks,
      lines: lines,
      previous: _catalogs[workId],
    );
    _catalogs[workId] = freshCatalog;
    final verified = verifyFollowLaunchPlan(
      plan: plan,
      freshCatalog: freshCatalog,
      activeScope: _scope ?? '',
    );
    if (verified.needsChoice) {
      await _pushDetail(fav);
      return;
    }
    if (!verified.openable) {
      if (mounted && epoch == _epoch) {
        setState(() => _launchNotice = verified.message);
      }
      return;
    }
    final flag = verified.matchedFlag;
    final index = verified.matchedIndex;
    final token = verified.episodeToken;
    if (flag == null || index == null || token == null) {
      setState(() => _launchNotice = '当前详情中该集已变化，请进入详情选择');
      return;
    }
    final episodes = fresh.episodeList(flag);
    if (index < 0 || index >= episodes.length) {
      setState(() => _launchNotice = '当前详情中该集已变化，请进入详情选择');
      return;
    }
    // Final identity check against the exact line + index we will submit.
    final singleLine = buildFollowCatalogFromLines(
      workId: workId,
      title: fav.displayTitle,
      remarks: fav.remarks,
      lines: <FollowCatalogRawLine>[
        FollowCatalogRawLine(
          flag: flag,
          episodes: <FollowCatalogRawEpisode>[
            for (final episode in episodes)
              FollowCatalogRawEpisode(episode.name),
          ],
        ),
      ],
    ).episodeByToken(token);
    if (singleLine == null ||
        singleLine.lines.isEmpty ||
        singleLine.lines.first.index != index) {
      setState(() => _launchNotice = '当前详情中该集已变化，请进入详情选择');
      return;
    }
    final session = PlayerSession(
      detail: fresh,
      site: site,
      flag: flag,
      episodeIndex: index,
      episodes: episodes,
      startPositionMs: verified.startMs,
      versionId: verified.versionId,
    );
    final launcher =
        widget.playerLauncher ??
        (BuildContext ctx, AppState a, PlayerSession s) =>
            openVodPlayer(ctx, a, s);
    try {
      await launcher(context, app, session);
    } catch (_) {
      if (mounted && epoch == _epoch) {
        setState(() => _launchNotice = '打开播放失败，请重试');
      }
    }
    if (mounted && epoch == _epoch) {
      setState(() {
        _works = _buildWorks(app, scope, _storeOf(app), parts.viewerId);
      });
    }
  }

  // -------------------------------------------------------------------------
  // Reminders
  // -------------------------------------------------------------------------

  bool _kidsMode(AppState app) {
    final runtime = app.viewerRuntime;
    if (runtime == null) return false;
    final member = runtime.memberById(app.activeViewerId);
    return member?.kind == ViewerKind.child;
  }

  Future<void> _initReminderBridge(int epoch) async {
    final bridge = _reminderEngine?.bridge;
    if (bridge == null) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _permission = FollowNotificationPermission.unsupported;
          _supportsBackground = false;
        });
      }
      return;
    }
    FollowNotificationPermission permission;
    bool background;
    try {
      permission = await bridge.permission();
      background = await bridge.supportsBackground();
    } catch (_) {
      permission = FollowNotificationPermission.unsupported;
      background = false;
    }
    if (!mounted || epoch != _epoch) return;
    setState(() {
      _permission = permission;
      _supportsBackground = background;
    });
  }

  Future<void> _persistReminders() async {
    final store = _reminderStore;
    final engine = _reminderEngine;
    if (store == null || engine == null) return;
    await store.save(engine.state);
  }

  Future<void> _deliverReminders(AppState app, String scope, int epoch) async {
    final engine = _reminderEngine;
    if (engine == null || !mounted || scope != _scope) return;
    final bridge = engine.bridge;
    var permission = FollowNotificationPermission.unsupported;
    var background = false;
    if (bridge != null) {
      try {
        permission = await bridge.permission();
        background = await bridge.supportsBackground();
      } catch (_) {
        permission = FollowNotificationPermission.unsupported;
      }
    }
    if (!mounted || epoch != _epoch || scope != _scope) return;
    if (permission != FollowNotificationPermission.granted) {
      // Permission revoked: cancel notifications already posted for this scope.
      await engine.cancelScope(scope);
      if (!mounted || epoch != _epoch || scope != _scope) return;
    }
    final now = _now();
    final plan = engine.plan(
      scope: scope,
      book: _book,
      works: _works,
      catalogs: _catalogs.values.toList(),
      now: now,
      permission: permission,
      activeScope: app.followScope,
      kidsMode: _kidsMode(app),
      supportsBackground: background,
    );
    final report = await engine.deliver(
      plan: plan,
      now: now,
      foreground: true,
      supportsBackground: background,
      activeScope: app.followScope,
      scope: scope,
    );
    if (!mounted || epoch != _epoch || scope != _scope) return;
    await _persistReminders();
    if (!mounted || epoch != _epoch || scope != _scope) return;
    final buffer = StringBuffer();
    if (report.deliveredCount > 0) {
      buffer.write('已送达 ${report.deliveredCount} 条系统通知');
    } else if (report.failedCount > 0) {
      buffer.write('系统通知未送达（${report.failureMessage}）');
    } else if (report.skippedQuiet > 0) {
      buffer.write('静默时段内，${report.skippedQuiet} 条提醒延后');
    } else if (report.failureMessage.isNotEmpty) {
      buffer.write('未发送：${report.failureMessage}');
    } else if (report.prepared.isEmpty) {
      buffer.write('没有待发提醒');
    }
    if (report.hint.message.isNotEmpty && report.failedCount == 0) {
      if (buffer.isNotEmpty) buffer.write(' · ');
      buffer.write(report.hint.message);
    }
    setState(() {
      _permission = permission;
      _supportsBackground = background;
      _reminderHint = report.hint;
      _reminderDeliveryMessage = buffer.toString();
    });
  }

  Future<void> _onAppResumed(AppState app, String scope, int epoch) async {
    final engine = _reminderEngine;
    if (engine == null || !mounted || scope != _scope) return;
    if (app.followScope != scope) return;
    final now = _now();
    final report = await engine.onAppResumed(
      scope: scope,
      activeScope: app.followScope,
      book: _book,
      works: _works,
      catalogs: _catalogs.values.toList(),
      now: now,
      kidsMode: _kidsMode(app),
      supportsBackground: _supportsBackground,
    );
    if (!mounted || epoch != _epoch || scope != _scope) return;
    await _persistReminders();
    if (!mounted || epoch != _epoch || scope != _scope) return;
    final bridge = engine.bridge;
    var permission = _permission;
    if (bridge != null) {
      try {
        permission = await bridge.permission();
      } catch (_) {
        permission = FollowNotificationPermission.unsupported;
      }
    }
    if (!mounted || epoch != _epoch || scope != _scope) return;
    if (permission != FollowNotificationPermission.granted) {
      await engine.cancelScope(scope);
      if (!mounted || epoch != _epoch || scope != _scope) return;
    }
    setState(() {
      _permission = permission;
      _reminderHint = report.hint;
      if (report.deliveredCount > 0) {
        _reminderDeliveryMessage = '重新打开后补查：已送达 ${report.deliveredCount} 条';
      } else if (report.hint.message.isNotEmpty) {
        _reminderDeliveryMessage = report.hint.message;
      }
    });
  }

  Future<void> _toggleRemindersEnabled(
    AppState app,
    String scope,
    int epoch,
  ) async {
    final engine = _reminderEngine;
    if (engine == null || scope != _scope) return;
    final settings = engine.state.settingsFor(scope);
    if (settings.enabled) {
      engine.disableScope(scope);
    } else {
      engine.enableScope(scope, book: _book, now: _now(), works: _works);
    }
    await _persistReminders();
    if (!mounted || epoch != _epoch || scope != _scope) return;
    setState(() {
      _reminderHint = FollowReminderHint.none;
      _reminderDeliveryMessage = '';
    });
  }

  Future<void> _toggleSubscription(
    AppState app,
    String scope,
    int epoch,
    String workId,
  ) async {
    final engine = _reminderEngine;
    if (engine == null || scope != _scope) return;
    if (engine.state.subscriptionFor(scope, workId) != null) {
      engine.unsubscribe(scope, workId);
    } else {
      String title = '';
      for (final work in _works) {
        if (work.id == workId) {
          title = work.title;
          break;
        }
      }
      engine.subscribe(scope, workId, title: title, now: _now());
    }
    await _persistReminders();
    if (!mounted || epoch != _epoch || scope != _scope) return;
    setState(() {});
  }

  Future<void> _toggleQuiet(AppState app, String scope, int epoch) async {
    final engine = _reminderEngine;
    if (engine == null || scope != _scope) return;
    final current = engine.state.settingsFor(scope).quietHours;
    engine.setQuietHours(scope, current.copyWith(enabled: !current.enabled));
    await _persistReminders();
    if (!mounted || epoch != _epoch || scope != _scope) return;
    setState(() {});
  }

  Future<void> _openReminderItem(
    AppState app,
    String scope,
    int epoch,
    FollowReminderItem item,
  ) async {
    final engine = _reminderEngine;
    if (engine == null || scope != _scope) return;
    final check = await engine.checkClick(
      payload: FollowNotificationPayload(
        scope: item.scope,
        workId: item.workId,
        episodeToken: item.episodeToken,
        reminderKey: item.key,
      ),
      activeScope: app.followScope,
      permission: _permission,
    );
    if (!mounted || epoch != _epoch || scope != _scope) return;
    if (!check.allowed) {
      setState(() => _launchNotice = check.message);
      return;
    }
    final payload = check.payload!;
    await _onOpen(app, scope, payload.workId, payload.episodeToken, 0);
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  Widget _corruptBanner() {
    return Container(
      key: const Key('follow-corrupt-banner'),
      width: double.infinity,
      color: const Color(0x33FF6B6B),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: const Text(
        '追剧数据损坏，已保留原文并停止写回；请先恢复备份，避免覆盖。',
        style: TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _launchNoticeBanner() {
    final text = _launchNotice;
    if (text == null || text.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const ValueKey<String>('follow-launch-notice'),
      width: double.infinity,
      color: const Color(0x22FFB020),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12))),
          TextButton(
            key: const ValueKey<String>('follow-launch-notice-close'),
            onPressed: () => setState(() => _launchNotice = null),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _buildReminderPanel(AppState app, String scope, int epoch) {
    final engine = _reminderEngine;
    if (engine == null) return const SizedBox.shrink();
    final now = _now();
    final kids = _kidsMode(app);
    final plan = engine.plan(
      scope: scope,
      book: _book,
      works: _works,
      catalogs: _catalogs.values.toList(),
      now: now,
      permission: _permission,
      activeScope: app.followScope,
      kidsMode: kids,
      supportsBackground: _supportsBackground,
    );
    final hint = _reminderHint.kind != FollowReminderHintKind.none
        ? _reminderHint
        : plan.hint;
    final subscriptions = engine.state.subscriptionsFor(scope);
    final deliveredCount = engine.state.delivered.keys
        .where((key) => key.startsWith('$scope\u0000'))
        .length;
    final options = <FollowReminderWorkOption>[
      for (final work in _works)
        FollowReminderWorkOption(
          workId: work.id,
          title: work.title,
          hasSchedule: work.episodes.any(
            (episode) =>
                episode.trusted &&
                episode.regular &&
                episode.scheduledAt != null,
          ),
        ),
    ];
    return FollowReminderPanel(
      scope: scope,
      settings: engine.state.settingsFor(scope),
      subscriptions: subscriptions,
      works: options,
      permission: _permission,
      hint: hint,
      pending: plan.pending,
      deliveredCount: deliveredCount,
      kidsMode: kids,
      deliveryMessage: _reminderDeliveryMessage,
      onToggleEnabled: () =>
          unawaited(_toggleRemindersEnabled(app, scope, epoch)),
      onToggleSubscription: (workId) =>
          unawaited(_toggleSubscription(app, scope, epoch, workId)),
      onToggleQuiet: () => unawaited(_toggleQuiet(app, scope, epoch)),
      onDeliverNow: () => unawaited(_deliverReminders(app, scope, epoch)),
      onOpenItem: (item) =>
          unawaited(_openReminderItem(app, scope, epoch, item)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final scope = app.followScope;
    if (_scope != scope) {
      // Scope changed between frames; bind synchronously for this build.
      _app = app;
      _bindScope(app, scope);
    }
    final epoch = _epoch;
    return Scaffold(
      appBar: AppBar(
        title: Text(_showReminders ? '更新提醒' : '追剧中心'),
        actions: <Widget>[
          if (_showReminders)
            TextButton(
              key: const ValueKey<String>('follow-reminders-back'),
              onPressed: () => setState(() => _showReminders = false),
              child: const Text('返回片单'),
            )
          else
            TextButton(
              key: const ValueKey<String>('follow-reminders-entry'),
              onPressed: () => setState(() => _showReminders = true),
              child: const Text('提醒'),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            if (_corrupt) _corruptBanner(),
            if (_showReminders)
              Expanded(child: _buildReminderPanel(app, scope, epoch))
            else ...<Widget>[
              _launchNoticeBanner(),
              if (_loadingCatalogs)
                const LinearProgressIndicator(
                  key: ValueKey<String>('follow-catalog-loading'),
                ),
              Expanded(
                child: FollowCenter(
                  key: ValueKey<String>('follow-center-$scope'),
                  scope: scope,
                  works: _works,
                  book: _book,
                  now: _now(),
                  tv: kMisaTv,
                  brightness: Theme.of(context).brightness,
                  onSave: (next) => _onSave(app, scope, next),
                  onOpen: (workId, episodeId, startMs) =>
                      _onOpen(app, scope, workId, episodeId, startMs),
                  onMark: (workId, changes) =>
                      _onMark(app, scope, workId, changes),
                  onRefresh: () => _onRefresh(app, scope, epoch),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Encodes reminder state for diagnostics/tests (stable JSON).
String encodeFollowReminderState(FollowReminderState state) =>
    jsonEncode(state.toJson());

/// Storage key used for reminder persistence (mirrors FollowReminderStore).
String get followReminderStorageKey => FollowReminderStore.keyBase;

/// LocalStore base key used by the follow book.
String get followBookStorageKey => LocalStore.kFollowBooks;
