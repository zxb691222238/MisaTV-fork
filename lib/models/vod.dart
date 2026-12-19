import '../core/utils/text_utils.dart';

class FilterOption {
  const FilterOption({this.tab = '', required this.n, required this.v});
  final String tab;
  final String n;
  final String v;
}

class FilterGroup {
  const FilterGroup({
    required this.key,
    required this.name,
    required this.values,
  });
  final String key;
  final String name;
  final List<FilterOption> values;
}

class SortClass {
  const SortClass({
    required this.id,
    required this.name,
    this.flag,
    this.filters = const [],
  });
  final String id;
  final String name;
  final String? flag;
  final List<FilterGroup> filters;
}

class VodItem {
  const VodItem({
    required this.id,
    required this.name,
    this.pic = '',
    this.remarks = '',
    this.year = '',
    this.area = '',
    this.type = '',
    this.sourceKey = '',
    this.tag = '',
    this.action = '',
    this.sourceName = '',
    this.sameFromOtherSources = 0,
  });

  final String id;
  final String name;
  final String pic;
  final String remarks;
  final String year;
  final String area;
  final String type;
  final String sourceKey;
  final String tag;

  /// TVBox 原生配置中心：条目带 `action` 时点击不进详情，而是调
  /// `spider.action(action)`，由蜘蛛返回 `web` 页面（见 [SpiderActionResult]）。
  final String action;
  final String sourceName;
  final int sameFromOtherSources;

  String get cleanPic => splitUrlHeadersClean(pic);
  Map<String, String> get picHeaders => splitUrlHeaders(pic);

  /// `vod_tag=1/folder`：分类文件夹（直播源的「网游 → 英雄联盟」）。
  /// 点击应进入它的分类列表，而不是打开详情页。
  bool get isFolder {
    final value = tag.trim().toLowerCase();
    return value == '1' || value == 'folder';
  }

  /// 带 `action` 的条目是操作项（登录 / 清除 / 打开配置页），不是影片。
  bool get isAction => action.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'pic': pic,
    'remarks': remarks,
    'year': year,
    'area': area,
    'type': type,
    'sourceKey': sourceKey,
    if (tag.isNotEmpty) 'tag': tag,
    if (action.isNotEmpty) 'action': action,
    if (sourceName.isNotEmpty) 'sourceName': sourceName,
    if (sameFromOtherSources > 0) 'sameFromOtherSources': sameFromOtherSources,
  };

  factory VodItem.fromJson(Map<String, dynamic> j) => VodItem(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    pic: (j['pic'] ?? '').toString(),
    remarks: (j['remarks'] ?? '').toString(),
    year: (j['year'] ?? '').toString(),
    area: (j['area'] ?? '').toString(),
    type: (j['type'] ?? '').toString(),
    sourceKey: (j['sourceKey'] ?? '').toString(),
    tag: (j['tag'] ?? '').toString(),
    action: (j['action'] ?? '').toString(),
    sourceName: (j['sourceName'] ?? '').toString(),
    sameFromOtherSources: (j['sameFromOtherSources'] as num?)?.toInt() ?? 0,
  );
}

class Episode {
  const Episode({required this.name, required this.url});
  final String name;
  final String url;

  Map<String, dynamic> toJson() => {'name': name, 'url': url};

  factory Episode.fromJson(Map<String, dynamic> json) => Episode(
    name: (json['name'] ?? '').toString(),
    url: (json['url'] ?? '').toString(),
  );
}

class VodDetail {
  const VodDetail({
    required this.id,
    required this.name,
    this.detailRequestId = '',
    this.pic = '',
    this.type = '',
    this.year = '',
    this.area = '',
    this.director = '',
    this.actor = '',
    this.des = '',
    this.remarks = '',
    this.flags = const [],
    this.episodes = const {},
    this.folders = const [],
    this.sourceKey = '',
  });

  final String id;

  /// ID supplied to the source when requesting detail.
  final String detailRequestId;
  String get detailLookupId => detailRequestId.isEmpty ? id : detailRequestId;
  final String name;
  final String pic;
  final String type;
  final String year;
  final String area;
  final String director;
  final String actor;
  final String des;
  final String remarks;
  final List<String> flags;
  final Map<String, List<Episode>> episodes;

  /// detailContent 返回的 `vod_tag=folder` 子目录；网盘型加固源常见。
  final List<VodItem> folders;
  final String sourceKey;

