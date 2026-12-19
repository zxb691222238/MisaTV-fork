import 'dart:convert';
import 'dart:ui' show Size;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/platform/credential_vault.dart';
import '../core/platform/portable_app_data.dart';
import '../models/dav.dart';
import '../models/drive_account.dart';
import '../models/media_server.dart';
import '../models/live.dart';
import '../models/site_config.dart';
import '../models/sync_settings.dart';
import '../models/user_data.dart';
import '../models/video_download_record.dart';
import '../models/viewer_identity.dart';
import '../models/xunlei_account.dart';
import 'player/skip_segments.dart';
import 'sync/history_sync.dart';

class LocalStore {
  LocalStore(this._prefs);
  final SharedPreferences _prefs;

  static const kProfiles = 'kniephos.profiles';
  static const kProfileHistory = 'kniephos.profileHistory';
  static const kKazumiRules = 'kniephos.kazumiRules';
  static const kActiveProfile = 'kniephos.activeProfile';
  static const kActiveSite = 'kniephos.activeSite';
  static const kActiveLive = 'kniephos.activeLive';
  static const kActiveLiveProfile = 'kniephos.activeLiveProfile';
  static const kThemeMode = 'kniephos.themeMode';
  static const kAccentIndex = 'kniephos.accentIndex';
  static const kNavBarSize = 'kniephos.navBarSize';
  static const kFontScale = 'kniephos.fontScale';
  static const kTextColorPreset = 'kniephos.textColorPreset';
  static const kNavBarAutoHide = 'kniephos.navBarAutoHide';
  static const kHomeColumns = 'kniephos.homeColumns';
  static const kHomeBrowseMode = 'kniephos.homeBrowseMode';
  static const kLiveLayoutMode = 'kniephos.liveLayoutMode';
  static const kLiveFavorites = 'kniephos.liveFavorites';
  static const kShowMovieQuotes = 'kniephos.showMovieQuotes';

  /// 「允许其他设备推送到本机」的持久化开关。
  ///
  /// 默认关闭（与功能页文案、DEVELOPMENT 一致）：新装应用不会占用
  /// UDP 9981 / TCP 9979；用户显式开启后长期生效，下次启动自动恢复监听。
  static const kFlowReceiveEnabled = 'kniephos.flowReceiveEnabled';
  static const kFavorites = 'kniephos.favorites';
  static const kHistory = 'kniephos.history';

  /// 历史墓碑（删除 / 清空留下的版本号）。没有它，多窗口或导入旧备份会把
  /// 已删除的条目复活（见 services/sync/history_sync.dart）。
  static const kHistoryTombstones = 'kniephos.historyTombstones';

  /// 源搜索耗时档案（已移除，保留键名清理旧数据用）。
  static const kSourceSpeed = 'kniephos.sourceSpeed';

  /// 源健康度（连续失败 / 冷却截止 / 最后错误），跨启动保留。
  static const kSourceHealth = 'kniephos.sourceHealth';
  static const kSearchHistory = 'kniephos.searchHistory';
  static const kPlayerSettings = 'kniephos.playerSettings';

  /// 播放器「下载视频」的任务记录（含下载请求头，写入时走凭据加密）。
  static const kVideoDownloads = 'kniephos.videoDownloads';
  static const kDriveAccounts = 'kniephos.driveAccounts';
  static const kXunleiAccount = 'kniephos.xunleiAccount';
  static const kLocalLives = 'kniephos.localLives';
  static const kAssrtToken = 'kniephos.assrtToken';
  static const kCustomSubtitleApis = 'kniephos.customSubtitleApis';
  static const kLiveUaPolicy = 'kniephos.liveUaPolicy';
  static const kDanmakuSettings = 'kniephos.danmakuSettings';
  static const kContentFilter = 'kniephos.contentFilter';
  static const kMovieQuotes = 'kniephos.movieQuotes';
  static const kEulaAccepted = 'kniephos.eulaAccepted';
  static const kSkipSegments = 'kniephos.skipSegments';

  /// 上次给某个「资源|集」用过哪条在线字幕（记 providerId / id / 包内文件名）。
  ///
  /// 目的：同一部片子第二次播放时自动载入上次选的那条字幕，不用再搜一遍。
  static const kSubtitleChoice = 'kniephos.subtitleChoice';
  static const kAssociations = 'kniephos.associations';
  static const kPlaybackAssistantPrefs = 'kniephos.playbackAssistantPrefs';
  static const kEpisodeWatchStates = 'kniephos.episodeWatchStates';
  static const kFollowBooks = 'kniephos.followBooks';
  static const kViewingEvents = 'kniephos.viewingEvents';
  static const kFollowCatalogs = 'kniephos.followCatalogs';
  static const kPerSeriesSpeed = 'kniephos.perSeriesSpeed';
  static const kVideoBookmarks = 'kniephos.videoBookmarks';
  static const kPlayerShortcuts = 'kniephos.playerShortcuts';
  static const kPlayerChromePrefs = 'kniephos.playerChromePrefs';
  static const kSubtitleOffset = 'kniephos.subtitleOffset';
  static const kDavServers = 'kniephos.davServers';
  static const kProxy = 'kniephos.proxy';
  static const kWindowSize = 'kniephos.windowSize';

