import 'dart:async';

import '../core/logging/app_log.dart';
import '../models/site_config.dart';
import '../models/vod.dart';
import 'jar_spider/spider_failure.dart';
import 'matching/search_query.dart';
import 'matching/source_ranking.dart';
import 'matching/title_matching.dart';
import 'search_round.dart';
import 'source_circuit_breaker.dart';
import 'source_service.dart';

class SearchService {
  SearchService(
    this.sourceService, {
    SourceCircuitBreaker? breaker,
    this.roundBudget = _defaultRoundBudget,
  }) : breaker = breaker ?? SourceCircuitBreaker();
  final SourceService sourceService;

  /// 源健康度：连续失败按阶梯冷却，成功一次自愈。
  final SourceCircuitBreaker breaker;

  /// 一轮搜索结束后回调。只在正常结束时触发一次。
  void Function()? onRoundFinished;

  /// 健康度变化（失败 / 成功）后回调，由 AppState 负责落盘。
  void Function()? onHealthChanged;

  /// 健康记录的身份：同一个 key 在不同订阅里可能指向不同 API，带上 api 避免串状态。
  static String healthKeyOf(SourceBean site) => '${site.key}\u0000${site.api}';

  /// 设置页手动体检的结果同步给熔断器：成功即自愈，失败计入连续失败。
  void markSiteHealthy(SourceBean site) {
    breaker.recordSuccess(healthKeyOf(site));
    onHealthChanged?.call();
  }

  void markSiteFailed(SourceBean site, Object error) {
    breaker.recordFailure(healthKeyOf(site), error);
    onHealthChanged?.call();
  }

  static const _emitInterval = Duration(milliseconds: 160);
  static const _cacheTtl = Duration(minutes: 5);
  static const _cacheMax = 300;

  /// 关键词级聚合缓存：同一个词 + 同一批参与源，几分钟内重搜直接返回上一轮
  /// 合并结果（从详情页返回再搜同一个词时不必重新逐源合并排序）。
  static const _queryCacheTtl = Duration(minutes: 3);
  static const _queryCacheMax = 40;

  /// 尾部收口：结果已经够用、且剩下的全是慢源（type=3）时，再等这么久就收口。
  ///
  /// 订阅里几十个 JAR 源会把「搜索中」拖满整轮预算；用户其实早就看到结果了。
  static const _tailMinResults = 12;
  static const _tailGrace = Duration(seconds: 6);

  /// 一轮聚合搜索的硬预算：到点先收起界面并作废排队中的 JAR 调用。
  /// 已返回的结果全部保留；只是不再等剩下的慢源，避免 100 个源排队几分钟。
  static const _defaultRoundBudget = Duration(seconds: 18);
  final Duration roundBudget;

  /// 同源同关键词的短期结果缓存：搜索页来回切关键词时不必重复打源站。
  final Map<String, _SearchCacheEntry> _cache = {};
  final Map<String, int> _avgLatencyMs = {};

  /// 关键词级聚合缓存（见 [_queryCacheTtl]）。
  final Map<String, _QueryCacheEntry> _queryCache = {};

  /// 搜索代际号：`search()` 每调用一次自增，旧代际的结果一律丢弃。
  int _generation = 0;

  /// 当前这一轮的取消入口。打开详情 / 播放时调用 [cancelActiveRound]，
  /// 让搜索立刻收口并释放正被搜索占用的 JAR host，避免详情取链排在搜索后面。
  void Function()? _cancelActiveRound;

  /// [generation] 非空时仅在当前活动轮次仍是该代际时才取消；
  /// 自动换源持有自己的代际号，用户新开的搜索轮次不会被误取消。
  void cancelActiveRound({int? generation}) {
    if (generation != null && generation != _generation) return;
    _cancelActiveRound?.call();
  }

  void clearCache() {
    _cache.clear();
    _queryCache.clear();
  }