  VodDetail copyWith({
    String? id,
    String? detailRequestId,
    List<String>? flags,
    Map<String, List<Episode>>? episodes,
  }) => VodDetail(
    id: id ?? this.id,
    detailRequestId: detailRequestId ?? this.detailRequestId,
    name: name,
    pic: pic,
    type: type,
    year: year,
    area: area,
    director: director,
    actor: actor,
    des: des,
    remarks: remarks,
    flags: flags ?? this.flags,
    episodes: episodes ?? this.episodes,
    folders: folders,
    sourceKey: sourceKey,
  );

  List<Episode> episodeList(String flag) {
    if (episodes.containsKey(flag)) return episodes[flag]!;
    if (episodes.isNotEmpty) return episodes.values.first;
    return const [];
  }

  String get cleanPic => splitUrlHeadersClean(pic);
  Map<String, String> get picHeaders => splitUrlHeaders(pic);

  Map<String, dynamic> toJson() => {
    'id': id,
    if (detailRequestId.isNotEmpty) 'detailRequestId': detailRequestId,
    'name': name,
    'pic': pic,
    'type': type,
    'year': year,
    'area': area,
    'director': director,
    'actor': actor,
    'des': des,
    'remarks': remarks,
    'flags': flags,
    'episodes': {
      for (final entry in episodes.entries)
        entry.key: entry.value.map((e) => e.toJson()).toList(),
    },
    'folders': folders.map((e) => e.toJson()).toList(),
    'sourceKey': sourceKey,
  };

  factory VodDetail.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    final episodes = <String, List<Episode>>{};
    if (rawEpisodes is Map) {
      for (final entry in rawEpisodes.entries) {
        final list = entry.value;
        if (list is! List) continue;
        episodes[entry.key.toString()] = [
          for (final item in list)
            if (item is Map) Episode.fromJson(Map<String, dynamic>.from(item)),
        ];
      }
    }
    return VodDetail(
      id: (json['id'] ?? '').toString(),
      detailRequestId: (json['detailRequestId'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      pic: (json['pic'] ?? '').toString(),
      type: (json['type'] ?? '').toString(),
      year: (json['year'] ?? '').toString(),
      area: (json['area'] ?? '').toString(),
      director: (json['director'] ?? '').toString(),
      actor: (json['actor'] ?? '').toString(),
      des: (json['des'] ?? '').toString(),
      remarks: (json['remarks'] ?? '').toString(),
      flags: [
        for (final item
            in (json['flags'] is List ? json['flags'] as List : const []))
          item.toString(),
      ],
      episodes: episodes,
      folders: [
        for (final item
            in (json['folders'] is List ? json['folders'] as List : const []))
          if (item is Map) VodItem.fromJson(Map<String, dynamic>.from(item)),
      ],
      sourceKey: (json['sourceKey'] ?? '').toString(),
    );
  }
}

/// 最终播放地址是否可以直接交给播放器。
///
/// 与 winbox 的最终校验一致：空地址、源内选集参数（`parse_api=…&url=…`）、
/// 普通相对路径、错误占位视频都不能当成可播直链；HTTP(S) 等协议地址和
/// Windows 本地绝对路径（`D:\…` / `file://`）放行。
bool isPlayableMediaUrl(String raw) {
  final url = raw.trim();
  if (url.isEmpty) return false;
  if (url.toLowerCase().contains('error.mp4')) return false;
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(url)) return true;
  if (url.toLowerCase().startsWith('file://')) return true;
  return RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://').hasMatch(url);
}

/// 是否是「视频网站的网页播放页」而不是媒体直链。
///
/// 蜘蛛（尤其 py / 特供源）经常把 `v.qq.com/x/cover/...html` 这类网页当成
/// `parse=0` 的直链返回；直接交给播放器只会得到 `invalid or unsupported media`。
/// 命中后调用方应改走解析器 / 网页嗅探（`parse=1`）。
bool isLikelyVideoPage(String raw) {
  final url = splitUrlHeadersClean(raw).trim();
  if (url.isEmpty) return false;
  final lower = url.toLowerCase();
  if (!RegExp(r'^https?://').hasMatch(lower)) return false;
  // 带媒体扩展名的仍然是直链（含 query 的 CDN 地址）。
  if (RegExp(r'\.(m3u8|mp4|flv|ts|mkv|webm|mov|avi|mp3|m4a|m4v|mpd)($|\?)')
      .hasMatch(lower)) {
    return false;
  }
  const hosts = <String>[
    'v.qq.com',
    'iqiyi.com',
    'qiyi.com',
    'youku.com',
    'mgtv.com',
    'bilibili.com',
    'sohu.com',
    'le.com',
    'pptv.com',
    '1905.com',
    'wasu.cn',
    'ixigua.com',
    'douyin.com',
    'acfun.cn',
    'tudou.com',
    'ruyi.tv',
    'migu.cn',
  ];
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  for (final h in hosts) {
    if (host == h || host.endsWith('.$h')) return true;
  }
  return false;
}

