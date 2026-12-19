import 'dart:convert';

import '../../models/media_server.dart';
import '../../core/errors/app_error.dart';
import '../../core/net/app_http.dart';
import '../local_store.dart';
import '../timeline_preview/media_server_timeline.dart';
import '../timeline_preview/timeline_preview_contract.dart';
import 'media_server_sync.dart';

/// Emby / Jellyfin 操作失败（消息直接上屏）。
class MediaServerException implements Exception {
  MediaServerException(this.message);
  final String message;
  @override
  String toString() => message;
}

class MediaServerInfo {
  const MediaServerInfo({this.name = '', this.version = '', this.id = ''});
  final String name;
  final String version;
  final String id;
}

class MediaServerUserInfo {
  const MediaServerUserInfo({required this.id, this.name = ''});

  final String id;
  final String name;

  static MediaServerUserInfo? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final id = (map['Id'] ?? map['id'] ?? '').toString();
    if (id.isEmpty) return null;
    return MediaServerUserInfo(
      id: id,
      name: (map['Name'] ?? map['name'] ?? '').toString(),
    );
  }
}

/// 服务器侧保存的进度（只读快照）。
class MediaServerRemoteProgress {
  const MediaServerRemoteProgress({
    required this.itemId,
    this.positionMs = 0,
    this.durationMs = 0,
    this.played = false,
    this.updatedAtMs = 0,
  });

  final String itemId;
  final int positionMs;
  final int durationMs;
  final bool played;
  final int updatedAtMs;

  static MediaServerRemoteProgress fromItem(
    Map<String, dynamic> item, {
    required String itemId,
  }) {
    final rawUserData = item['UserData'];
    final userData = rawUserData is Map
        ? Map<String, dynamic>.from(rawUserData)
        : const <String, dynamic>{};
    final ticks = (item['RunTimeTicks'] as num?)?.toInt() ?? 0;
    final positionTicks =
        (userData['PlaybackPositionTicks'] as num?)?.toInt() ?? 0;
    var updatedAtMs = 0;
    final rawDate =
        (userData['LastPlayedDate'] ?? item['DateLastMediaAdded'] ?? '')
            .toString();
    if (rawDate.isNotEmpty) {
      updatedAtMs = DateTime.tryParse(rawDate)?.millisecondsSinceEpoch ?? 0;
    }
    return MediaServerRemoteProgress(
      itemId: itemId,
      positionMs: positionTicks <= 0 ? 0 : positionTicks ~/ 10000,
      durationMs: ticks <= 0 ? 0 : ticks ~/ 10000,
      played: userData['Played'] == true,
      updatedAtMs: updatedAtMs,
    );
  }
}

/// Emby / Jellyfin 服务器管理 + 浏览 / 搜索 / 播放地址。
///
/// 两者 API 同源：用 `X-Emby-Token` 认证，`/Items` 列条目，
/// `/Videos/{id}/stream?static=true` 直接取原始文件（原画直通，不经转码）。
class MediaServerService {
  MediaServerService(this._store, this._http);

  final LocalStore _store;
  final AppHttp _http;
  List<MediaServer> _servers = const [];

  List<MediaServer> get servers => List.unmodifiable(_servers);
  bool get hasServers => _servers.isNotEmpty;

  void load() {
    _servers = _store.loadMediaServers();
  }

  MediaServer? byId(String id) {
    for (final server in _servers) {
      if (server.id == id) return server;
    }
    return null;
  }

