/// 下载中心 / 缓存保留 / 连播预取的本地设置（B 侧存储，A 负责在设置页接线）。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 连播预取模式：默认关闭，高流量预取必须由用户主动开启。
enum PrefetchMode {
  off('off', '关闭'),
  next('next', '预取下一集'),
  nextTwo('nextTwo', '预取后两集');

  const PrefetchMode(this.wire, this.label);

  final String wire;
  final String label;

  static PrefetchMode fromWire(String? raw) {
    for (final value in PrefetchMode.values) {
      if (value.wire == raw) return value;
    }
    return PrefetchMode.off;
  }
}

class PrefetchSettings {
  const PrefetchSettings({
    this.mode = PrefetchMode.off,
    this.wifiOnly = true,
    this.spaceLimitMb = 512,
    this.trafficLimitMb = 200,
    this.estimatedSegmentBytes = 4 * 1024 * 1024,
  });

  final PrefetchMode mode;

  /// 仅 Wi-Fi：网络未知或移动网络时不启动。
  final bool wifiOnly;

  /// 预取可用的磁盘空间上限（MB）；0 = 不限制但仍要求空间可判断。
  final int spaceLimitMb;

  /// 预取可用流量上限（MB）；0 = 不限制但仍要求流量可判断。
  final int trafficLimitMb;

  /// 单集首片预估字节数（保守预算用，实际以拉取结果为准）。
  final int estimatedSegmentBytes;

  /// 从旧版播放器设置 `playerSettings.preloadNext` 迁移：
  /// 旧开关为 true → 预取下一集（仍保留仅 Wi-Fi 默认）；false → 关闭。
  /// 新设置已存在时优先使用新设置，不覆盖用户本轮的选择。
  factory PrefetchSettings.migrated({bool legacyPreloadNext = false}) =>
      PrefetchSettings(
        mode: legacyPreloadNext ? PrefetchMode.next : PrefetchMode.off,
      );

  bool get enabled => mode != PrefetchMode.off;

  int get maxEpisodes => switch (mode) {
    PrefetchMode.off => 0,
    PrefetchMode.next => 1,
    PrefetchMode.nextTwo => 2,
  };

  PrefetchSettings copyWith({
    PrefetchMode? mode,
    bool? wifiOnly,
    int? spaceLimitMb,
    int? trafficLimitMb,
    int? estimatedSegmentBytes,
  }) => PrefetchSettings(
    mode: mode ?? this.mode,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    spaceLimitMb: spaceLimitMb ?? this.spaceLimitMb,
    trafficLimitMb: trafficLimitMb ?? this.trafficLimitMb,
    estimatedSegmentBytes: estimatedSegmentBytes ?? this.estimatedSegmentBytes,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.wire,
    'wifiOnly': wifiOnly,
    'spaceLimitMb': spaceLimitMb,
    'trafficLimitMb': trafficLimitMb,
    'estimatedSegmentBytes': estimatedSegmentBytes,
  };

  factory PrefetchSettings.fromJson(Map<String, dynamic> json) {
    int asInt(Object? value, int fallback) => value is int
        ? value
        : int.tryParse(value?.toString() ?? '') ?? fallback;
    return PrefetchSettings(
      mode: PrefetchMode.fromWire(json['mode']?.toString()),
      wifiOnly: json['wifiOnly'] is bool ? json['wifiOnly'] as bool : true,
      spaceLimitMb: asInt(json['spaceLimitMb'], 512).clamp(0, 1 << 30),
      trafficLimitMb: asInt(json['trafficLimitMb'], 200).clamp(0, 1 << 30),
      estimatedSegmentBytes: asInt(
        json['estimatedSegmentBytes'],
        4 * 1024 * 1024,
      ).clamp(64 * 1024, 512 * 1024 * 1024),
    );
  }
}

class DownloadSettings {
  const DownloadSettings({
    this.prefetch = const PrefetchSettings(),
    this.autoCleanWatched = false,
    this.cacheQuotaMb = 1024,
  });

  final PrefetchSettings prefetch;

