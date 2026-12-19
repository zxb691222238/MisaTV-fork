import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../models/site_config.dart';
import '../models/vod.dart';
import '../services/discover/cover_images.dart';
import '../services/jar_spider/spider_failure.dart';
import 'immersive/immersive_metrics.dart';
import 'immersive/immersive_picker.dart';
import 'immersive/immersive_tokens.dart';
import 'immersive/immersive_widgets.dart';
import 'immersive/tv_keys.dart';
import 'open_player.dart';
import 'pages/player_page.dart';
import 'widgets/mouse_drag_scroll.dart';

/// TV 版专用的电影感详情页。
///
/// 与常规版刻意分开：只保留「了解内容 -> 选线路 -> 选集 -> 播放」这条短路径，
/// 不请求豆瓣演职员 / 剧照 / 影评，也不把常规详情页拖进 TV 构建。
/// 所有操作都使用同一套大屏焦点组件，方向键、确定键和返回键行为一致。
class TvDetailPage extends StatefulWidget {
  const TvDetailPage({
    super.key,
    required this.item,
    this.autoPlay = false,
    this.fromStart = false,
  });

  final VodItem item;

  /// 从「继续观看 / 历史」进入：详情加载完成后直接起播。
  final bool autoPlay;

  /// 配合 [autoPlay]：忽略历史进度，从第一集 / 开头播放。
  final bool fromStart;

  @override
  State<TvDetailPage> createState() => _TvDetailPageState();
}

class _TvDetailPageState extends State<TvDetailPage> {
  /// 集数超过这个值就改成横向货架：长网格在电视上要反复上下翻页。
  static const int _episodeShelfThreshold = 12;

  /// 横向货架里单集卡片的宽度与间距。
  static const double _episodeTileWidth = 168;
  static const double _episodeShelfGap = 12;

  /// 滚动时在视口两端留出的余量：聚焦卡片不贴边，发光不被裁掉。
  static const double _episodeShelfEdge = 24;

  VodDetail? _detail;
  String _flag = '';
  String? _error;
  bool _playing = false;
  int _initialEpisode = 0;
  final FocusNode _playFocus = FocusNode(debugLabel: 'tv-detail-play');
  final ScrollController _episodeShelfController = ScrollController();

  /// 货架卡片各自的焦点节点：显式管理左右移动，不依赖默认遍历。
  final Map<int, FocusNode> _episodeNodes = <int, FocusNode>{};

