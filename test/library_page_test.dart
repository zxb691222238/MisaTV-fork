import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/app.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/matching/source_ranking.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/immersive/immersive_history_page.dart';
import 'package:kniephos/ui/immersive/immersive_library_page.dart';
import 'package:kniephos/ui/immersive/immersive_widgets.dart';
import 'package:kniephos/ui/pages/history_page.dart';
import 'package:kniephos/ui/pages/player_page.dart';
import 'package:kniephos/ui/widgets/library_tabs.dart';
import 'package:kniephos/ui/widgets/poster_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The video_player implementation boundary is needed for deterministic retries.
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _directoryId = '电视剧/剧集/~xiaoya';
const _responseId = '电视剧/剧集~~~./其他目录/剧集/~xiaoya';

class _DirectorySource extends CmsSource {
  _DirectorySource(super.http);

  @override
  Future<VodDetail?> detail(SourceBean site, String id) async {
    if (id != _directoryId) return null;
    return VodDetail(
      id: _responseId,
      name: '剧集',
      sourceKey: site.key,
      flags: const ['Season 1'],
      episodes: const {
        'Season 1': [
          Episode(name: '第1集', url: 'episode/1'),
          Episode(name: '第2集', url: 'episode/2'),
        ],
      },
    );
  }
}

class _HistoryRetrySource extends SourceService {
  _HistoryRetrySource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final serveResult = Completer<PlayResult?>.sync();
  final serveRequests = <({String flag, String rawUrl})>[];
  final resolveRequests = <({String flag, String rawUrl})>[];

  @override
  Future<PlayResult?> replayViaServe({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
  }) {
    serveRequests.add((flag: flag, rawUrl: rawUrl));
    return serveResult.future;
  }

  @override
  Future<PlayResult> resolvePlay({
    required SourceBean site,
    required SiteConfig config,
    required String flag,
    required String rawUrl,
    bool jarReady = false,
  }) async {
    resolveRequests.add((flag: flag, rawUrl: rawUrl));
    return resolveRequests.length == 1
        ? const PlayResult(url: 'https://drive.quark.cn/old.mkv')
        : const PlayResult(url: 'https://example.invalid/fresh.mp4');
  }
}

class _HistoryTestVideoPlatform extends VideoPlayerPlatform {
  final _events = <StreamController<VideoEvent>>[];

  int get opens => _events.length;

  @override
  Future<void> init() async {}

  void failOpen() => _events.last.addError(
    PlatformException(
      code: 'VideoError',
      message: 'invalid or unsupported media',
    ),
  );