class PlayResult {
  const PlayResult({
    required this.url,
    this.parse = 0,
    this.playUrl = '',
    this.flag = '',
    this.headers = const {},
    this.message = '',
    this.externalLink = '',
    this.guest = false,
  });

  final String url;
  final int parse;
  final String playUrl;
  final String flag;
  final Map<String, String> headers;
  final String message;
  final String externalLink;

  /// 直链来自网盘「免登录（游客态）」取链。
  ///
  /// 游客直链**不能带账号 Cookie**（夸克连 Referer 都不能带），所以中继必须
  /// 跳过 provider 的 Cookie 注入与播放期 Cookie 会话，否则 CDN 直接 403。
  final bool guest;

  bool get playable => externalLink.isEmpty && isPlayableMediaUrl(url);

  Map<String, dynamic> toJson() => {
    'url': url,
    'parse': parse,
    'playUrl': playUrl,
    'flag': flag,
    'headers': headers,
    'message': message,
    'externalLink': externalLink,
    'guest': guest,
  };

  factory PlayResult.fromJson(Map<String, dynamic> json) => PlayResult(
    url: (json['url'] ?? '').toString(),
    parse: (json['parse'] as num?)?.toInt() ?? 0,
    playUrl: (json['playUrl'] ?? '').toString(),
    flag: (json['flag'] ?? '').toString(),
    headers: {
      for (final entry
          in (json['headers'] is Map ? json['headers'] as Map : const {})
              .entries)
        entry.key.toString(): entry.value.toString(),
    },
    message: (json['message'] ?? '').toString(),
    externalLink: (json['externalLink'] ?? '').toString(),
    guest: json['guest'] == true,
  );
}

class CmsResult {
  const CmsResult({
    this.classes = const [],
    this.items = const [],
    this.page = 0,
    this.pagecount = 0,
    this.total = 0,
    this.homeFallback = false,
  });

  final List<SortClass> classes;
  final List<VodItem> items;
  final int page;
  final int pagecount;
  final int total;
  final bool homeFallback;
}

class SourceException implements Exception {
  SourceException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SearchPerSource {
  const SearchPerSource({
    required this.key,
    required this.name,
    required this.status,
    this.count = 0,
    this.error = '',
    this.ms = 0,
  });
  final String key;
  final String name;
  final String status; // ok / empty / error
  final int count;
  final String error;
  final int ms;
}

class SearchProgress {
  const SearchProgress({
    required this.items,
    required this.perSource,
    required this.done,
    required this.total,
    this.finished = false,
    this.sourceItems = const {},
    this.allItems,
    this.filterSummary = '',
    this.timedOut = false,
    this.autoExclusions = const {},
    this.generation = 0,
  });

  /// 跨源同名去重后的合并结果，保留每个片名的一条代表资源。
  final List<VodItem> items;
  final List<SearchPerSource> perSource;
  final int done;
  final int total;
  final bool finished;

  /// 是否因为整轮时间预算到期而提前收口（部分源未返回，已返回结果保留）。
  final bool timedOut;

  /// 每个源自己的原始结果（未做跨源去重），供「只看某个源」切换。
  final Map<String, List<VodItem>> sourceItems;

  /// 各源原始结果的汇总（不去重），供搜索页「全部」展示。
  ///
  /// [items] 仍保留跨源同名去重后的合并结果，供需要单条代表资源的逻辑使用。
  final List<VodItem>? allItems;

  /// 搜索页实际应展示的全部结果；旧快照没有 [allItems] 时回退到 [items]。
  List<VodItem> get aggregatedItems => allItems ?? items;

  /// 结构化搜索语法的生效摘要（如 `2024 · 电影`）；空串表示没有过滤条件。
  final String filterSummary;

  /// 搜索中途即判定的硬冲突项（key = `sourceKey|id` → 原因），仍保留在
  /// 普通结果中展示，但明确不参与自动换源。
  final Map<String, String> autoExclusions;

  /// 产生本轮结果的搜索代际号：调用方只能取消自己这一轮，不能误取消
  /// 用户随后新开的搜索。
  final int generation;
}