  /// 多端同步设置（设备名 / WebDAV 目标 / 局域网配对码）。
  static const kSyncSettings = 'kniephos.syncSettings';

  /// Emby / Jellyfin 服务器（API Key 与 WebDAV 密码同样走凭据加密）。
  static const kMediaServers = 'kniephos.mediaServers';

  /// 本地媒体库扫描目录。
  static const kLocalMediaDirs = 'kniephos.localMediaDirs';

  static Future<LocalStore> create() async {
    final prefs = await SharedPreferences.getInstance();
    return LocalStore(prefs);
  }

  /// 重新从磁盘读取偏好（独立播放器窗口写回的历史/设置同步用）。
  Future<void> reload() => reloadPortablePrefs();

  /// 成员运行时元数据（非个人业务偏好，独立键空间；不进入备份/同步）。
  String? readRawMeta(String key) => _prefs.getString(key);
  Future<bool> writeRawMeta(String key, String value) =>
      _prefs.setString(key, value);

  /// 跨引擎/跨窗口读取：先让本 isolate 的偏好缓存失效，再从共享文件重读。
  ///
  /// 独立播放器窗口是另一个 Flutter 引擎；主窗口写入家庭许可后，子窗口的
  /// `readRawMeta` 默认读本 isolate 的旧缓存。权限轮询必须走这里，不能依赖
  /// 其他写入顺带刷新。
  Future<String?> readRawMetaFresh(String key) async {
    await reload();
    return readRawMeta(key);
  }

  /// 当前成员作用域：默认成员沿用旧键（旧个人数据天然归默认成员）；
  /// 其它成员使用独立命名空间，不复制默认成员数据。
  String? viewerScope;

  /// 测试用写入拦截（返回 false 模拟偏好写入失败）。
  Future<bool> Function(String key, Future<bool> Function() write)?
  debugWriteHook;

  /// 子窗口个人数据写入重定向：不覆盖共享偏好，改为进入独立待处理队列，
  /// 由主窗口确认后再串行落盘。参数 value 为 null 表示删除。
  Future<bool> Function(String key, String? value)? personalWriteSink;

  static const List<String> personalKeyBases = [
    kFavorites,
    kHistory,
    kHistoryTombstones,
    kSearchHistory,
    kSkipSegments,
    kSubtitleChoice,
    kAssociations,
    kPlaybackAssistantPrefs,
    kEpisodeWatchStates,
    kFollowBooks,
    kViewingEvents,
    kFollowCatalogs,
    kPerSeriesSpeed,
    kVideoBookmarks,
    kPlayerShortcuts,
    kPlayerChromePrefs,
    kSubtitleOffset,
  ];

  /// 子窗口排队写入的个人键乐观覆盖：写入成功入队后立即对子窗口可读，
  /// 主窗口确认并落盘、队列清空后由 [syncPersonalOverlay] 清除回到磁盘值。
  static const Object _overlayDeleted = Object();
  final Map<String, Object?> _pendingPersonal = {};

  void _rememberPendingPersonal(String key, String? value) {
    _pendingPersonal[key] = value ?? _overlayDeleted;
  }

  /// 队列里还有待处理写入的 key 保留乐观覆盖；已被主窗口确认的 key 清除。
  void syncPersonalOverlay(Set<String> queuedKeys) {
    _pendingPersonal.removeWhere((key, _) => !queuedKeys.contains(key));
  }

  String? _readPersonalString(String key) {
    if (_pendingPersonal.containsKey(key)) {
      final value = _pendingPersonal[key];
      return identical(value, _overlayDeleted) ? null : value as String?;
    }
    return _prefs.getString(key);
  }

  bool isPersonalKey(String key) {
    if (personalKeyBases.contains(key)) return true;
    if (!key.startsWith('kniephos.viewer.')) return false;
    final rest = key.substring('kniephos.viewer.'.length);
    final dot = rest.indexOf('.');
    if (dot <= 0) return false;
    final suffix = rest.substring(dot + 1);
    return personalKeyBases.any(
      (b) => b.substring(b.indexOf('.') + 1) == suffix,
    );
  }

  /// 所有共享偏好键（成员运行时按前缀扫描独立队列/确认记录用）。
  List<String> rawMetaKeys() => _prefs.getKeys().toList();

  Future<bool> removeRawMeta(String key) => _prefs.remove(key);

  /// 主窗口落盘：按原始成员作用域键直接写入共享偏好（校验键属于成员个人数据）。
  Future<bool> writePersonalRaw(String key, String? value) async {
    if (!isPersonalKey(key)) return false;
    Future<bool> doWrite() =>
        value == null ? _prefs.remove(key) : _prefs.setString(key, value);
    final hook = debugWriteHook;
    if (hook != null) return hook(key, doWrite);
    return doWrite();
  }