  void finishOpen() => _events.last.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 12),
      size: const Size(640, 360),
    ),
  );

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    _events.add(StreamController<VideoEvent>());
    return _events.length - 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId].stream;

  @override
  Future<void> dispose(int playerId) async {
    unawaited(_events[playerId].close());
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

class _EmptyHistorySearch extends SearchService {
  _EmptyHistorySearch(super.sourceService);

  final _results = StreamController<SearchProgress>(
    sync: true,
    onCancel: () async {},
  );

  @override
  Stream<SearchProgress> search(
    String keyword,
    List<SourceBean> sites, {
    Set<String> blockedSources = const {},
    AutoSwitchSearchFilter? autoFilter,
  }) => _results.stream;

  void finish() {
    _results.add(
      const SearchProgress(
        items: [],
        perSource: [],
        done: 0,
        total: 0,
        finished: true,
      ),
    );
    unawaited(_results.close());
  }
}

Future<AppState> _app({
  bool directorySource = false,
  SourceService Function(AppHttp)? sourceFactory,
  bool emptySearch = false,
}) async {
  final http = AppHttp();
  final source =
      sourceFactory?.call(http) ??
      SourceService(
        directorySource ? _DirectorySource(http) : CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: emptySearch
        ? _EmptyHistorySearch(source)
        : SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
}

Widget _wrap(AppState app, Widget home) => AppScope(
  state: app,
  child: MaterialApp(theme: ThemeData.dark(useMaterial3: true), home: home),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('历史页共用片名补图，不把播放请求头发给海报站点', (tester) async {
    final app = await _app();
    const item = HistoryItem(
      key: 'movie',
      name: '测试影片',
      updatedAt: 1,
      pic: 'https://example.invalid/poster.jpg',
      headers: {'Referer': 'https://player.invalid/'},
    );
    app.history = [item];
    for (final page in [const HistoryPage(), const ImmersiveHistoryPage()]) {
      await tester.pumpWidget(_wrap(app, Scaffold(body: page)));
      final poster = tester.widget<PosterImage>(find.byType(PosterImage));
      expect(poster.name, item.name);
      expect(poster.sources.single.$1, item.pic);
      expect(poster.sources.single.$2, isEmpty);
      expect(poster.cacheWidth, page is HistoryPage ? 200 : 420);
    }
  });

  testWidgets('继续观看横卡补图，普通横卡保持原有加载方式', (tester) async {
    for (final history in [true, false]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ImmersiveWideCard(
              title: '测试影片',
              fallback: 'https://example.invalid/wide.jpg',
              historyPoster: history,
              onTap: () {},
            ),
          ),
        ),
      );
      expect(find.byType(PosterImage), history ? findsOneWidget : findsNothing);
    }
  });

  test('新历史保留成功请求详情的目录 ID，并继续用响应 ID 标识影片', () async {
    final app = await _app(directorySource: true);
    const site = SourceBean(key: 'source', name: '测试源', type: 1, api: '');
    final detail = (await app.sourceService.detail(site, _directoryId))!;
    expect(detail.id, _responseId);
    expect(detail.detailLookupId, _directoryId);
    await app.recordHistory(
      detail: detail,
      site: site,
      flag: 'Season 1',
      episodeName: '第2集',
      episodeIndex: 1,
      url: 'https://example.invalid/2.mp4',
      positionMs: 15000,
    );
    final saved = HistoryItem.fromJson(app.history.single.toJson());
    expect(saved.vodId, _responseId);
    expect(saved.detailLookupId, _directoryId);
    final restored = await app.sourceService.detail(site, saved.detailLookupId);
    expect(restored?.episodeList(saved.flag), hasLength(2));

    await app.updateHistoryProgress(saved.key, 16000, 60000);
    expect(app.history.single.detailLookupId, _directoryId);
  });

  for (final (detailFails, autoSwitch) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets('历史播放器处理后台详情加载（失败=$detailFails，自动换源=$autoSwitch）', (
      tester,
    ) async {
      final app = await _app(emptySearch: autoSwitch);
      if (autoSwitch) {
        await app.setPlayerSettings(
          app.playerSettings.copyWith(autoSwitchLine: true),
        );
      }
      final loading = Completer<VodDetail?>();
      var detailLoads = 0;
      const detail = VodDetail(
        id: 'show',
        name: '剧集',
        sourceKey: 'source',
        flags: ['line'],
        episodes: {
          'line': [Episode(name: '第2集', url: 'episode/2')],
        },
      );
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _wrap(
          app,
          PlayerPage(
            session: PlayerSession(
              detail: detail,
              site: const SourceBean(
                key: 'source',
                name: '测试源',
                type: 1,
                api: '',
              ),
              flag: 'line',
              episodeIndex: 0,
              episodes: detail.episodeList('line'),
              initialPlay: const PlayResult(url: '', flag: 'line'),
              ephemeral: !autoSwitch,
              loadFullDetail: () {
                detailLoads++;
                return loading.future;
              },
              historyEpisodeIndex: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      if (autoSwitch) {
        expect(detailLoads, 0);
        (app.searchService as _EmptyHistorySearch).finish();
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }
      expect(detailLoads, 1);

      IconButton button(String tooltip) => tester.widget<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == tooltip,
        ),
      );
      expect(button('上一集').onPressed, isNull);
      expect(button('下一集').onPressed, isNull);
      // 顶栏播放列表已按 V3 去重；普通版走底栏「选集」，TV 语义从「更多」进入。
      final episodesAction = find.byKey(
        const ValueKey('chrome-action-episodes'),
      );
      if (episodesAction.hitTestable().evaluate().isNotEmpty) {
        await tester.tap(episodesAction);
      } else {
        // TV 语义：C 键打开聚合菜单，再从菜单进入选集。
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.pumpAndSettle();
        await tester.tap(find.text('选集').last);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('line · 共 1 集'), findsOneWidget);

      if (detailFails) {
        loading.completeError(StateError('详情加载失败'));
      } else {
        loading.complete(
          const VodDetail(
            id: 'show',
            name: '剧集',
            sourceKey: 'source',
            flags: ['line'],
            episodes: {
              'line': [
                Episode(name: '第1集', url: 'episode/1'),
                Episode(name: '第2集', url: 'episode/2'),
                Episode(name: '第3集', url: 'episode/3'),
              ],
            },
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('line · 共 ${detailFails ? 1 : 3} 集'), findsOneWidget);
      Navigator.of(
        tester.element(find.text('line · 共 ${detailFails ? 1 : 3} 集')),
      ).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final expectedAction = detailFails ? isNull : isNotNull;
      expect(button('上一集').onPressed, expectedAction);
      expect(button('下一集').onPressed, expectedAction);
      await tester.pumpWidget(const SizedBox.shrink());
      // 等播放器启动时安排的控件隐藏计时结束。
      await tester.pump(const Duration(seconds: 3));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  testWidgets('历史选集等壳内取流和延时取链重试完成后再补全', (tester) async {
    final app = await _app(sourceFactory: _HistoryRetrySource.new);
    final source = app.sourceService as _HistoryRetrySource;
    final platform = _HistoryTestVideoPlatform();
    final previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const initialDetail = VodDetail(
      id: 'show',
      name: '剧集',
      sourceKey: 'source',
      flags: ['old'],
      episodes: {
        'old': [Episode(name: '第2集', url: 'episode/2')],
      },
    );
    var detailLoads = 0;
    await tester.pumpWidget(
      _wrap(
        app,
        PlayerPage(
          session: PlayerSession(
            detail: initialDetail,
            site: const SourceBean(
              key: 'source',
              name: '测试源',
              type: 3,
              api: 'csp_Test',
            ),
            flag: 'old',
            episodeIndex: 0,
            episodes: initialDetail.episodeList('old'),
            loadFullDetail: () async {
              detailLoads++;
              return const VodDetail(
                id: 'show',
                name: '剧集',
                sourceKey: 'source',
                flags: ['new'],
                episodes: {
                  'new': [
                    Episode(name: '第1集', url: 'new/1'),
                    Episode(name: '第2集', url: 'episode/2'),
                  ],
                },
              );
            },
            historyEpisodeIndex: 1,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(platform.opens, 1);
    expect(detailLoads, 0);

    await tester.pump(const Duration(seconds: 25));
    expect(source.serveRequests, [(flag: 'old', rawUrl: 'episode/2')]);
    expect(detailLoads, 0);
    source.serveResult.complete(
      const PlayResult(url: 'http://127.0.0.1:1234/chunk/video.mkv'),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 8));
    expect(platform.opens, 2);
    expect(detailLoads, 0);

    platform.failOpen();
    await tester.pump();
    expect(detailLoads, 0);
    expect(source.resolveRequests, [(flag: 'old', rawUrl: 'episode/2')]);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 800));
    expect(source.resolveRequests, [
      (flag: 'old', rawUrl: 'episode/2'),
      (flag: 'old', rawUrl: 'episode/2'),
    ]);
    expect(platform.opens, 3);
    expect(detailLoads, 0);

    platform.finishOpen();
    await tester.pumpAndSettle();
    expect(detailLoads, 1);
    expect(app.history.single.episodeName, '第2集');
    expect(app.history.single.episodeIndex, 1);
    // 顶栏播放列表已按 V3 去重；补全结果直接看播放器标题里的集名与新线路。
    expect(find.textContaining('第2集 · 测试源 · new'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('两个分页的顺序与标签固定：历史在前、收藏在后', () {
    // 顺序决定 IndexedStack 下标与遥控器 Tab 顺序，两套外壳都依赖它。
    expect(LibraryTab.values, [LibraryTab.history, LibraryTab.favorites]);
    expect(LibraryTab.history.label, '历史');
    expect(LibraryTab.favorites.label, '收藏');
  });

  testWidgets('默认停在历史分页，空态给出提示', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveLibraryPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('追片'), findsOneWidget);
    // 历史为空时的空态文案，说明默认分页就是历史。
    expect(find.text('还没有观看记录'), findsOneWidget);
    // 默认焦点落在历史分页的胶囊上，遥控器可以直接左右切换。
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'immersive-library-tab-0',
    );
  });

  testWidgets('确定键切到收藏分页后焦点跟随', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveLibraryPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'immersive-library-tab-1',
    );
    // 收藏分页的空态文案出现，历史分页被 IndexedStack 保留但不显示。
    expect(find.text('还没有收藏'), findsOneWidget);
  });

  testWidgets('窄屏与横屏矮屏都不溢出', (tester) async {
    final app = await _app();
    await tester.pumpWidget(_wrap(app, const ImmersiveLibraryPage()));
    await tester.pump();

    for (final size in const [
      Size(1920, 1080),
      Size(960, 540),
      Size(390, 844),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull, reason: 'size=$size');
    }
    await tester.binding.setSurfaceSize(null);
  });
}