  /// 已经对齐过的「线路 + 集数 + 当前集」组合：避免每次重建都抢用户的滚动位置。
  String _episodeShelfAlignedFor = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _playFocus.dispose();
    for (final node in _episodeNodes.values) {
      node.dispose();
    }
    _episodeShelfController.dispose();
    super.dispose();
  }

  FocusNode _episodeNode(int index) => _episodeNodes.putIfAbsent(
    index,
    () => FocusNode(debugLabel: 'tv-episode-$index'),
  );

  /// 当前获得焦点的集序号；焦点不在货架里时返回 null。
  int? _focusedEpisodeIndex() {
    for (final entry in _episodeNodes.entries) {
      if (entry.value.hasPrimaryFocus) return entry.key;
    }
    return null;
  }

  /// 货架内左右键：自己算目标集、滚动、再聚焦。
  ///
  /// 目标卡片还没构建时先滚过去，等它建出来再聚焦；到达两端时停住，
  /// 不让焦点跳到页面别处。
  KeyEventResult _onShelfKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final intent = tvIntentOf(event.logicalKey, tvSemantics: true);
    if (intent != TvIntent.left && intent != TvIntent.right) {
      // 上下键仍交给默认遍历：从货架回到上方按钮、进入下方内容。
      return KeyEventResult.ignored;
    }
    final current = _focusedEpisodeIndex();
    if (current == null) return KeyEventResult.ignored;
    final target = current + (intent == TvIntent.right ? 1 : -1);
    if (target < 0 || target >= _episodes.length) {
      return KeyEventResult.handled;
    }
    _focusEpisode(target);
    return KeyEventResult.handled;
  }

  /// 把第 [index] 集滚进视口并聚焦。
  void _focusEpisode(int index) {
    if (!_episodeShelfController.hasClients) return;
    _scrollEpisodeIntoView(index);
    final node = _episodeNode(index);
    if (node.context != null) {
      node.requestFocus();
      return;
    }
    // 卡片还没构建：等这一帧布局完再聚焦，最多再等两帧。
    _focusEpisodeWhenBuilt(index, 2);
  }

  /// 把第 [index] 集滚进视口（不抢焦点）。
  void _scrollEpisodeIntoView(int index) {
    final controller = _episodeShelfController;
    if (!controller.hasClients) return;
    final position = controller.position;
    final pitch = _episodeTileWidth + _episodeShelfGap;
    final start = index * pitch;
    final end = start + _episodeTileWidth;
    final viewStart = position.pixels;
    final viewEnd = viewStart + position.viewportDimension;
    var target = viewStart;
    if (end > viewEnd - _episodeShelfEdge) {
      target = end + _episodeShelfEdge - position.viewportDimension;
    } else if (start < viewStart + _episodeShelfEdge) {
      target = start - _episodeShelfEdge;
    }
    target = target.clamp(0.0, position.maxScrollExtent);
    if ((target - position.pixels).abs() > 0.5) {
      position.jumpTo(target);
    }
  }

  void _focusEpisodeWhenBuilt(int index, int retries) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final node = _episodeNode(index);
      if (node.context != null) {
        node.requestFocus();
        return;
      }
      if (retries > 0) _focusEpisodeWhenBuilt(index, retries - 1);
    });
  }

  SourceBean? get _site =>
      AppScope.of(context).siteByKey(widget.item.sourceKey);

  List<Episode> get _episodes =>
      _detail?.episodeList(_flag) ?? const <Episode>[];

  int get _defaultEpisode => widget.fromStart ? 0 : _initialEpisode;

  Future<void> _load() async {
    final app = AppScope.of(context);
    final site = _site;
    if (site == null) {
      setState(() => _error = '找不到该条目所属的站点');
      return;
    }
    setState(() {
      _error = null;
      _detail = null;
    });
    try {
      final detail = await app.sourceService.detail(site, widget.item.id);
      if (!mounted) return;
      if (detail == null) {
        setState(() => _error = '拿不到详情（源站可能已失效）');
        return;
      }
      final flags = detail.flags;
      final history = app.historyFor(detail.sourceKey, detail.id);
      final flag = flags.contains(history?.flag)
          ? history!.flag
          : (flags.isNotEmpty ? flags.first : '');
      final episodes = detail.episodeList(flag);
      final remembered = history?.episodeIndex ?? 0;
      setState(() {
        _detail = detail;
        _flag = flag;
        _initialEpisode = remembered >= 0 && remembered < episodes.length
            ? remembered
            : 0;
      });
      unawaited(app.markFavoriteSeen('${detail.sourceKey}|${detail.id}'));
      if (widget.autoPlay) {
        await _play(_defaultEpisode);
      } else if (episodes.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _playFocus.requestFocus();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = classifySpiderFailure(e).message);
    }
  }

  Future<void> _play(int index) async {
    final app = AppScope.of(context);
    final detail = _detail;
    final episodes = _episodes;
    if (detail == null || _playing || index < 0 || index >= episodes.length) {
      return;
    }
    final site = _site;
    if (site == null) return;
    setState(() => _playing = true);
    try {
      final config = app.config;
      if (config == null) {
        _toast('还没有导入订阅');
        return;
      }
      final play = await app.sourceService.resolvePlay(
        site: site,
        config: config,
        flag: _flag,
        rawUrl: episodes[index].url,
        jarReady: app.jarReady,
      );
      if (!mounted) return;
      final history = app.historyFor(detail.sourceKey, detail.id);
      final sameEpisode =
          history != null &&
          history.flag == _flag &&
          history.episodeIndex == index;
      final startMs = widget.fromStart || !sameEpisode ? 0 : history.positionMs;
      await openVodPlayer(
        context,
        app,
        PlayerSession(
          detail: detail,
          site: site,
          flag: _flag,
          episodeIndex: index,
          episodes: episodes,
          initialPlay: play,
          startPositionMs: startMs,
        ),
        rootNavigator: true,
      );
    } catch (e) {
      if (mounted) _toast('播放失败：${classifySpiderFailure(e).message}');
    } finally {
      if (mounted) setState(() => _playing = false);
    }
  }

  Future<void> _toggleFavorite() async {
    final app = AppScope.of(context);
    final detail = _detail;
    if (detail == null) return;
    try {
      final added = await app.toggleFavorite(detail, _site);
      if (mounted) _toast(added ? '已加入收藏' : '已取消收藏');
    } catch (e) {
      if (mounted) _toast('收藏失败：${classifySpiderFailure(e).message}');
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// 菜单键：直接切换播放线路。
  ///
  /// 线路标签在页面上是一排小胶囊，线路多时遥控器要来回找；菜单键给一条
  /// 直达路径，选择器里焦点自动落在当前线路。
  Future<void> _showLinePicker() async {
    final flags = _detail?.flags ?? const <String>[];
    if (flags.length < 2) {
      _toast('当前只有一个播放线路');
      return;
    }
    final flag = await showImmersivePicker<String>(
      context,
      title: '切换播放线路',
      options: [for (final item in flags) (label: item, value: item)],
      selected: _flag,
    );
    if (!mounted || flag == null || flag == _flag) return;
    setState(() {
      _flag = flag;
      _initialEpisode = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final m = ImmersiveMetrics.of(context);
    return Focus(
      // 菜单键切线路：卡片与按钮都不消费菜单键，事件会冒到这里。
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (tvIntentOf(event.logicalKey, tvSemantics: true) != TvIntent.menu) {
          return KeyEventResult.ignored;
        }
        unawaited(_showLinePicker());
        return KeyEventResult.handled;
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _TvBackdrop(
              image: detail?.pic.isNotEmpty == true
                  ? detail!.pic
                  : widget.item.cleanPic,
              title: detail?.name ?? widget.item.name,
            ),
            SafeArea(
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(child: _buildTopBar(context, m)),
                  if (_error != null)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _buildError(context),
                    )
                  else if (detail == null)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(strokeWidth: 3),
                            SizedBox(height: 18),
                            Text('正在准备影片…'),
                          ],
                        ),
                      ),
                    )
                  else ...[
                    SliverToBoxAdapter(
                      child: _buildOverview(context, detail, m),
                    ),
                    if (detail.flags.length > 1)
                      SliverToBoxAdapter(
                        child: _buildFlags(context, detail, m),
                      ),
                    SliverToBoxAdapter(
                      child: _buildEpisodes(context, detail, m),
                    ),
                  ],
                  const SliverToBoxAdapter(child: SizedBox(height: 56)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, ImmersiveMetrics m) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(m.gutter, 12, m.gutter, 4),
      child: Row(
        children: [
          ImmersiveFocusable(
            onTap: () => Navigator.of(context).maybePop(),
            builder: (context, active) => Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: active
                    ? theme.colorScheme.primary.withValues(alpha: 0.22)
                    : Colors.black.withValues(alpha: 0.34),
                shape: BoxShape.circle,
                border: Border.all(
                  color: active
                      ? theme.colorScheme.primary
                      : Colors.white.withValues(alpha: 0.16),
                  width: active ? 2 : 1,
                ),
              ),
              child: const Icon(Icons.arrow_back_rounded, size: 25),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              _site?.displayName ?? '影片详情',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                color: Colors.white.withValues(alpha: 0.66),
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: theme.colorScheme.primary.withValues(alpha: 0.28),
              ),
            ),
            child: Text(
              'TV',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverview(
    BuildContext context,
    VodDetail detail,
    ImmersiveMetrics m,
  ) {
    final theme = Theme.of(context);
    final app = AppScope.of(context);
    final episodes = _episodes;
    final favorite = app.isFavorite(detail.sourceKey, detail.id);
    return Padding(
      padding: EdgeInsets.fromLTRB(m.gutter, 18, m.gutter, 26),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final sideBySide = constraints.maxWidth >= 760;
          final posterWidth = sideBySide
              ? (constraints.maxWidth * 0.18).clamp(164.0, 224.0)
              : (constraints.maxWidth * 0.25).clamp(104.0, 144.0);
          final poster = _Poster(
            image: detail.pic,
            title: detail.name,
            width: posterWidth,
          );
          final info = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                detail.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style:
                    (sideBySide
                            ? theme.textTheme.displaySmall
                            : theme.textTheme.headlineSmall)
                        ?.copyWith(
                          fontSize: sideBySide ? 38 : 27,
                          height: 1.12,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.8,
                          shadows: const [
                            Shadow(blurRadius: 18, color: Colors.black),
                          ],
                        ),
              ),
              const SizedBox(height: 13),
              Wrap(
                spacing: 8,
                runSpacing: 7,
                children: [
                  for (final value in [
                    detail.year,
                    detail.area,
                    detail.type,
                    detail.remarks,
                  ])
                    if (value.trim().isNotEmpty) _MetaChip(text: value),
                ],
              ),
              if (detail.des.trim().isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  detail.des,
                  maxLines: sideBySide ? 4 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: Colors.white.withValues(alpha: 0.76),
                    height: 1.55,
                    shadows: const [
                      Shadow(blurRadius: 12, color: Colors.black),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _TvActionButton(
                    label: _playing
                        ? '正在解析…'
                        : (widget.fromStart
                              ? '从头播放'
                              : (app
                                            .historyFor(
                                              detail.sourceKey,
                                              detail.id,
                                            )
                                            ?.positionMs ??
                                        0) >
                                    0
                              ? '继续播放'
                              : '立即播放'),
                    icon: _playing
                        ? Icons.hourglass_top_rounded
                        : Icons.play_arrow_rounded,
                    focusNode: _playFocus,
                    autofocus: episodes.isNotEmpty && !widget.autoPlay,
                    enabled: episodes.isNotEmpty && !_playing,
                    onTap: () => _play(_defaultEpisode),
                  ),
                  _TvActionButton(
                    label: favorite ? '已收藏' : '收藏',
                    icon: favorite
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    primary: false,
                    onTap: _toggleFavorite,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                episodes.isEmpty
                    ? '暂无可播放集数'
                    : '${detail.flags.isEmpty ? '' : '$_flag · '}${episodes.length} 集可选',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.50),
                  letterSpacing: 0.4,
                ),
              ),
            ],
          );
          if (!sideBySide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                poster,
                const SizedBox(width: 20),
                Expanded(child: info),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              poster,
              const SizedBox(width: 34),
              Expanded(child: info),
            ],
          );
        },
      ),
    );
  }

  Widget _buildFlags(
    BuildContext context,
    VodDetail detail,
    ImmersiveMetrics m,
  ) {
    return Padding(
      padding: EdgeInsets.fromLTRB(m.gutter, 0, m.gutter, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '播放线路',
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final flag in detail.flags)
                ImmersiveFocusable(
                  onTap: () {
                    if (_flag == flag) return;
                    setState(() {
                      _flag = flag;
                      _initialEpisode = 0;
                    });
                  },
                  builder: (context, active) => AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: _flag == flag
                          ? Theme.of(context).colorScheme.primary
                                .withValues(alpha: 0.20)
                          : Colors.white.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(
                        ImmersiveTokens.radiusButton,
                      ),
                      border: Border.all(
                        color: active || _flag == flag
                            ? ImmersiveTokens.focusRing(
                                Theme.of(context).colorScheme.primary,
                              )
                            : ImmersiveTokens.stroke,
                        width: active ? ImmersiveTokens.ringWidth : 1,
                      ),
                      boxShadow: active
                          ? ImmersiveTokens.focusShadow(
                              Theme.of(context).colorScheme.primary,
                            )
                          : const [],
                    ),
                    child: Text(
                      flag,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: _flag == flag
                            ? Theme.of(context).colorScheme.primary
                            : Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEpisodes(
    BuildContext context,
    VodDetail detail,
    ImmersiveMetrics m,
  ) {
    final theme = Theme.of(context);
    final episodes = _episodes;
    if (episodes.length > _episodeShelfThreshold) _alignEpisodeShelf();
    return Padding(
      padding: EdgeInsets.fromLTRB(m.gutter, 0, m.gutter, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 24,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                '选集',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${episodes.length} 集',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.46),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (episodes.isEmpty)
            Text(
              '这个线路没有返回可播放的集数',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: Colors.white.withValues(alpha: 0.54),
              ),
            )
          else if (episodes.length > _episodeShelfThreshold)
            // 集数多时改成横向货架：遥控器左右键一路按过去，不必在长网格里
            // 反复上下翻页。
            //
            // 焦点与滚动由 [_onShelfKey] / [_focusEpisode] 显式管理，不依赖默认
            // 方向键遍历：懒加载列表里相邻卡片可能还没构建，默认遍历会找不到
            // 下一项，焦点就跳出货架了。
            Focus(
              onKeyEvent: (node, event) => _onShelfKey(event),
              child: SizedBox(
                height: 82,
                child: ScrollConfiguration(
                  behavior: const MouseDragScrollBehavior(),
                  child: ListView.separated(
                    controller: _episodeShelfController,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(top: 6, bottom: 12),
                    itemCount: episodes.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(width: _episodeShelfGap),
                    itemBuilder: (context, index) {
                      final episode = episodes[index];
                      return SizedBox(
                        width: _episodeTileWidth,
                        child: _TvEpisodeTile(
                          focusNode: _episodeNode(index),
                          label: episode.name.trim().isEmpty
                              ? '第 ${index + 1} 集'
                              : episode.name.trim(),
                          selected: index == _defaultEpisode,
                          onTap: () => _play(index),
                        ),
                      );
                    },
                  ),
                ),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = (constraints.maxWidth / 154)
                    .floor()
                    .clamp(3, 8)
                    .toInt();
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(top: 6, bottom: 12),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: 58,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemCount: episodes.length,
                  itemBuilder: (_, index) {
                    final episode = episodes[index];
                    return _TvEpisodeTile(
                      label: episode.name.trim().isEmpty
                          ? '第 ${index + 1} 集'
                          : episode.name.trim(),
                      selected: index == _defaultEpisode,
                      onTap: () => _play(index),
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }

  /// 货架首帧把当前集滚进视口：续播第 80 集时不必从头按 80 次右键。
  ///
  /// 只有真正滚成功才记下对齐标记：列表还没挂上（例如刚从网格切过来）时
  /// 下一帧再试，最多 [retries] 次。
  void _alignEpisodeShelf([int retries = 3]) {
    final key = '$_flag|${_episodes.length}|$_defaultEpisode';
    if (key == _episodeShelfAlignedFor) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || key == _episodeShelfAlignedFor) return;
      if (!_episodeShelfController.hasClients) {
        if (retries > 0) _alignEpisodeShelf(retries - 1);
        return;
      }
      _episodeShelfAlignedFor = key;
      final target = _defaultEpisode;
      if (target <= 0) return;
      _scrollEpisodeIntoView(target);
    });
  }

  Widget _buildError(BuildContext context) {
    return Center(
      child: ImmersiveEmpty(
        title: '详情加载失败',
        message: _error ?? '请稍后重试',
        action: FilledButton.tonalIcon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('重新加载'),
        ),
      ),
    );
  }
}

class _TvBackdrop extends StatelessWidget {
  const _TvBackdrop({required this.image, required this.title});

  final String image;
  final String title;

  @override
  Widget build(BuildContext context) {
    final url = doubanImageDisplayUrl(image);
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF101A13), Color(0xFF060906), Color(0xFF10140F)],
            ),
          ),
        ),
        // 背景优先用横版剧照（豆瓣 / TMDB 补图），比模糊的竖版海报更有影院感；
        // 拿不到横图时 ImmersiveBackdrop 自己退到渐变占位。
        Positioned.fill(
          child: ImmersiveBackdrop(
            title: title,
            fallback: image,
            fit: BoxFit.cover,
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xF2080C08), Color(0xA2080C08), Color(0x40080C08)],
              stops: [0, 0.52, 1],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x77000000),
                Colors.transparent,
                Color(0xEE050805),
              ],
              stops: [0, 0.34, 1],
            ),
          ),
        ),
        if (url.isEmpty)
          Center(
            child: Text(
              title,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 54,
                fontWeight: FontWeight.w900,
                color: Colors.white.withValues(alpha: 0.045),
              ),
            ),
          ),
      ],
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({
    required this.image,
    required this.title,
    required this.width,
  });

  final String image;
  final String title;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final url = doubanImageDisplayUrl(image);
    return Container(
      width: width,
      height: width * 1.5,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 30,
            offset: Offset(0, 16),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: url.isEmpty
          ? DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    theme.colorScheme.primary.withValues(alpha: 0.34),
                    theme.colorScheme.primary.withValues(alpha: 0.08),
                  ],
                ),
              ),
              child: Center(
                child: Icon(
                  Icons.movie_rounded,
                  size: width * 0.28,
                  color: Colors.white.withValues(alpha: 0.42),
                ),
              ),
            )
          : Image.network(
              url,
              fit: BoxFit.cover,
              cacheWidth: (width * 2).round(),
              errorBuilder: (_, _, _) => Center(
                child: Icon(
                  Icons.movie_rounded,
                  size: width * 0.28,
                  color: Colors.white.withValues(alpha: 0.42),
                ),
              ),
            ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(
          color: Colors.white.withValues(alpha: 0.82),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _TvActionButton extends StatelessWidget {
  const _TvActionButton({
    required this.label,
    required this.icon,
    required this.onTap,
    this.primary = true,
    this.enabled = true,
    this.autofocus = false,
    this.focusNode,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool primary;
  final bool enabled;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ImmersiveFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      onTap: enabled ? onTap : () {},
      builder: (context, active) => AnimatedScale(
        scale: active ? ImmersiveTokens.scaleButton : 1,
        duration: ImmersiveTokens.focusDuration,
        curve: ImmersiveTokens.focusCurve,
        child: Opacity(
          opacity: enabled ? 1 : 0.48,
          child: Container(
            height: 64,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            decoration: BoxDecoration(
              color: primary
                  ? (active
                        ? theme.colorScheme.primary
                        : const Color(0xFFF2F5EF))
                  : Colors.white.withValues(alpha: active ? 0.18 : 0.09),
              borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
              border: Border.all(
                color: !primary && active
                    ? ImmersiveTokens.focusRing(theme.colorScheme.primary)
                    : Colors.transparent,
                width: active ? ImmersiveTokens.ringWidth : 1,
              ),
              boxShadow: primary && active
                  ? ImmersiveTokens.focusShadow(theme.colorScheme.primary)
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 25,
                  color: primary
                      ? (active
                            ? theme.colorScheme.onPrimary
                            : const Color(0xFF111710))
                      : Colors.white,
                ),
                const SizedBox(width: 10),
                Text(
                  label,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    color: primary
                        ? (active
                              ? theme.colorScheme.onPrimary
                              : const Color(0xFF111710))
                        : Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TvEpisodeTile extends StatelessWidget {
  const _TvEpisodeTile({
    required this.label,
    required this.onTap,
    this.selected = false,
    this.focusNode,
  });

  final String label;
  final VoidCallback onTap;
  final bool selected;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ImmersiveFocusable(
      focusNode: focusNode,
      onTap: onTap,
      builder: (context, active) => AnimatedScale(
        scale: active ? ImmersiveTokens.scaleChip : 1,
        duration: ImmersiveTokens.focusDuration,
        curve: ImmersiveTokens.focusCurve,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: active
                ? theme.colorScheme.primary.withValues(alpha: 0.24)
                : Colors.white.withValues(alpha: selected ? 0.13 : 0.07),
            borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
            border: Border.all(
              color: active
                  ? ImmersiveTokens.focusRing(theme.colorScheme.primary)
                  : (selected
                        ? theme.colorScheme.primary.withValues(alpha: 0.52)
                        : ImmersiveTokens.stroke),
              width: active ? ImmersiveTokens.ringWidth : 1,
            ),
            boxShadow: active
                ? ImmersiveTokens.focusShadow(theme.colorScheme.primary)
                : const [],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (active) ...[
                const Icon(Icons.play_arrow_rounded, size: 18),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 14.5,
                    fontWeight: active ? FontWeight.w900 : FontWeight.w700,
                    color: active
                        ? theme.colorScheme.primary
                        : Colors.white.withValues(alpha: 0.84),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
