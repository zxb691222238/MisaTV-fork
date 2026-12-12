// JAR 源首页内容缓存（stale-while-revalidate）的纯逻辑部分。
//
// 为什么需要：JAR / DEX 蜘蛛源每次启动都要重新起 JVM、加载 jar、`init()` 解挑战，
// 首页首屏要等十几秒到几分钟。缓存让首页「打开立刻有内容」，后台照常请求，
// 成功后整页替换并写盘。
//
// 这里只放不依赖 dart:io 的部分（key / 编解码 / 过期判定 / 清理选择），便于单测；
// 真正的落盘在 home_cache_store_io.dart（Web 版为空实现）。

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import '../models/site_config.dart';
import '../models/vod.dart';

export 'home_cache_store_io.dart'
    if (dart.library.js_interop) 'home_cache_store_web.dart';

/// 缓存文件格式版本；结构变了就整体作废，避免读到旧结构。
const int kHomeCacheVersion = 1;

/// 缓存最多展示多久。超过这个时间的缓存不再渲染，直接走网络。
const Duration kHomeCacheTtl = Duration(days: 14);

/// 最多保留多少个源的缓存文件（按最后修改时间，新的留下）。
const int kHomeCacheMaxEntries = 24;

/// 单个源最多缓存多少条首页条目，防止异常大的源把磁盘撑爆。
const int kHomeCacheMaxItems = 200;

/// 单个缓存文件的大小上限（按字符数近似估算），超过就放弃写入。
const int kHomeCacheMaxBytes = 4 << 20;

/// 超过这个时间没再写过的缓存文件直接删掉。
const Duration kHomeCacheMaxAge = Duration(days: 30);

/// 允许的「未来时间戳」偏差：系统时钟回拨后，缓存的 savedAt 可能比现在还晚。
const Duration kHomeCacheClockSkew = Duration(days: 1);

/// 一份读回来的缓存。
class HomeCacheEntry {
  const HomeCacheEntry({required this.result, required this.savedAtMs});

  final CmsResult result;
  final int savedAtMs;
}

/// 缓存文件名（不含扩展名）。
///
/// 把订阅 id、站点 key、api、jar 都算进去：换订阅 / 换 jar / 换 api 后 key 自然
/// 变化，不会读到上一份配置的脏数据。
String homeCacheKey({required String profileId, required SourceBean site}) {
  final raw = '$profileId\u0001${site.key}\u0001${site.api}\u0001${site.jar}';
  return crypto.md5.convert(utf8.encode(raw)).toString();
}

/// 序列化成缓存文本。存的是**未过滤**的原始结果，内容过滤在读取后按当前规则做。
String encodeHomeCache(CmsResult result, {required int savedAtMs}) {
  final items = result.items.length > kHomeCacheMaxItems
      ? result.items.sublist(0, kHomeCacheMaxItems)
      : result.items;
  return jsonEncode({
    'v': kHomeCacheVersion,
    'savedAt': savedAtMs,
    'classes': [for (final cls in result.classes) _classToJson(cls)],
    'items': [for (final item in items) item.toJson()],
    'page': result.page,
    'pagecount': result.pagecount,
    'total': result.total,
    'homeFallback': result.homeFallback,
  });
}

/// 解析缓存文本；坏数据 / 版本不符 / 缺时间戳 / 超期一律返回 null，绝不抛异常。
HomeCacheEntry? decodeHomeCache(String text, {required int nowMs}) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map) return null;
    if (_intOf(decoded['v']) != kHomeCacheVersion) return null;
    final savedAtRaw = decoded['savedAt'];
    if (savedAtRaw is! num) return null;
    final savedAt = savedAtRaw.toInt();
    if (savedAt <= 0) return null;
    // 时钟回拨会让缓存「来自未来」，那样永远不会过期，直接作废。
    if (savedAt - nowMs > kHomeCacheClockSkew.inMilliseconds) return null;
    if (nowMs - savedAt > kHomeCacheTtl.inMilliseconds) return null;

    final items = <VodItem>[];
    final rawItems = decoded['items'];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final item = VodItem.fromJson(Map<String, dynamic>.from(raw));
        if (item.id.trim().isEmpty && item.name.trim().isEmpty) continue;
        items.add(item);
      }
    }

    final classes = <SortClass>[];
    final rawClasses = decoded['classes'];
    if (rawClasses is List) {
      for (final raw in rawClasses) {
        final cls = _classFromJson(raw);
        if (cls != null) classes.add(cls);
      }
    }

    return HomeCacheEntry(
      result: CmsResult(
        classes: classes,
        items: items,
        page: _intOf(decoded['page']),
        pagecount: _intOf(decoded['pagecount']),
        total: _intOf(decoded['total']),
        homeFallback: decoded['homeFallback'] == true,
      ),
      savedAtMs: savedAt,
    );
  } catch (_) {
    return null;
  }
}

/// 选出该删掉的缓存文件路径（纯函数，便于单测）。
///
/// 规则：超龄的一律删；剩下的按最后修改时间从新到旧排，只保留前 [keep] 个。
List<String> selectHomeCachePruneTargets(
  List<({String path, int modifiedMs})> files, {
  required int nowMs,
  int keep = kHomeCacheMaxEntries,
  Duration maxAge = kHomeCacheMaxAge,
}) {
  final targets = <String>[];
  final fresh = <({String path, int modifiedMs})>[];
  for (final file in files) {
    if (nowMs - file.modifiedMs > maxAge.inMilliseconds) {
      targets.add(file.path);
    } else {
      fresh.add(file);
    }
  }
  fresh.sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
  for (final file in fresh.skip(keep)) {
    targets.add(file.path);
  }
  return targets;
}

/// 数字字段容错：类型不对时按 0 处理，不抛异常。
int _intOf(Object? raw) => raw is num ? raw.toInt() : 0;

Map<String, dynamic> _classToJson(SortClass cls) => {
  'id': cls.id,
  'name': cls.name,
  if (cls.flag != null) 'flag': cls.flag,
  if (cls.filters.isNotEmpty)
    'filters': [
      for (final group in cls.filters)
        {
          'key': group.key,
          'name': group.name,
          'values': [
            for (final option in group.values)
              {'tab': option.tab, 'n': option.n, 'v': option.v},
          ],
        },
    ],
};

SortClass? _classFromJson(Object? raw) {
  if (raw is! Map) return null;
  final id = (raw['id'] ?? '').toString();
  final name = (raw['name'] ?? '').toString();
  if (id.trim().isEmpty && name.trim().isEmpty) return null;
  final filters = <FilterGroup>[];
  final rawFilters = raw['filters'];
  if (rawFilters is List) {
    for (final rawGroup in rawFilters.take(20)) {
      if (rawGroup is! Map) continue;
      final values = <FilterOption>[];
      final rawValues = rawGroup['values'];
      if (rawValues is List) {
        for (final rawOption in rawValues) {
          if (rawOption is! Map) continue;
          values.add(
            FilterOption(
              tab: (rawOption['tab'] ?? '').toString(),
              n: (rawOption['n'] ?? '').toString(),
              v: (rawOption['v'] ?? '').toString(),
            ),
          );
        }
      }
      filters.add(
        FilterGroup(
          key: (rawGroup['key'] ?? '').toString(),
          name: (rawGroup['name'] ?? '').toString(),
          values: values,
        ),
      );
    }
  }
  final flag = raw['flag'];
  return SortClass(
    id: id,
    name: name,
    flag: flag?.toString(),
    filters: filters,
  );
}