  Future<MediaServer> save(MediaServer server) async {
    final base = _normalizeBase(server.baseUrl);
    if (base.isEmpty) throw MediaServerException('请填写服务器地址');
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(base)) {
      throw MediaServerException('服务器地址需以 http:// 或 https:// 开头');
    }
    var name = server.name.trim();
    if (name.isEmpty) {
      try {
        name = Uri.parse(base).host;
      } catch (_) {
        name = server.kind.label;
      }
    }
    final saved = MediaServer(
      id: server.id.trim().isEmpty
          ? 'media-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
          : server.id.trim(),
      kind: server.kind,
      name: name,
      baseUrl: base,
      apiKey: server.apiKey.trim(),
      userId: server.userId.trim(),
      userName: server.userName.trim(),
    );
    _servers = [
      for (final item in _servers)
        if (item.id != saved.id) item,
      saved,
    ];
    await _store.saveMediaServers(_servers);
    return saved;
  }

  Future<void> remove(String id) async {
    _servers = _servers.where((s) => s.id != id).toList();
    await _store.saveMediaServers(_servers);
  }

  /// 连通性测试（`/System/Info`）。
  Future<MediaServerInfo> test(MediaServer server) async {
    final data = await _get(server, '/System/Info');
    return MediaServerInfo(
      name: (data['ServerName'] ?? data['Name'] ?? '').toString(),
      version: (data['Version'] ?? '').toString(),
      id: (data['Id'] ?? '').toString(),
    );
  }

  /// 媒体库列表。
  Future<List<MediaLibrary>> libraries(MediaServer server) async {
    final userId = server.userId.trim();
    if (userId.isNotEmpty) {
      final data = await _get(server, '/Users/$userId/Views');
      return _itemsOf(data).map(MediaLibrary.fromJson).toList();
    }
    try {
      final data = await _get(server, '/Library/MediaFolders');
      final list = _itemsOf(data).map(MediaLibrary.fromJson).toList();
      if (list.isNotEmpty) return list;
    } catch (_) {
      // API Key 没有管理权限时回落到通用 Items 查询。
    }
    final data = await _get(
      server,
      '/Items',
      query: const {
        'Recursive': 'true',
        'IncludeItemTypes': 'CollectionFolder',
        'Fields': 'CollectionType',
      },
    );
    return _itemsOf(data).map(MediaLibrary.fromJson).toList();
  }

  /// 列出条目。[parentId] 为空 = 根。
  Future<List<MediaItem>> items(
    MediaServer server, {
    String parentId = '',
    String search = '',
    String includeTypes = 'Movie,Series,Video,BoxSet',
    String sortBy = 'SortName',
    int limit = 200,
  }) async {
    final userId = server.userId.trim();
    final path = userId.isEmpty ? '/Items' : '/Users/$userId/Items';
    final query = <String, String>{
      'Recursive': 'true',
      'IncludeItemTypes': includeTypes,
      'Fields': 'Overview,ProductionYear,PrimaryImageAspectRatio,ImageTags',
      'SortBy': sortBy,
      'SortOrder': 'Ascending',
      'Limit': '$limit',
      'ImageTypeLimit': '1',
      'EnableImageTypes': 'Primary',
      if (parentId.trim().isNotEmpty) 'ParentId': parentId.trim(),
      if (search.trim().isNotEmpty) 'SearchTerm': search.trim(),
    };
    final data = await _get(server, path, query: query);
    return _itemsOf(data).map(MediaItem.fromJson).toList();
  }

  /// 剧集的单集列表（按季 / 集号排序）。
  Future<List<MediaItem>> episodes(MediaServer server, String seriesId) async {
    final userId = server.userId.trim();
    final path = userId.isEmpty ? '/Items' : '/Users/$userId/Items';
    final data = await _get(
      server,
      path,
      query: {
        'ParentId': seriesId,
        'Recursive': 'true',
        'IncludeItemTypes': 'Episode',
        'Fields': 'Overview,ProductionYear,ImageTags',
        'SortBy': 'ParentIndexNumber,IndexNumber',
        'SortOrder': 'Ascending',
        'Limit': '500',
        'ImageTypeLimit': '1',
        'EnableImageTypes': 'Primary',
      },
    );
    return _itemsOf(data).map(MediaItem.fromJson).toList();
  }

  /// 当前 API 凭据对应的服务器用户（Jellyfin/Emby `/Users/Me`）。
  Future<MediaServerUserInfo?> currentUser(MediaServer server) async {
    try {
      final data = await _get(server, '/Users/Me');
      return MediaServerUserInfo.tryFromJson(data);
    } catch (_) {
      final id = server.userId.trim();
      if (id.isEmpty) return null;
      return MediaServerUserInfo(id: id, name: server.userName);
    }
  }

  /// 读取单个条目的远端进度（UserData）。
  Future<MediaServerRemoteProgress?> itemProgress(
    MediaServer server,
    String itemId, {
    String userId = '',
  }) async {
    if (itemId.trim().isEmpty) return null;
    final uid = userId.trim().isEmpty ? server.userId.trim() : userId.trim();
    final path = uid.isEmpty
        ? '/Items/${Uri.encodeComponent(itemId)}'
        : '/Users/${Uri.encodeComponent(uid)}/Items/${Uri.encodeComponent(itemId)}';
    final data = await _get(server, path, query: const {'Fields': 'UserData'});
    return MediaServerRemoteProgress.fromItem(data, itemId: itemId);
  }

  /// 能力探测：进度/已看依赖用户身份；章节、进度预览与片头依赖条目数据。
  Future<MediaServerCapabilities> probeCapabilities(
    MediaServer server, {
    String itemId = '',
  }) async {
    final supported = <MediaServerCapability>{};
    final user = await currentUser(server);
    if (user != null) {
      supported.add(MediaServerCapability.nativeProgress);
      supported.add(MediaServerCapability.nativeWatched);
    }
    if (itemId.trim().isNotEmpty) {
      try {
        final data = await _get(
          server,
          '/Items/${Uri.encodeComponent(itemId)}',
          query: const {'Fields': 'Chapters,Trickplay'},
        );
        final chapters = data['Chapters'];
        if (chapters is List && chapters.isNotEmpty) {
          supported.add(MediaServerCapability.chapters);
        }
        final trickplay = data['Trickplay'];
        if (trickplay is Map && trickplay.isNotEmpty) {
          supported.add(MediaServerCapability.trickplay);
        }
      } catch (_) {
        // 条目不可读时保持能力缺失，不阻塞浏览与播放。
      }
      try {
        await _get(
          server,
          '/Items/${Uri.encodeComponent(itemId)}/IntroSegments',
        );
        supported.add(MediaServerCapability.introSegments);
      } catch (_) {
        // 404/501 表示服务器不支持片头片段。
      }
    }
    return MediaServerCapabilities(supported);
  }

  /// 把本地观看进度写回服务器；调用方必须已确认绑定、开关与成员。
  Future<bool> pushProgress(
    MediaServer server,
    String userId,
    MediaServerPlaybackReport report,
  ) async {
    final uid = userId.trim().isEmpty ? server.userId.trim() : userId.trim();
    if (uid.isEmpty || report.itemId.trim().isEmpty) return false;
    final item = Uri.encodeComponent(report.itemId);
    if (report.played) {
      await _post(
        server,
        '/Users/${Uri.encodeComponent(uid)}/PlayedItems/$item',
      );
      return true;
    }
    final decoded = jsonDecode(encodeMediaServerProgressBody(report));
    final body = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
    body['IsPaused'] = true;
    body['CanSeek'] = true;
    body['PlayMethod'] = 'DirectPlay';
    await _post(server, '/Sessions/Playing/Progress', body: body);
    return true;
  }

  Future<void> _post(
    MediaServer server,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final base = _normalizeBase(server.baseUrl);
    if (base.isEmpty) throw MediaServerException('服务器地址为空');
    final uri = Uri.parse('$base$path');
    final headers = <String, String>{
      'Accept': 'application/json',
      if (server.apiKey.isNotEmpty) 'X-Emby-Token': server.apiKey,
    };
    try {
      final res = await _http.postJson(
        uri.toString(),
        body: body ?? const {},
        headers: headers,
        timeout: const Duration(seconds: 12),
      );
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw MediaServerException('认证失败：请检查 API Key（HTTP ${res.statusCode}）');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MediaServerException('服务器返回 HTTP ${res.statusCode}');
      }
    } on MediaServerException {
      rethrow;
    } catch (e) {
      throw MediaServerException(describeAppError(e).message);
    }
  }

  /// 时间轴图片请求的统一上限；宿主取章节图或 Trickplay 拼图时应复用。
  static const Duration timelineImageTimeout = Duration(seconds: 8);
  static const int maxTimelineImageBytes = 4 * 1024 * 1024;

  /// 读取章节、Trickplay 索引、片头片尾与媒体分段。
  ///
  /// 章节属于条目主数据；Trickplay/IntroSegments/MediaSegments 是可选端点，
  /// 401/404/501 或数据损坏都只降级，不影响时间、拖动与播放。
  /// [cancel] 用于切集时丢弃旧条目的迟到结果；取消后只返回已取到的章节主数据。
  Future<MediaServerTimelineData> fetchTimeline(
    MediaServer server,
    String itemId, {
    TimelineCancelToken? cancel,
  }) async {
    if (itemId.trim().isEmpty) {
      return const MediaServerTimelineData(itemId: '', durationMs: 0);
    }
    if (cancel?.cancelled ?? false) {
      return MediaServerTimelineData(itemId: itemId, durationMs: 0);
    }
    final encoded = Uri.encodeComponent(itemId);
    Map<String, dynamic> item;
    try {
      item = await _get(
        server,
        '/Items/$encoded',
        query: const {'Fields': 'Chapters,Trickplay,RunTimeTicks'},
      );
    } catch (error) {
      return MediaServerTimelineData(
        itemId: itemId,
        durationMs: 0,
        issues: ['条目不可读：${describeAppError(error).message}'],
      );
    }
    if (cancel?.cancelled ?? false) {
      return MediaServerTimelineData.parse(itemId: itemId, itemJson: item);
    }
    Future<Map<String, dynamic>?> optional(String path) async {
      if (cancel?.cancelled ?? false) return null;
      try {
        return await _get(server, path);
      } catch (_) {
        return null;
      }
    }

    // 三个可选端点并行取，慢端点不再把章节主数据一起拖住。
    final fetched = await Future.wait([
      optional('/Items/$encoded/Trickplay'),
      optional('/Items/$encoded/IntroSegments'),
      optional('/Items/$encoded/MediaSegments'),
    ]);
    if (cancel?.cancelled ?? false) {
      return MediaServerTimelineData.parse(itemId: itemId, itemJson: item);
    }
    return MediaServerTimelineData.parse(
      itemId: itemId,
      itemJson: item,
      trickplayJson: fetched[0],
      introJson: fetched[1],
      segmentsJson: fetched[2],
    );
  }

  /// 媒体服务器图片只走请求头认证，不把 API Key 拼进地址（避免日志/上报泄露）。
  Map<String, String> imageHeaders(MediaServer server) => {
    'Accept': 'image/*',
    if (server.apiKey.isNotEmpty) 'X-Emby-Token': server.apiKey,
  };

  /// 条目海报地址；没有主图返回空串。凭据由 [imageHeaders] 提供。
  String imageUrl(MediaServer server, MediaItem item, {int width = 360}) {
    if (item.imageTag.isEmpty || item.id.isEmpty) return '';
    final base = _normalizeBase(server.baseUrl);
    final query = Uri(
      queryParameters: {'maxWidth': '$width', 'tag': item.imageTag},
    ).query;
    return '$base/Items/${Uri.encodeComponent(item.id)}/Images/Primary?$query';
  }

  /// 章节缩略图地址；[index] 是章节在条目中的序号，凭据由请求头提供。
  String chapterImageUrl(
    MediaServer server,
    String itemId,
    int index, {
    int width = 320,
  }) {
    if (itemId.trim().isEmpty || index < 0) return '';
    final base = _normalizeBase(server.baseUrl);
    final query = Uri(queryParameters: {'maxWidth': '$width'}).query;
    return '$base/Items/${Uri.encodeComponent(itemId)}'
        '/Images/Chapter/$index?$query';
  }

  /// Trickplay 拼图地址；[index] 从 0 开始，凭据由请求头提供。
  String trickplaySheetUrl(
    MediaServer server,
    String itemId, {
    required int width,
    required int index,
  }) {
    if (itemId.trim().isEmpty || width <= 0 || index < 0) return '';
    final base = _normalizeBase(server.baseUrl);
    return '$base/Items/${Uri.encodeComponent(itemId)}/Trickplay/$width/$index.jpg';
  }

  /// 原画直通地址（`static=true` 让服务器不转码）。
  String streamUrl(MediaServer server, MediaItem item) {
    final base = _normalizeBase(server.baseUrl);
    final query = Uri(
      queryParameters: {
        'static': 'true',
        'mediaSourceId': item.id,
        if (server.apiKey.isNotEmpty) 'api_key': server.apiKey,
      },
    ).query;
    return '$base/Videos/${Uri.encodeComponent(item.id)}/stream?$query';
  }

  Future<Map<String, dynamic>> _get(
    MediaServer server,
    String path, {
    Map<String, String>? query,
  }) async {
    final base = _normalizeBase(server.baseUrl);
    if (base.isEmpty) throw MediaServerException('服务器地址为空');
    final uri = Uri.parse(
      '$base$path',
    ).replace(queryParameters: query == null || query.isEmpty ? null : query);
    final headers = <String, String>{
      'Accept': 'application/json',
      if (server.apiKey.isNotEmpty) 'X-Emby-Token': server.apiKey,
    };
    try {
      final res = await _http.getText(
        uri.toString(),
        headers: headers,
        timeout: const Duration(seconds: 12),
      );
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw MediaServerException('认证失败：请检查 API Key（HTTP ${res.statusCode}）');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MediaServerException('服务器返回 HTTP ${res.statusCode}');
      }
      final decoded = _decodeJson(res.body);
      if (decoded == null) throw MediaServerException('服务器返回的不是合法 JSON');
      return decoded;
    } on MediaServerException {
      rethrow;
    } catch (e) {
      throw MediaServerException(describeAppError(e).message);
    }
  }

  static Map<String, dynamic>? _decodeJson(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // 非 JSON 应答（错误页 / 反向代理 HTML）统一按格式错误处理。
    }
    return null;
  }

  static List<Map<String, dynamic>> _itemsOf(Map<String, dynamic> data) {
    final raw = data['Items'] ?? data['items'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static String _normalizeBase(String raw) =>
      raw.trim().replaceAll(RegExp(r'/+$'), '');
}