  /// 指定成员作用域键（显式成员；默认成员沿用旧键）。
  String scopedKeyForViewer(String base, ViewerId viewer) {
    if (viewer.isDefaultMember) return base;
    return 'kniephos.viewer.${viewer.value}.${base.substring(base.indexOf('.') + 1)}';
  }

  /// 按当前成员作用域读写普通个人文本偏好（主窗口界面直接使用，同步读取）。
  /// 子窗口排队写入成功但主窗口尚未落盘时，读回本窗口的乐观结果。
  String? readScopedString(String base) => _readPersonalString(scopedKey(base));

  Future<bool> writeScopedString(String base, String value) =>
      _putString(scopedKey(base), value);

  /// 异步操作开始时已绑定成员：按显式成员作用域读写，不受中途切换成员影响。
  String? readScopedStringForViewer(String base, ViewerId viewer) =>
      _readPersonalString(scopedKeyForViewer(base, viewer));

  Future<bool> writeScopedStringForViewer(
    String base,
    ViewerId viewer,
    String value,
  ) => _putString(scopedKeyForViewer(base, viewer), value);

  /// 追剧中心：读取当前成员作用域下某个订阅的 FollowBook 原始 JSON。
  ///
  /// 一个键里按订阅分槽；解析失败返回 null，由宿主标记损坏并拒绝覆盖，
  /// 不能把损坏内容当成空 book 写回。
  String? readFollowBookRaw(String subscriptionId) {
    final raw = _readPersonalString(scopedKey(kFollowBooks));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final value = decoded[subscriptionId];
      return value is String && value.isNotEmpty ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// 当前成员作用域下全部订阅的 FollowBook 原始文档（备份用）。
  String? readFollowBooksDocRaw() =>
      _readPersonalString(scopedKey(kFollowBooks));

  /// 显式成员作用域读取（异步任务绑定开始时成员，切档后仍读原归属）。
  String? readFollowBooksDocRawForViewer(ViewerId viewer) =>
      _readPersonalString(scopedKeyForViewer(kFollowBooks, viewer));

  /// 写入当前成员作用域下某个订阅的 FollowBook。
  ///
  /// 旧文档不是合法对象时返回 false 且保持原样，等待恢复流程处理。
  Future<bool> writeFollowBookRaw(String subscriptionId, String value) {
    final raw = _readPersonalString(scopedKey(kFollowBooks));
    final map = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) return Future<bool>.value(false);
        map.addAll(Map<String, dynamic>.from(decoded));
      } catch (_) {
        return Future<bool>.value(false);
      }
    }
    map[subscriptionId] = value;
    return writeScopedString(kFollowBooks, jsonEncode(map));
  }

  /// 显式成员作用域写入某个订阅的 FollowBook（检查任务不得因中途切档串写）。
  Future<bool> writeFollowBookRawForViewer(
    ViewerId viewer,
    String subscriptionId,
    String value,
  ) {
    final raw = _readPersonalString(scopedKeyForViewer(kFollowBooks, viewer));
    final map = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) return Future<bool>.value(false);
        map.addAll(Map<String, dynamic>.from(decoded));
      } catch (_) {
        return Future<bool>.value(false);
      }
    }
    map[subscriptionId] = value;
    return writeScopedStringForViewer(kFollowBooks, viewer, jsonEncode(map));
  }

  /// 备份恢复：整份覆盖当前成员作用域的 FollowBook 文档。
  Future<bool> writeFollowBooksDocRaw(String value) =>
      writeScopedString(kFollowBooks, value);

  /// 04C 年度观看事件：按成员显式读写（播放器会话绑定成员，切档不串写）。
  String? readViewingEventsRawForViewer(ViewerId viewer) =>
      _readPersonalString(scopedKeyForViewer(kViewingEvents, viewer));

  Future<bool> writeViewingEventsRawForViewer(ViewerId viewer, String value) =>
      _putString(scopedKeyForViewer(kViewingEvents, viewer), value);

  /// 当前成员作用域的观看事件（备份/迁移用）。
  String? readViewingEventsRaw() =>
      _readPersonalString(scopedKey(kViewingEvents));

  Future<bool> writeViewingEventsRaw(String value) =>
      _putString(scopedKey(kViewingEvents), value);

  /// 04B 轻量剧集目录：只存稳定集标识与标签，不存播放地址/请求头。
  String? readFollowCatalogsRawForViewer(ViewerId viewer) =>
      _readPersonalString(scopedKeyForViewer(kFollowCatalogs, viewer));

  Future<bool> writeFollowCatalogsRawForViewer(ViewerId viewer, String value) =>
      _putString(scopedKeyForViewer(kFollowCatalogs, viewer), value);

  /// 显式成员收藏读写（成员备份/跨档任务用）。
  List<FavoriteItem> loadFavoritesForViewer(ViewerId viewer) {
    final raw = _prefs.getString(scopedKeyForViewer(kFavorites, viewer));
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => FavoriteItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> writeFavoritesForViewer(
    ViewerId viewer,
    List<FavoriteItem> items,
  ) => _putString(
    scopedKeyForViewer(kFavorites, viewer),
    jsonEncode(items.map((e) => e.toJson()).toList()),
  );

  /// 事务回滚用：显式成员键写回；null 表示删除该键。
  Future<bool> writeScopedStringForViewerOrRemove(
    String base,
    ViewerId viewer,
    String? value,
  ) {
    final key = scopedKeyForViewer(base, viewer);
    return value == null ? _prefs.remove(key) : _putString(key, value);
  }

  /// 按成员作用域读取历史原始列表（主窗口应用增量事件用，不经过内存列表）。
  List<HistoryItem> loadHistoryForViewer(ViewerId viewer) {
    final raw = _prefs.getString(scopedKeyForViewer(kHistory, viewer));
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => HistoryItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  HistoryTombstones loadHistoryTombstonesForViewer(ViewerId viewer) {
    final raw = _prefs.getString(
      scopedKeyForViewer(kHistoryTombstones, viewer),
    );
    if (raw == null || raw.isEmpty) return HistoryTombstones.empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return HistoryTombstones.empty;
      final deleted = <String, String>{};
      final rawDeleted = decoded['deleted'];
      if (rawDeleted is Map) {
        for (final entry in rawDeleted.entries) {
          final key = entry.key.toString();
          final value = entry.value?.toString() ?? '';
          if (key.isEmpty || value.isEmpty) continue;
          deleted[key] = value;
        }
      }
      final clear = (decoded['clear'] ?? '').toString().trim();
      return HistoryTombstones(
        deletedVersions: deleted,
        clearVersion: clear.isEmpty ? null : clear,
      );
    } catch (_) {
      return HistoryTombstones.empty;
    }
  }

  Future<bool> writeHistoryRawForViewer(
    ViewerId viewer,
    List<HistoryItem> items,
  ) => _prefs.setString(
    scopedKeyForViewer(kHistory, viewer),
    jsonEncode(items.map((e) => e.toJson()).toList()),
  );

  Future<bool> writeHistoryTombstonesRawForViewer(
    ViewerId viewer,
    HistoryTombstones tombstones,
  ) async {
    final key = scopedKeyForViewer(kHistoryTombstones, viewer);
    if (tombstones.isEmpty) return _prefs.remove(key);
    return _prefs.setString(
      key,
      jsonEncode({
        'deleted': tombstones.deletedVersions,
        if (tombstones.clearVersion != null) 'clear': tombstones.clearVersion,
      }),
    );
  }

  bool get _isDefaultViewerScope =>
      viewerScope == null ||
      viewerScope!.isEmpty ||
      viewerScope == 'viewer-default';

  /// 个人数据键按当前成员作用域映射；设备级/订阅级配置保持全局。
  String scopedKey(String base) => _isDefaultViewerScope
      ? base
      : 'kniephos.viewer.$viewerScope.${base.substring(base.indexOf('.') + 1)}';

  Future<bool> _putString(String key, String value) async {
    final sink = personalWriteSink;
    if (sink != null && isPersonalKey(key)) {
      final ok = await sink(key, value);
      if (ok) _rememberPendingPersonal(key, value);
      return ok;
    }
    Future<bool> write() => _prefs.setString(key, value);
    final hook = debugWriteHook;
    return hook == null ? write() : hook(key, write);
  }

  Future<bool> _putInt(String key, int value) {
    Future<bool> write() => _prefs.setInt(key, value);
    final hook = debugWriteHook;
    return hook == null ? write() : hook(key, write);
  }

  Future<bool> _putBool(String key, bool value) {
    Future<bool> write() => _prefs.setBool(key, value);
    final hook = debugWriteHook;
    return hook == null ? write() : hook(key, write);
  }

  Future<bool> _removeKey(String key) async {
    final sink = personalWriteSink;
    if (sink != null && isPersonalKey(key)) {
      final ok = await sink(key, null);
      if (ok) _rememberPendingPersonal(key, null);
      return ok;
    }
    Future<bool> write() => _prefs.remove(key);
    final hook = debugWriteHook;
    return hook == null ? write() : hook(key, write);
  }

  /// 备份恢复失败回滚用：按显式键列表抓取原始偏好值与恢复。
  Map<String, Object?> snapshotKeys(Iterable<String> keys) => {
    for (final key in keys) key: _prefs.get(key),
  };

  Future<bool> restoreSnapshot(
    Map<String, Object?> snapshot,
    Iterable<String> keys,
  ) async {
    // 回滚不经过 debugWriteHook：模拟失败时也必须尽力恢复导入前数据。
    for (final key in keys) {
      final value = snapshot[key];
      bool ok;
      if (value == null) {
        ok = await _prefs.remove(key);
      } else if (value is String) {
        ok = await _prefs.setString(key, value);
      } else if (value is bool) {
        ok = await _prefs.setBool(key, value);
      } else if (value is int) {
        ok = await _prefs.setInt(key, value);
      } else if (value is List<String>) {
        ok = await _prefs.setStringList(key, value);
      } else {
        ok = false;
      }
      if (!ok) return false;
    }
    return true;
  }

  List<ConfigProfile> loadProfiles() {
    final raw = _prefs.getString(kProfiles);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => ConfigProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> saveProfiles(List<ConfigProfile> profiles) => _putString(
    kProfiles,
    jsonEncode(profiles.map((e) => e.toJson()).toList()),
  );

  /// 订阅原文快照（刷新 / 重新导入前保存，回滚用）。
  List<ConfigSnapshot> loadProfileHistory() {
    final raw = _prefs.getString(kProfileHistory);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => ConfigSnapshot.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.profileId.isNotEmpty && e.rawJson.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveProfileHistory(List<ConfigSnapshot> history) =>
      _prefs.setString(
        kProfileHistory,
        jsonEncode(history.map((e) => e.toJson()).toList()),
      );

  /// 本地导入的 Kazumi 规则（原始 JSON 数组，便于版本升级后重新解析）。
  List<Map<String, dynamic>> loadKazumiRules() {
    final raw = _prefs.getString(kKazumiRules);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<bool> saveKazumiRules(List<Map<String, dynamic>> rules) =>
      _putString(kKazumiRules, jsonEncode(rules));

  Map<String, DriveAccount> loadDriveAccounts() {
    final raw = _prefs.getString(kDriveAccounts);
    if (raw == null || raw.isEmpty) return {};
    final plain = CredentialVault.unprotect(raw);
    if (plain == null || plain.isEmpty) return {};
    try {
      final decoded = jsonDecode(plain);
      if (decoded is! List) return {};
      final map = <String, DriveAccount>{};
      for (final item in decoded.whereType<Map>()) {
        final account = DriveAccount.fromJson(Map<String, dynamic>.from(item));
        if (account.provider.isEmpty) continue;
        map[account.provider] = account;
      }
      return map;
    } catch (_) {
      return {};
    }
  }

  Future<bool> saveDriveAccounts(Map<String, DriveAccount> accounts) =>
      _putString(
        kDriveAccounts,
        CredentialVault.protect(
          jsonEncode(accounts.values.map((e) => e.toJson()).toList()),
        ),
      );

  XunleiAccount loadXunleiAccount() {
    final raw = _prefs.getString(kXunleiAccount) ?? '';
    if (raw.isEmpty) return const XunleiAccount();
    return XunleiAccount.fromJsonString(CredentialVault.unprotect(raw) ?? '');
  }

  Future<void> saveXunleiAccount(XunleiAccount account) => _prefs.setString(
    kXunleiAccount,
    CredentialVault.protect(account.toJsonString()),
  );

  Future<void> clearXunleiAccount() => _prefs.remove(kXunleiAccount);

  String? get activeProfileId => _prefs.getString(kActiveProfile);
  Future<bool> setActiveProfileId(String? id) async {
    if (id == null || id.isEmpty) {
      return _removeKey(kActiveProfile);
    }
    return _putString(kActiveProfile, id);
  }

  String? get activeSiteKey => _prefs.getString(kActiveSite);
  Future<bool> setActiveSiteKey(String? key) async {
    if (key == null || key.isEmpty) {
      return _removeKey(kActiveSite);
    }
    return _putString(kActiveSite, key);
  }

  /// 本地导入的直播线路（独立于订阅，切档案/刷新订阅都不丢）。
  List<LiveBean> loadLocalLives() {
    final raw = _prefs.getString(kLocalLives);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => LiveBean.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> saveLocalLives(List<LiveBean> lives) => _putString(
    kLocalLives,
    jsonEncode(lives.map((e) => e.toJson()).toList()),
  );

  /// 弹幕显示偏好（JSON 字符串；由 DanmakuSettings 负责宽容解析）。
  String get danmakuSettingsJson => _prefs.getString(kDanmakuSettings) ?? '';
  Future<bool> saveDanmakuSettingsJson(String json) =>
      _putString(kDanmakuSettings, json);

  /// 内容过滤（JSON 字符串；由 ContentFilterSettings 负责宽容解析）。
  String get contentFilterJson => _prefs.getString(kContentFilter) ?? '';
  Future<bool> saveContentFilterJson(String json) =>
      _putString(kContentFilter, json);

  /// 在线影视台词缓存（JSON：`fetchedAt` + 台词数组）。
  String get movieQuotesCacheJson => _prefs.getString(kMovieQuotes) ?? '';
  Future<void> saveMovieQuotesCacheJson(String json) =>
      _prefs.setString(kMovieQuotes, json);

  /// 沉浸封面解析结果缓存（JSON：请求键 → `{u: 图片地址, t: 时间戳}`）。
  ///
  /// 命中后不必再走豆瓣 / IMDb 搜索，应用重启也能立刻拿到封面地址。
  static const kArtworkCache = 'kniephos.artworkCache';
  String get artworkCacheJson => _prefs.getString(kArtworkCache) ?? '';
  Future<void> saveArtworkCacheJson(String json) =>
      _prefs.setString(kArtworkCache, json);

  /// assrt.net 字幕接口 token（可空；空时只用免 token 的 SubtitleCat）。
  String get assrtToken =>
      CredentialVault.unprotect(_prefs.getString(kAssrtToken) ?? '') ?? '';
  Future<bool> setAssrtToken(String token) =>
      _putString(kAssrtToken, CredentialVault.protect(token.trim()));

  /// 用户自定义字幕 API 配置（每行 名称@URL模板）。
  String get customSubtitleApis => _prefs.getString(kCustomSubtitleApis) ?? '';
  Future<bool> setCustomSubtitleApis(String text) =>
      _putString(kCustomSubtitleApis, text.trim());

  /// 自定义直播 UA（JSON 字符串；由 LiveUaPolicy 负责宽容解析）。
  String get liveUaPolicyJson => _prefs.getString(kLiveUaPolicy) ?? '';
  Future<bool> saveLiveUaPolicyJson(String json) =>
      _putString(kLiveUaPolicy, json);

  /// 当前直播订阅（独立于点播档案）。
  String? get activeLiveProfileId => _prefs.getString(kActiveLiveProfile);
  Future<bool> setActiveLiveProfileId(String? id) async {
    if (id == null || id.isEmpty) {
      return _removeKey(kActiveLiveProfile);
    }
    return _putString(kActiveLiveProfile, id);
  }

  String? get activeLiveKey => _prefs.getString(kActiveLive);
  Future<bool> setActiveLiveKey(String? key) async {
    if (key == null || key.isEmpty) {
      return _removeKey(kActiveLive);
    }
    return _putString(kActiveLive, key);
  }

  /// 首次启动的用户协议是否已同意。
  bool get eulaAccepted => _prefs.getBool(kEulaAccepted) ?? false;
  Future<void> setEulaAccepted(bool value) =>
      _prefs.setBool(kEulaAccepted, value);

  String get themeMode => _prefs.getString(kThemeMode) ?? 'system';
  Future<bool> setThemeMode(String mode) => _putString(kThemeMode, mode);

  int get accentIndex => _prefs.getInt(kAccentIndex) ?? 0;
  Future<bool> setAccentIndex(int index) => _putInt(kAccentIndex, index);

  double get fontScale => _prefs.getDouble(kFontScale) ?? 1.0;
  Future<void> setFontScale(double value) => _prefs.setDouble(kFontScale, value);
  int get textColorPreset => _prefs.getInt(kTextColorPreset) ?? 0;
  Future<void> setTextColorPreset(int value) =>
      _prefs.setInt(kTextColorPreset, value);
  
  /// 底部导航栏尺寸：0 紧凑 / 1 标准 / 2 较大 / 3 超大。
  int get navBarSize => _prefs.getInt(kNavBarSize) ?? 1;
  Future<bool> setNavBarSize(int value) => _putInt(kNavBarSize, value);

  /// 底部导航栏是否自动隐藏（只在鼠标靠近窗口底部时滑出）。
  bool get navBarAutoHide => _prefs.getBool(kNavBarAutoHide) ?? false;
  Future<bool> setNavBarAutoHide(bool value) =>
      _putBool(kNavBarAutoHide, value);

  /// 首页每行封面数：0 = 自动（按窗口宽度），4-8 = 固定列数。
  int get homeColumns => _prefs.getInt(kHomeColumns) ?? 0;
  Future<bool> setHomeColumns(int value) => _putInt(kHomeColumns, value);

  /// 首页分类浏览方式：0 = 换页（上一页 / 下一页），1 = 瀑布（滑到底自动加载）。
  int get homeBrowseMode => _prefs.getInt(kHomeBrowseMode) ?? 0;
  Future<bool> setHomeBrowseMode(int value) => _putInt(kHomeBrowseMode, value);

  /// 直播页频道布局：0 = 网格（一行多个），1 = 平铺（一行一个，完整显示标题）。
  int get liveLayoutMode => _prefs.getInt(kLiveLayoutMode) ?? 0;
  Future<bool> setLiveLayoutMode(int value) => _putInt(kLiveLayoutMode, value);

  /// 收藏的直播频道（`直播源|分组|频道名`）。
  // 直播地址可能含临时凭据，只保存摘要。按 URL 匹配，不依赖线路顺序。
  String _lineHash(String url) => sha256.convert(utf8.encode(url)).toString();

  String _lineKey(LiveBean bean, LiveChannel channel) {
    final id = jsonEncode([
      bean.name,
      bean.api,
      bean.url,
      channel.tvgId,
      channel.name,
    ]);
    return 'kniephos.liveLine.${_lineHash(id)}';
  }

  LiveLine preferredLine(
    LiveBean bean,
    LiveChannel channel,
    LiveLine fallback,
  ) {
    final hash = _prefs.getString(_lineKey(bean, channel));
    if (hash == null) return fallback;
    return channelLines(
      channel,
    ).firstWhere((line) => _lineHash(line.url) == hash, orElse: () => fallback);
  }

  Future<void> rememberLine(
    LiveBean bean,
    LiveChannel channel,
    LiveLine line,
  ) async {
    final key = _lineKey(bean, channel);
    final hash = _lineHash(line.url);
    if (_prefs.getString(key) != hash) await _prefs.setString(key, hash);
  }

  List<String> siteFavorites(String profile) =>
      _prefs.getStringList('kniephos.siteFavorites.$profile') ?? const [];

  Future<void> saveSiteFavorites(String profile, List<String> keys) =>
      _prefs.setStringList('kniephos.siteFavorites.$profile', keys);

  List<String> loadLiveFavorites() =>
      _prefs.getStringList(kLiveFavorites) ?? const [];
  Future<void> saveLiveFavorites(List<String> keys) =>
      _prefs.setStringList(kLiveFavorites, keys);

  /// 首页顶部是否显示影视台词轮换。
  ///
  /// 安卓端默认关闭（手机上首屏空间宝贵，台词区会挤掉货架），
  /// 用户手动打开过就按保存的值来。
  bool get showMovieQuotes =>
      _prefs.getBool(kShowMovieQuotes) ??
      !(!kIsWeb && defaultTargetPlatform == TargetPlatform.android);
  Future<bool> setShowMovieQuotes(bool value) =>
      _putBool(kShowMovieQuotes, value);

  /// 是否允许其他设备通过局域网找到 / 推送到本机。
  bool get flowReceiveEnabled => _prefs.getBool(kFlowReceiveEnabled) ?? false;
  Future<void> setFlowReceiveEnabled(bool value) =>
      _prefs.setBool(kFlowReceiveEnabled, value);

  /// 清掉旧版本遗留的耗时档案（该功能已移除，避免留一份死数据）。
  Future<void> dropLegacySourceSpeed() async {
    if (_prefs.containsKey(kSourceSpeed)) {
      await _prefs.remove(kSourceSpeed);
    }
  }

  /// 源健康度 JSON（`SourceCircuitBreaker.exportJsonString` 的产物）。
  String get sourceHealthJson => _prefs.getString(kSourceHealth) ?? '';
  Future<void> setSourceHealthJson(String json) async {
    if (json.trim().isEmpty) {
      await _prefs.remove(kSourceHealth);
    } else {
      await _prefs.setString(kSourceHealth, json);
    }
  }

  /// 内置代理配置（JSON：enabled/type/host/port/username/password）。
  String get proxyJson =>
      CredentialVault.unprotect(_prefs.getString(kProxy) ?? '') ?? '';
  Future<bool> setProxyJson(String json) async {
    if (json.trim().isEmpty) {
      return _removeKey(kProxy);
    }
    return _putString(kProxy, CredentialVault.protect(json));
  }

  /// 记忆的启动窗口大小（`宽x高`，逻辑像素）；null = 未记忆。
  Size? loadWindowSize() {
    final raw = _prefs.getString(kWindowSize);
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.toLowerCase().split('x');
    if (parts.length != 2) return null;
    final width = double.tryParse(parts[0].trim());
    final height = double.tryParse(parts[1].trim());
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    return Size(width, height);
  }

  Future<void> saveWindowSize(Size? size) async {
    if (size == null) {
      await _prefs.remove(kWindowSize);
      return;
    }
    await _prefs.setString(
      kWindowSize,
      '${size.width.round()}x${size.height.round()}',
    );
  }

  List<FavoriteItem> loadFavorites() {
    final raw = _prefs.getString(scopedKey(kFavorites));
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => FavoriteItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> saveFavorites(List<FavoriteItem> items) => _putString(
    scopedKey(kFavorites),
    jsonEncode(items.map((e) => e.toJson()).toList()),
  );

  List<HistoryItem> loadHistory() {
    final raw = _prefs.getString(scopedKey(kHistory));
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => HistoryItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> saveHistory(List<HistoryItem> items) => _putString(
    scopedKey(kHistory),
    jsonEncode(items.map((e) => e.toJson()).toList()),
  );

  /// 历史墓碑：`{ deleted: {key: version}, clear: version? }`。
  ///
  /// 读取失败一律回落到空墓碑，不能让一份坏数据挡住历史加载。
  HistoryTombstones loadHistoryTombstones() {
    final raw = _prefs.getString(scopedKey(kHistoryTombstones));
    if (raw == null || raw.isEmpty) return HistoryTombstones.empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return HistoryTombstones.empty;
      final deleted = <String, String>{};
      final rawDeleted = decoded['deleted'];
      if (rawDeleted is Map) {
        for (final entry in rawDeleted.entries) {
          final key = entry.key.toString();
          final value = entry.value?.toString() ?? '';
          if (key.isEmpty || value.isEmpty) continue;
          deleted[key] = value;
        }
      }
      final clear = (decoded['clear'] ?? '').toString().trim();
      return HistoryTombstones(
        deletedVersions: deleted,
        clearVersion: clear.isEmpty ? null : clear,
      );
    } catch (_) {
      return HistoryTombstones.empty;
    }
  }

  Future<bool> saveHistoryTombstones(HistoryTombstones tombstones) async {
    if (tombstones.isEmpty) {
      return _removeKey(scopedKey(kHistoryTombstones));
    }
    return _putString(
      scopedKey(kHistoryTombstones),
      jsonEncode({
        'deleted': tombstones.deletedVersions,
        if (tombstones.clearVersion != null) 'clear': tombstones.clearVersion,
      }),
    );
  }

  List<String> loadSearchHistory() {
    final raw = _prefs.getString(scopedKey(kSearchHistory));
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      return decoded is List ? decoded.map((e) => e.toString()).toList() : [];
    } catch (_) {
      return [];
    }
  }

  Future<bool> saveSearchHistory(List<String> items) =>
      _putString(scopedKey(kSearchHistory), jsonEncode(items));

  PlayerSettings loadPlayerSettings() {
    final raw = _prefs.getString(kPlayerSettings);
    if (raw == null || raw.isEmpty) return const PlayerSettings();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return PlayerSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const PlayerSettings();
  }

  Future<bool> savePlayerSettings(PlayerSettings settings) =>
      _putString(kPlayerSettings, jsonEncode(settings.toJson()));

  List<VideoDownloadRecord> loadVideoDownloadRecords() {
    final raw = _prefs.getString(kVideoDownloads) ?? '';
    if (raw.isEmpty) return [];
    final plain = CredentialVault.unprotect(raw);
    if (plain == null || plain.isEmpty) return [];
    try {
      final decoded = jsonDecode(plain);
      if (decoded is! List) return [];
      final records = <VideoDownloadRecord>[];
      for (final item in decoded.whereType<Map>()) {
        final record = VideoDownloadRecord.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (record != null) records.add(record);
      }
      records.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return records;
    } catch (_) {
      return [];
    }
  }

  Future<void> saveVideoDownloadRecords(List<VideoDownloadRecord> records) =>
      _prefs.setString(
        kVideoDownloads,
        CredentialVault.protect(
          jsonEncode(records.map((e) => e.toJson()).toList()),
        ),
      );

  Map<String, SkipRecord> loadSkipSegments() {
    final raw = _prefs.getString(scopedKey(kSkipSegments));
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <String, SkipRecord>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        if (key.isEmpty) continue;
        final record = normalizeSkipRecord(entry.value);
        if (record != null) out[key] = record;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<bool> saveSkipSegments(Map<String, SkipRecord> records) => _putString(
    scopedKey(kSkipSegments),
    jsonEncode(records.map((key, value) => MapEntry(key, value.toJson()))),
  );

  /// 上次选过的在线字幕：`资源|集` → `{p: providerId, i: id, n: 包内文件名}`。
  ///
  /// 只记「选了哪一条」，字幕正文仍在 `subtitles/cache/<provider>_<id>.json`，
  /// 所以重复播放时是「读盘 + 挂载」，零网络。
  Map<String, Map<String, String>> loadSubtitleChoices() {
    final raw = _prefs.getString(scopedKey(kSubtitleChoice));
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <String, Map<String, String>>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          out['$k'] = {
            for (final e in v.entries) '${e.key}': '${e.value ?? ''}',
          };
        }
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  Future<bool> saveSubtitleChoices(Map<String, Map<String, String>> choices) =>
      _putString(scopedKey(kSubtitleChoice), jsonEncode(choices));

  /// WebDAV 服务器（只读直连；密码经 CredentialVault 加密后落盘）。
  List<DavServer> loadDavServers() {
    final raw = _prefs.getString(kDavServers);
    if (raw == null || raw.isEmpty) return [];
    final plain = CredentialVault.unprotect(raw);
    if (plain == null || plain.isEmpty) return [];
    try {
      final decoded = jsonDecode(plain);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => DavServer.fromJson(Map<String, dynamic>.from(e)))
          .where((s) => s.id.isNotEmpty && s.url.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveDavServers(List<DavServer> servers) => _prefs.setString(
    kDavServers,
    CredentialVault.protect(
      jsonEncode(servers.map((e) => e.toJson()).toList()),
    ),
  );

  /// 多端同步设置（配对码不敏感，明文落盘即可）。
  SyncSettings loadSyncSettings() {
    final raw = _prefs.getString(kSyncSettings);
    if (raw == null || raw.isEmpty) return const SyncSettings();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const SyncSettings();
      return SyncSettings.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return const SyncSettings();
    }
  }

  Future<void> saveSyncSettings(SyncSettings settings) =>
      _prefs.setString(kSyncSettings, jsonEncode(settings.toJson()));

  List<MediaServer> loadMediaServers() {
    final raw = _prefs.getString(kMediaServers);
    if (raw == null || raw.isEmpty) return [];
    final plain = CredentialVault.unprotect(raw);
    if (plain == null || plain.isEmpty) return [];
    try {
      final decoded = jsonDecode(plain);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => MediaServer.fromJson(Map<String, dynamic>.from(e)))
          .where((s) => s.id.isNotEmpty && s.baseUrl.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveMediaServers(List<MediaServer> servers) => _prefs.setString(
    kMediaServers,
    CredentialVault.protect(
      jsonEncode(servers.map((e) => e.toJson()).toList()),
    ),
  );

  List<String> loadLocalMediaDirs() {
    final raw = _prefs.getString(kLocalMediaDirs);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveLocalMediaDirs(List<String> dirs) =>
      _prefs.setString(kLocalMediaDirs, jsonEncode(dirs));
}