  /// [sites] 应是已按当前运行时就绪情况筛过的可用站点（见 `AppState.usableSites`）。
  ///
  /// 这里不能再按 `SourceBean.supported` 过滤：JAR 蜘蛛的 `supported` 恒为 false，
  /// 只能由 `AppState.isSiteUsable` 结合 `jarReady` 判定；旧写法会把全部 JAR 源
  /// 排除在搜索之外，表现为「搜什么都是 0 条」。
  Stream<SearchProgress> search(
    String keyword,
    List<SourceBean> sites, {
    Set<String> blockedSources = const {},
    AutoSwitchSearchFilter? autoFilter,
  }) {
    // 结构化语法：`year:2024 type:电影 -广告` 等在这里拆开。
    // 关键词之外的条件只能就地过滤（CMS 接口不接受附加字段），见 search_query.dart。
    // 单源收窄不在这里做 —— 搜索页的 `@源名` 已经收窄了 scope。
    final parsed = parseSearchQuery(keyword);
    final query = parsed.keyword;
    final usable = sites
        .where((s) => s.searchable == 1 && !blockedSources.contains(s.key))
        .toList();
    final siteByKey = <String, SourceBean>{
      for (final site in usable) site.key: site,
    };

    /// 结果排序：CMS 优先，其次 Kazumi，再 JS/PY，最后 JAR/加固壳。
    /// 慢源（尤其需要启动 JVM 的 JAR）不把 CMS 结果往后挤。
    int tierOf(VodItem item) {
      final site = siteByKey[item.sourceKey];
      if (site == null) return 4;
      if (site.isJarSpider) return 3;
      if (site.type == 3) return 2;
      if (site.isKazumi) return 1;
      return 0;
    }

    final controller = StreamController<SearchProgress>();
    // 每次 search() 领一个代际号：流的消费者可以「先取消订阅、再发起新搜索」，
    // 而 cancel 回调与在途的源请求不是同步的 —— 旧搜索的 emit 仍可能在
    // 新搜索已经开始之后才到达。用代际号让旧搜索彻底闭嘴，而不是只靠布尔位。
    final generation = ++_generation;
    _cancelActiveRound = null;
    sourceService.beginSearchRound(generation);
    var cancelled = false;
    bool stale() => cancelled || generation != _generation;
    var closed = false;
    Timer? emitTimer;
    Timer? budgetTimer;
    Timer? tailTimer;
    controller.onCancel = () {
      cancelled = true;
      emitTimer?.cancel();
      budgetTimer?.cancel();
      tailTimer?.cancel();
      sourceService.cancelSearchRound(generation);
    };
    // 关键词级聚合缓存命中：直接回放上一轮的最终结果（finished），不再打源站。
    final queryKey = '$query\u0000${usable.map((s) => s.key).join(',')}';
    final cachedRound = _queryCache[queryKey];
    if (cachedRound != null) {
      if (DateTime.now().difference(cachedRound.at) < _queryCacheTtl) {
        final cached = cachedRound.progress;
        // 缓存命中也要按本轮 autoFilter 重算排除项：普通查询与自动查询
        // 交替命中同一关键词缓存时不能复用上一轮的结论。
        final exclusions = <String, String>{};
        if (autoFilter != null) {
          final seen = <String>{};
          void evaluate(VodItem item) {
            final key = '${item.sourceKey}|${item.id}';
            if (!seen.add(key)) return;
            final verdict = autoFilter.evaluate(item);
            if (!verdict.autoEligible) {
              exclusions[key] = verdict.reason ?? 'autoExcluded';
            }
          }

          if (cached.sourceItems.isNotEmpty) {
            for (final items in cached.sourceItems.values) {
              items.forEach(evaluate);
            }
          } else {
            cached.aggregatedItems.forEach(evaluate);
          }
        }
        controller.add(
          SearchProgress(
            items: cached.items,
            allItems: cached.allItems,
            perSource: cached.perSource,
            sourceItems: cached.sourceItems,
            done: cached.done,
            total: cached.total,
            finished: cached.finished,
            timedOut: cached.timedOut,
            filterSummary: cached.filterSummary,
            autoExclusions: exclusions,
            generation: generation,
          ),
        );
        controller.close();
        return controller.stream;
      }
      _queryCache.remove(queryKey);
    }
    if (query.isEmpty || usable.isEmpty) {
      controller.add(
        SearchProgress(
          items: const [],
          perSource: const [],
          done: 0,
          total: usable.length,
          finished: true,
        ),
      );
      controller.close();
      return controller.stream;
    }

    // 增量合并：不再每来一个源就重新扫描全部结果。
    final merged = <String, VodItem>{};
    final counts = <String, int>{};
    final perSource = <SearchPerSource>[];
    final sourceItems = <String, List<VodItem>>{};
    final autoExclusions = <String, String>{};
    var done = 0;
    // 尾部收口用：快源（CMS 等）与慢源（type=3）各自的总数 / 已完成数。
    var fastTotal = 0;
    var fastDone = 0;
    var slowTotal = 0;
    var slowDone = 0;
    // 关键词级缓存只存「干净」的一轮：有源失败 / 被跳过 / 超时收口都不存，
    // 否则重搜会一直回放旧结果，熔断恢复与零结果探测就永远等不到。
    var anyFailed = false;
    var anySkipped = false;
    // 相关度分只跟片名有关：每次上屏都对全部条目重算，源多时是明显的 CPU 热点
    // （低端安卓 / TV 上每次 emit 都掉帧）。按片名缓存一次即可。
    final scores = <String, int>{};
    int scoreOf(String name) =>
        scores.putIfAbsent(name, () => searchTitleScore(query, name));

    void absorb(VodItem item) {
      // 结构化过滤（year / type / area / 排除词）在 `run()` 里对 rawItems 做过；
      // 这里只做合并去重。相关性不参与过滤，只参与排序（见 snapshot()）。
      final key = _dedupeKey(item);
      counts[key] = (counts[key] ?? 0) + 1;
      final existing = merged[key];
      if (existing == null) {
        merged[key] = item;
        return;
      }
      // 同片多源：保留响应更快的源类型（CMS），顺带补封面。
      final keep = tierOf(item) < tierOf(existing) ? item : existing;
      final other = identical(keep, item) ? existing : item;
      final pic = keep.pic.isEmpty && other.pic.isNotEmpty ? other.pic : null;
      merged[key] = (pic == null && identical(keep, existing))
          ? existing
          : _copyItem(keep, pic: pic);
    }

    List<VodItem> rankItems(List<VodItem> out) {
      // 相关度优先：名称完全一致 > 前缀 > 包含 > 模糊相似；同级再按源类型。
      final ranked = [
        for (final item in out) (item: item, score: scoreOf(item.name)),
      ];
      ranked.sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        final byTier = tierOf(a.item).compareTo(tierOf(b.item));
        if (byTier != 0) return byTier;
        final byName = a.item.name.compareTo(b.item.name);
        if (byName != 0) return byName;
        final bySource = a.item.sourceName.compareTo(b.item.sourceName);
        if (bySource != 0) return bySource;
        return a.item.id.compareTo(b.item.id);
      });
      return [for (final row in ranked) row.item];
    }

    List<VodItem> snapshot() {
      final out = <VodItem>[];
      for (final entry in merged.entries) {
        final others = (counts[entry.key] ?? 1) - 1;
        final same = others > 0 ? others : 0;
        final item = entry.value;
        out.add(
          same == item.sameFromOtherSources
              ? item
              : _copyItem(item, sameFromOtherSources: same),
        );
      }
      return rankItems(out);
    }

    /// 「全部」必须与各分类计数一致：保留每个源的原始条目，不做跨源同名去重。
    /// 否则网盘/CMS 先返回的同名资源会把视频网站结果折叠掉。
    List<VodItem> allSnapshot() {
      final out = <VodItem>[];
      for (final list in sourceItems.values) {
        for (final item in list) {
          final others = (counts[_dedupeKey(item)] ?? 1) - 1;
          final same = others > 0 ? others : 0;
          out.add(
            same == item.sameFromOtherSources
                ? item
                : _copyItem(item, sameFromOtherSources: same),
          );
        }
      }
      return rankItems(out);
    }

    void emit({required bool finished, bool timedOut = false}) {
      if (stale() || closed) return;
      if (finished) {
        budgetTimer?.cancel();
        tailTimer?.cancel();
      }
      final progress = SearchProgress(
        items: snapshot(),
        allItems: allSnapshot(),
        perSource: List.of(perSource),
        sourceItems: Map<String, List<VodItem>>.from(sourceItems),
        done: done,
        total: usable.length,
        finished: finished,
        timedOut: timedOut,
        filterSummary: parsed.filterSummary,
        autoExclusions: Map<String, String>.from(autoExclusions),
        generation: generation,
      );
      controller.add(progress);
      if (finished) {
        closed = true;
        // 本轮的全部耗时已经齐了，交给上层落盘，下次启动沿用学到的顺序。
        // 只在这一轮仍然有效时回调：被取消 / 换代的那轮不写盘。
        if (!stale()) {
          onRoundFinished?.call();
          if (query.isNotEmpty && !timedOut && !anyFailed && !anySkipped) {
            _rememberQuery(queryKey, progress);
          }
        }
        unawaited(controller.close());
      }
    }

    // 搜索页每个源完成都会 setState 重建结果网格；把高频事件压到 80ms
    // 一次，既保持流式上屏，又避免十几个源同时返回时连续掉帧。
    void scheduleEmit() {
      emitTimer?.cancel();
      if (done >= usable.length) {
        emit(finished: true);
      } else {
        emitTimer = Timer(_emitInterval, () => emit(finished: false));
      }
    }

    /// 尾部收口：结果够用、且只剩慢源时，再等 [_tailGrace] 就收口。
    void maybeStartTailTimer() {
      if (tailTimer != null || closed || stale()) return;
      if (merged.length < _tailMinResults) return;
      if (fastDone < fastTotal) return;
      if (slowDone >= slowTotal) return;
      tailTimer = Timer(_tailGrace, () {
        if (stale() || closed) return;
        AppLog.i('search', '结果已够用且只剩慢源，${_tailGrace.inSeconds}s 后收口（剩余源不再等待）');
        sourceService.cancelSearchRound(generation);
        emit(finished: true, timedOut: true);
      });
    }

    Future<void> run(SourceBean site) async {
      final started = DateTime.now().millisecondsSinceEpoch;
      final healthKey = healthKeyOf(site);
      try {
        // 同源同关键词 2 分钟内直接复用结果，不重复请求源站。
        final cacheKey = '${site.key}\u0000$query';
        final cached = _cache[cacheKey];
        final fresh =
            cached != null && DateTime.now().difference(cached.at) < _cacheTtl;
        if (cached != null && !fresh) _cache.remove(cacheKey);
        List<VodItem>? cachedItems;
        if (cached != null && fresh) cachedItems = cached.items;
        List<VodItem> rawItems;
        if (cachedItems != null) {
          rawItems = cachedItems;
        } else {
          // 蜘蛛源（尤其常驻 JVM 首次 init）比 CMS 慢得多，给它更宽的窗口；
          // 但也别无限等：本机日志 364 次采样里最慢一次是 32.5 秒。以前是
          // timeout+35，默认 15 秒就变成 50 秒，一个卡死源能把整轮拖到 50 秒以上。
          final timeoutSeconds = site.type == 3
            ? (site.timeout + 4).clamp(10, 15)
            : site.timeout.clamp(6, 10);
          try {
            // 轮次号放进 Zone：JAR 蜘蛛在排队起 JVM 前会比对当前轮次，
            // 新搜索 / 取消 / 预算到期后旧调用直接退出，不再后台跑几分钟。
            rawItems = await runZoned(
              () => sourceService.search(site, query),
              zoneValues: {searchRoundZoneKey: generation},
            ).timeout(Duration(seconds: timeoutSeconds));
          } catch (e) {
            // 只有真正打到源站失败才计入健康度；本地处理异常不背这个锅。
            // 已过期 / 被取消的搜索也不能写健康度：它可能属于上一轮用户已放弃
            // 的关键词，污染熔断器会让该源在后续正常搜索里被误判为冷却中。
            if (e is! SearchCancelledException && !stale()) {
              breaker.recordFailure(healthKey, e);
              anyFailed = true;
              onHealthChanged?.call();
            }
            rethrow;
          }
          breaker.recordSuccess(healthKey);
          // 熔断只管失败；「成功但 0 条」单独记账，长期零结果的源后续会被跳过。
          if (rawItems.isEmpty) {
            breaker.recordEmpty(healthKey);
          } else {
            breaker.recordHit(healthKey);
          }
          onHealthChanged?.call();
          _remember(cacheKey, rawItems);
        }
        if (stale()) return;
        // 「只看某个源」用的是 sourceItems，它同样要经过结构化过滤
        // （`year:` / `type:` / `area:` / 排除词——那些是用户显式写的条件）。
        //
        // **不做相关性过滤**：任何基于字符串的相关性判定都会误杀译名与别名
        // （「NARUTO」vs「火影忍者」在字符串层面毫无关系）。误杀的代价是
        // 「这个源搜不到东西」，比多显示几条噪音严重得多。相关度只用于排序，
        // 见下方 snapshot()。
        final items = <VodItem>[
          for (final e in rawItems)
            if (parsed.accepts(
              name: e.name,
              year: e.year,
              type: e.type,
              area: e.area,
            ))
              VodItem(
                id: e.id,
                name: e.name,
                pic: e.pic,
                remarks: e.remarks,
                year: e.year,
                area: e.area,
                type: e.type,
                sourceKey: e.sourceKey,
                tag: e.tag,
                sourceName: site.displayName,
              ),
        ];
        for (final item in items) {
          if (autoFilter != null) {
            final verdict = autoFilter.evaluate(item);
            if (!verdict.autoEligible) {
              autoExclusions['${item.sourceKey}|${item.id}'] =
                  verdict.reason ?? 'autoExcluded';
            }
          }
          absorb(item);
        }
        sourceItems[site.key] = items;
        final ms = DateTime.now().millisecondsSinceEpoch - started;
      if (cachedItems == null) {
        final prev = _avgLatencyMs[healthKey];
        _avgLatencyMs[healthKey] = prev == null ? ms : ((prev * 3 + ms) ~/ 4);
      }
        perSource.add(
          SearchPerSource(
            key: site.key,
            name: site.displayName,
            status: items.isEmpty ? 'empty' : 'ok',
            count: items.length,
            ms: ms,
          ),
        );
        AppLog.i(
          'search',
          '源 ${site.key} ${cachedItems != null ? '缓存 ' : ''}'
              '${items.isEmpty ? '空' : '${items.length} 条'} ${ms}ms',
        );
      } catch (e) {
        if (e is SearchCancelledException) return;
        if (stale()) return;
        final ms = DateTime.now().millisecondsSinceEpoch - started;
        // 原始错误常常是英文堆栈或一句「常驻蜘蛛调用失败」，用户看不出该做什么。
        // 这里归因成「缺少运行时 / 源失效 / 网络异常…」并附上下一步动作；
        // 完整原文仍然写进日志，排查时不受影响。
        final failure = classifySpiderFailure(e);
        perSource.add(
          SearchPerSource(
            key: site.key,
            name: site.displayName,
            status: 'error',
            error: failure.message,
            ms: ms,
          ),
        );
        AppLog.e('search', '源 ${site.key} 失败 ${ms}ms（${failure.kind.name}）', e);
      } finally {
        if (!stale()) {
          done++;
          if (site.type == 3) {
            slowDone++;
          } else {
            fastDone++;
          }
          scheduleEmit();
          maybeStartTailTimer();
        }
      }
    }

    // 源健康度：冷却中的源直接跳过，但仍以失败状态出现在 perSource 里，
    // 避免用户以为这个源根本没参与搜索。冷却结束会自动放行一次探测。
    final available = <SourceBean>[];
    for (final site in usable) {
      final key = healthKeyOf(site);
      if (breaker.isAvailable(key)) {
        // 长期「成功但 0 条」的源：隔几轮放行一次探测，其余轮次直接跳过。
        if (breaker.shouldSkipAsEmpty(key)) {
          perSource.add(
            SearchPerSource(
              key: site.key,
              name: site.displayName,
              status: 'error',
              error:
                  '长期无结果，暂时跳过（每 ${SourceCircuitBreaker.emptyProbeEvery} '
                  '次搜索探测一次）',
              ms: 0,
            ),
          );
          sourceItems[site.key] = const <VodItem>[];
          done++;
          anySkipped = true;
          continue;
        }
        available.add(site);
        continue;
      }
      final minutes = _cooldownMinutes(breaker.cooldownRemaining(key));
      perSource.add(
        SearchPerSource(
          key: site.key,
          name: site.displayName,
          status: 'error',
          error: '近期连续失败，冷却中（约 $minutes 分钟）；可在设置中体检后恢复',
          ms: 0,
        ),
      );
      sourceItems[site.key] = const <VodItem>[];
      done++;
      anySkipped = true;
    }
    if (available.isEmpty) {
      emit(finished: true);
      return controller.stream;
    }

    // CMS 与蜘蛛各自独立并发：以前只要订阅里有一个 type=3 源，所有源都退化为
    // 3 个 worker，几十个普通 CMS 要排队几十轮，整体搜索比原版慢一个量级。
    // CMS 16 个 worker：只是一次 HTTP GET，瓶颈在源站。
    //
    // 蜘蛛池以前限 3（后来 6），理由是「JAR 源常驻 host 有上限」。这是误判：
    //   · 蜘蛛源慢的主因是**等源站响应**（网络 I/O），不是本地 CPU；限并发只是
    //     让慢源排队，把总耗时按 ceil(N/并发) 成倍拉长；
    //   · 真正需要限流的是「每个 JAR 源能起几只 JVM」，那一层由
    //     `JarSpiderService._servePoolMax` 独立兜住，多出来的请求会自动排队；
    //   · JS / PY 源各有自己的执行器池，同样不吃这个 worker 数。
    // 所以这里按源数量放开：让所有源同时发出去，谁先回来谁先上屏。
    // 蜘蛛池并发 = 池内源数量（见上方说明），上限只用来防御异常大的订阅。

    // 启动顺序：健康度优先（近期失败的源排后），同类内保持订阅原顺序。
    final cmsSites = _orderByHealth(available.where((s) => s.type != 3));
    // 同类（type=3）里 JS / PY 先跑，需要冷启动 JVM 的 JAR / 加固壳排最后，
    // 让不依赖 JVM 的源先返回结果。
    final spiderSites = _orderByHealth(
      available.where((s) => s.type == 3),
      jarLast: true,
    );
    fastTotal = cmsSites.length;
    slowTotal = spiderSites.length;

    // CMS 与蜘蛛各自独立并发。
    // CMS 16 个 worker：只是一次 HTTP GET，瓶颈在源站。
    const cmsConcurrency = 16;
    //
    // 关键理由：蜘蛛源慢是**在等源站响应**（网络 I/O），不是吃本地 CPU。
    // 限并发只会让慢源排队，总耗时按 ceil(N/并发) 成倍拉长；而真正需要
    // 限流的是「每个 JAR 源起几只 JVM」，那由 JarSpiderService._servePoolMax
    // 独立兜住，多出的请求会自动排队。JS / PY 也各有自己的执行器池。
    const int spiderConcurrencyCap = 32;
    final spiderConcurrency = spiderSites.length < spiderConcurrencyCap
        ? spiderSites.length
        : spiderConcurrencyCap;

    Future<void> runPool(List<SourceBean> pool, int concurrency) async {
      var cursor = 0;
      Future<void> worker() async {
        while (!stale()) {
          final index = cursor++;
          if (index >= pool.length) return;
          await run(pool[index]);
        }
      }

      final count = pool.length < concurrency ? pool.length : concurrency;
      await Future.wait([for (var i = 0; i < count; i++) worker()]);
    }

    // 硬预算：到点先让界面收口，并作废 JAR 队列里还没开始的调用。
    // 已返回的结果全部保留，只是不再等剩下的慢源（100 个源排队几分钟的根因）。
    budgetTimer = Timer(roundBudget, () {
      if (stale() || closed) return;
      AppLog.i('search', '搜索达到 ${roundBudget.inSeconds}s 预算，先收起已返回结果（剩余源不再等待）');
      sourceService.cancelSearchRound(generation);
      emit(finished: true, timedOut: true);
    });

    _cancelActiveRound = () {
      if (stale() || closed) return;
      AppLog.i('search', '打开详情 / 播放，取消本轮剩余搜索');
      sourceService.cancelSearchRound(generation);
      emit(finished: true, timedOut: true);
    };

    unawaited(() async {
      // CMS 与蜘蛛**同时**启动。
      //
      // 原来蜘蛛要等 1200ms 才开跑，理由是「JVM 冷启动抢 CPU 拖慢 CMS」。但那是
      // 早期只有 3 个 worker、CMS 也要排队时的权衡；现在 CMS 有 16 个 worker、
      // 蜘蛛并发也不受限，这 1.2 秒只是让整轮搜索无条件晚了 1.2 秒 —— 用户感受
      // 得到的就是「点搜索后什么都没发生」。JVM 冷启动的 CPU 争抢交给操作系统
      // 调度即可，不值得用固定延迟去换。
      final cmsRun = runPool(cmsSites, cmsConcurrency);
      final spiderRun = runPool(spiderSites, spiderConcurrency);
      await Future.wait([cmsRun, spiderRun]);
    }());
    return controller.stream;
  }

  /// 同档内按健康度排：健康 / 未知（0 次失败）→ 近期单次失败 → 原顺序兜底。
  ///
  /// [jarLast] 用于蜘蛛池：JAR / 加固壳需要冷启动 JVM，仍排在 JS / PY 之后。
  List<SourceBean> _orderByHealth(
    Iterable<SourceBean> sites, {
    bool jarLast = false,
  }) {
    final rows = <({SourceBean site, int index, int jar, int failures, int latency})>[];
    var index = 0;
    for (final site in sites) {
      final key = healthKeyOf(site);
      rows.add((
        site: site,
        index: index++,
        jar: jarLast && site.isJarSpider ? 1 : 0,
        failures: breaker.failureCount(key),
        latency: _avgLatencyMs[key] ?? 5000,
      ));
    }
    rows.sort((a, b) {
      final byJar = a.jar.compareTo(b.jar);
      if (byJar != 0) return byJar;
      final byFailures = a.failures.compareTo(b.failures);
      if (byFailures != 0) return byFailures;
      final byLatency = a.latency.compareTo(b.latency);
      if (byLatency != 0) return byLatency;
      return a.index - b.index;
    });
    return [for (final row in rows) row.site];
  }

  static int _cooldownMinutes(Duration remaining) {
    final minutes = (remaining.inSeconds + 59) ~/ 60;
    return minutes < 1 ? 1 : minutes;
  }

  void _remember(String key, List<VodItem> items) {
    if (_cache.length >= _cacheMax && !_cache.containsKey(key)) {
      String? oldestKey;
      DateTime? oldestAt;
      for (final entry in _cache.entries) {
        if (oldestAt == null || entry.value.at.isBefore(oldestAt)) {
          oldestAt = entry.value.at;
          oldestKey = entry.key;
        }
      }
      if (oldestKey != null) _cache.remove(oldestKey);
    }
    _cache[key] = _SearchCacheEntry(DateTime.now(), items);
  }

  /// 记住一轮的最终合并结果（关键词级缓存）。
  void _rememberQuery(String key, SearchProgress progress) {
    if (_queryCache.length >= _queryCacheMax && !_queryCache.containsKey(key)) {
      String? oldestKey;
      DateTime? oldestAt;
      for (final entry in _queryCache.entries) {
        if (oldestAt == null || entry.value.at.isBefore(oldestAt)) {
          oldestAt = entry.value.at;
          oldestKey = entry.key;
        }
      }
      if (oldestKey != null) _queryCache.remove(oldestKey);
    }
    _queryCache[key] = _QueryCacheEntry(DateTime.now(), progress);
  }

  VodItem _copyItem(VodItem item, {String? pic, int? sameFromOtherSources}) =>
      VodItem(
        id: item.id,
        name: item.name,
        pic: pic ?? item.pic,
        remarks: item.remarks,
        year: item.year,
        area: item.area,
        type: item.type,
        sourceKey: item.sourceKey,
        tag: item.tag,
        sourceName: item.sourceName,
        sameFromOtherSources: sameFromOtherSources ?? item.sameFromOtherSources,
      );

  String _dedupeKey(VodItem item) =>
      searchDedupeKey(item.name, year: item.year);
}

class _SearchCacheEntry {
  const _SearchCacheEntry(this.at, this.items);

  final DateTime at;
  final List<VodItem> items;
}

class _QueryCacheEntry {
  const _QueryCacheEntry(this.at, this.progress);

  final DateTime at;
  final SearchProgress progress;
}