  /// 看完自动清理：默认关闭；开启后仅清理符合条件的托管可清理缓存。
  final bool autoCleanWatched;

  /// 流式缓存配额（MB）；超出时按 LRU 淘汰未固定/未保留条目。
  final int cacheQuotaMb;

  DownloadSettings copyWith({
    PrefetchSettings? prefetch,
    bool? autoCleanWatched,
    int? cacheQuotaMb,
  }) => DownloadSettings(
    prefetch: prefetch ?? this.prefetch,
    autoCleanWatched: autoCleanWatched ?? this.autoCleanWatched,
    cacheQuotaMb: cacheQuotaMb ?? this.cacheQuotaMb,
  );

  Map<String, dynamic> toJson() => {
    'prefetch': prefetch.toJson(),
    'autoCleanWatched': autoCleanWatched,
    'cacheQuotaMb': cacheQuotaMb,
  };

  /// 从旧版设置迁移（旧版只有 `preloadNext`，自动清理默认关闭）。
  factory DownloadSettings.migrated({bool legacyPreloadNext = false}) =>
      DownloadSettings(
        prefetch: PrefetchSettings.migrated(
          legacyPreloadNext: legacyPreloadNext,
        ),
      );

  factory DownloadSettings.fromJson(Map<String, dynamic> json) {
    final rawPrefetch = json['prefetch'];
    final quota = json['cacheQuotaMb'];
    return DownloadSettings(
      prefetch: rawPrefetch is Map
          ? PrefetchSettings.fromJson(Map<String, dynamic>.from(rawPrefetch))
          : const PrefetchSettings(),
      autoCleanWatched: json['autoCleanWatched'] == true,
      cacheQuotaMb: quota is int
          ? quota.clamp(0, 1 << 30)
          : int.tryParse(quota?.toString() ?? '')?.clamp(0, 1 << 30) ?? 1024,
    );
  }
}

/// 按成员隔离保存下载设置（不触碰主工程共享的 user_data / local_store）。
class DownloadSettingsStore {
  DownloadSettingsStore({SharedPreferences? prefs}) {
    _prefs = prefs;
  }

  SharedPreferences? _prefs;

  static const String keyPrefix = 'kniephos.offlineDownload.settings.';

  static String keyFor(String viewerId) => '$keyPrefix$viewerId';

  Future<SharedPreferences> _instance() async =>
      _prefs ??= await SharedPreferences.getInstance();

  Future<DownloadSettings> load(
    String viewerId, {
    bool? legacyPreloadNext,
  }) async {
    try {
      final prefs = await _instance();
      final raw = prefs.getString(keyFor(viewerId));
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return DownloadSettings.fromJson(Map<String, dynamic>.from(decoded));
        }
      }
      if (legacyPreloadNext != null) {
        return await migrateLegacy(
          viewerId,
          legacyPreloadNext: legacyPreloadNext,
        );
      }
      return const DownloadSettings();
    } catch (_) {
      return legacyPreloadNext == null
          ? const DownloadSettings()
          : DownloadSettings.migrated(legacyPreloadNext: legacyPreloadNext);
    }
  }

  /// 旧设置迁移：仅当该成员还没有新设置时写入迁移结果；已存在时不覆盖。
  Future<DownloadSettings> migrateLegacy(
    String viewerId, {
    required bool legacyPreloadNext,
  }) async {
    final migrated = DownloadSettings.migrated(
      legacyPreloadNext: legacyPreloadNext,
    );
    try {
      final prefs = await _instance();
      final raw = prefs.getString(keyFor(viewerId));
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return DownloadSettings.fromJson(Map<String, dynamic>.from(decoded));
        }
      }
      await prefs.setString(keyFor(viewerId), jsonEncode(migrated.toJson()));
    } catch (_) {}
    return migrated;
  }

  Future<bool> save(String viewerId, DownloadSettings settings) async {
    try {
      final prefs = await _instance();
      return await prefs.setString(
        keyFor(viewerId),
        jsonEncode(settings.toJson()),
      );
    } catch (_) {
      return false;
    }
  }
}
