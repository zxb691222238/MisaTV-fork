// 成员个人备份：字段白名单、版本校验、旧格式迁移与恢复预览。
//
// 边界：
// - 只允许该成员的可恢复个人数据：收藏、历史与删除记录、逐集状态、书签、
//   追剧分组与偏好、可选的观看事件；不含其他成员、设备账号、口令、凭据、
//   临时播放地址或请求头；
// - 旧无成员标识包（ViewerSyncBundle 进度包）不在本格式内，由 A 的旧入口
//   单独处理并明确文案；
// - 导入不自动授权通知、不放宽儿童限制、不开启网盘或下载；
// - 本模块只做编解码、校验、迁移与预览，真实文件读写与事务由 A 提供。

const String kMemberBackupFormat = 'misatv.member.backup';

/// 2：保留完整历史删除版本、整库清空版本与追剧分组的原订阅归属。
///   1：仅 deletedAtMs（旧导出把版本字符串解析成 0，无法恢复删除顺序）。
const int kMemberBackupVersion = 2;

const Map<String, Set<String>> kMemberBackupListFields = {
  'favorites': {
    'key',
    'vodId',
    'name',
    'pic',
    'sourceKey',
    'sourceName',
    'remarks',
    'year',
    'type',
    'createdAtMs',
    'updatedAtMs',
  },
  'history': {
    'key',
    'vodId',
    'detailLookupId',
    'name',
    'pic',
    'sourceKey',
    'sourceName',
    'remarks',
    'episodeName',
    'positionMs',
    'durationMs',
    'progress',
    'updatedAtMs',
    'version',
  },
  'deletedHistory': {'key', 'deletedAtMs', 'deletedVersion'},
  'episodeStates': {
    'key',
    'workId',
    'episodeId',
    'watched',
    'positionMs',
    'durationMs',
    'updatedAtMs',
  },
  'bookmarks': {'workId', 'episodeId', 'positionMs', 'createdAtMs', 'label'},
};

const Set<String> _forbiddenKeys = {
  'password',
  'passwordhash',
  'token',
  'accesstoken',
  'refreshtoken',
  'cookie',
  'cookies',
  'headers',
  'header',
  'authorization',
  'credential',
  'credentials',
  'secret',
  'apikey',
  'api',
  'playurl',
  'play_url',
  'proxy',
  'useragent',
  'deviceaccount',
};

class MemberBackupParseResult {
  const MemberBackupParseResult({
    this.document,
    this.reason,
    this.recoveredLegacy = false,
  });

  final MemberBackupDocument? document;
  final String? reason;
  final bool recoveredLegacy;

  bool get ok => document != null;
}

class MemberBackupDocument {
  const MemberBackupDocument({
    required this.memberId,
    required this.exportedAtMs,
    required this.favorites,
    required this.history,
    required this.deletedHistory,
    required this.episodeStates,
    required this.bookmarks,
    this.followBook,
    this.subscriptionId,
    this.historyClearVersion,
    this.viewingEvents = const [],
    this.includeReminders = false,
    this.reminderSettings,
    this.statsStartAtMs,
  });

  factory MemberBackupDocument.empty(String memberId, {int? nowMs}) =>
      MemberBackupDocument(
        memberId: memberId,
        exportedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
        favorites: const [],
        history: const [],
        deletedHistory: const [],
        episodeStates: const [],
        bookmarks: const [],
      );

  final String memberId;
  final int exportedAtMs;
  final List<Map<String, dynamic>> favorites;
  final List<Map<String, dynamic>> history;
  final List<Map<String, dynamic>> deletedHistory;
  final List<Map<String, dynamic>> episodeStates;
  final List<Map<String, dynamic>> bookmarks;

  /// B 的 FollowBook JSON；只校验结构与禁用字段，不在此解释业务。
  final Map<String, dynamic>? followBook;

  /// 追剧分组所属订阅（v2）。旧包为 null 时恢复必须跳过分组，不能套用当前订阅。
  final String? subscriptionId;

  /// 整库清空版本（v2）。缺失时不得清除较新的本地删除信息。
  final String? historyClearVersion;

  /// 可选：去重后的观看事件，用于年度报告可复算。
  final List<Map<String, dynamic>> viewingEvents;

  /// 提醒设置默认不备份：导入不得自动授权系统通知。
  final bool includeReminders;
  final Map<String, dynamic>? reminderSettings;

  /// 统计起点：早于该时间的旧历史不反推全年。
  final int? statsStartAtMs;

  Map<String, dynamic> toJson() => {
    'format': kMemberBackupFormat,
    'version': kMemberBackupVersion,
    'memberId': memberId,
    'exportedAtMs': exportedAtMs,
    'lists': {
      'favorites': favorites,
      'history': history,
      'deletedHistory': deletedHistory,
      'episodeStates': episodeStates,
      'bookmarks': bookmarks,
    },
    if (followBook != null) 'followBook': followBook,
    if (subscriptionId != null) 'subscriptionId': subscriptionId,
    if (historyClearVersion != null) 'historyClearVersion': historyClearVersion,
    'viewingEvents': viewingEvents,
    'includeReminders': includeReminders,
    if (reminderSettings != null) 'reminderSettings': reminderSettings,
    if (statsStartAtMs != null) 'statsStartAtMs': statsStartAtMs,
  };

  /// 解析并校验；[expectedMemberId] 必须是当前要恢复到的成员。
  static MemberBackupParseResult parse(
    Object? raw, {
    required String expectedMemberId,
  }) {
    if (raw is! Map) {
      return const MemberBackupParseResult(reason: '不是备份对象');
    }
    final map = Map<String, dynamic>.from(raw);
    final legacy =
        map['format'] == null &&
        map['version'] == null &&
        (map['favorites'] is List || map['history'] is List);
    if (legacy) {
      final migrated = _migrateLegacyV0(map);
      if (migrated == null) {
        return const MemberBackupParseResult(reason: '旧格式无法迁移');
      }
      final result = parse(migrated, expectedMemberId: expectedMemberId);
      if (!result.ok) return result;
      return MemberBackupParseResult(
        document: result.document,
        recoveredLegacy: true,
      );
    }
    if (map['format'] != kMemberBackupFormat) {
      return const MemberBackupParseResult(reason: '备份格式不匹配');
    }
    const topLevelKeys = {
      'format',
      'version',
      'memberId',
      'exportedAtMs',
      'lists',
      'followBook',
      'subscriptionId',
      'historyClearVersion',
      'viewingEvents',
      'includeReminders',
      'reminderSettings',
      'statsStartAtMs',
    };
    if (map.keys.any((key) => !topLevelKeys.contains(key))) {
      return const MemberBackupParseResult(reason: '备份含未知顶层字段');
    }
    final version = map['version'];
    if (version is! int || version < 1 || version > kMemberBackupVersion) {
      return const MemberBackupParseResult(reason: '备份版本不受支持');
    }
    final subscriptionId = map['subscriptionId'];
    if (subscriptionId != null &&
        (subscriptionId is! String || subscriptionId.trim().isEmpty)) {
      return const MemberBackupParseResult(reason: '订阅归属无效');
    }
    final historyClearVersion = map['historyClearVersion'];
    if (historyClearVersion != null &&
        (historyClearVersion is! String ||
            !_isHistoryVersion(historyClearVersion))) {
      return const MemberBackupParseResult(reason: '整库清空版本无效');
    }
    final memberId = map['memberId'];
    if (memberId is! String || memberId.isEmpty) {
      return const MemberBackupParseResult(reason: '缺少成员标识');
    }
    if (expectedMemberId.isEmpty || memberId != expectedMemberId) {
      return const MemberBackupParseResult(reason: '备份成员与恢复目标不匹配');
    }
    final exportedAtMs = map['exportedAtMs'];
    if (exportedAtMs is! int) {
      return const MemberBackupParseResult(reason: '导出时间无效');
    }
    final lists = map['lists'];
    if (lists is! Map) {
      return const MemberBackupParseResult(reason: '缺少个人数据列表');
    }
    final parsedLists = <String, List<Map<String, dynamic>>>{};
    for (final entry in kMemberBackupListFields.entries) {
      final value = lists[entry.key];
      if (value == null) {
        parsedLists[entry.key] = const [];
        continue;
      }
      if (value is! List) {
        return MemberBackupParseResult(reason: '${entry.key} 不是列表');
      }
      final items = <Map<String, dynamic>>[];
      for (final item in value) {
        if (item is! Map) {
          return MemberBackupParseResult(reason: '${entry.key} 条目无效');
        }
        final itemMap = Map<String, dynamic>.from(item);
        if (!_validItem(itemMap, entry.value)) {
          return MemberBackupParseResult(reason: '${entry.key} 含未知或受保护字段');
        }
        if (entry.key == 'deletedHistory' || entry.key == 'history') {
          final version =
              itemMap[entry.key == 'history' ? 'version' : 'deletedVersion'];
          if (version != null &&
              (version is! String || !_isHistoryVersion(version))) {
            return MemberBackupParseResult(
              reason: entry.key == 'history' ? '历史版本无效' : '历史删除版本无效',
            );
          }
        }
        items.add(itemMap);
      }
      parsedLists[entry.key] = List<Map<String, dynamic>>.unmodifiable(items);
    }
    // lists 内不允许出现白名单之外的类别（防止夹带其他数据）。
    if (lists.keys.any((key) => !kMemberBackupListFields.containsKey(key))) {
      return const MemberBackupParseResult(reason: '备份含未知数据类别');
    }

    final followBook = map['followBook'];
    if (followBook != null) {
      if (followBook is! Map) {
        return const MemberBackupParseResult(reason: '追剧分组格式无效');
      }
      if (!_safeNested(Map<String, dynamic>.from(followBook))) {
        return const MemberBackupParseResult(reason: '追剧分组含受保护字段');
      }
    }

    final eventsRaw = map['viewingEvents'] ?? const [];
    if (eventsRaw is! List) {
      return const MemberBackupParseResult(reason: '观看事件格式无效');
    }
    final events = <Map<String, dynamic>>[];
    for (final event in eventsRaw) {
      if (event is! Map) {
        return const MemberBackupParseResult(reason: '观看事件条目无效');
      }
      final eventMap = Map<String, dynamic>.from(event);
      if (!_safeNested(eventMap)) {
        return const MemberBackupParseResult(reason: '观看事件含受保护字段');
      }
      if (eventMap['memberId'] != memberId) {
        return const MemberBackupParseResult(reason: '观看事件属于其他成员');
      }
      events.add(eventMap);
    }

    final includeReminders = map['includeReminders'] == true;
    final reminderSettings = map['reminderSettings'];
    if (reminderSettings != null) {
      if (reminderSettings is! Map) {
        return const MemberBackupParseResult(reason: '提醒设置格式无效');
      }
      if (!_safeNested(Map<String, dynamic>.from(reminderSettings))) {
        return const MemberBackupParseResult(reason: '提醒设置含受保护字段');
      }
    }
    final statsStartAtMs = map['statsStartAtMs'];
    if (statsStartAtMs != null && statsStartAtMs is! int) {
      return const MemberBackupParseResult(reason: '统计起点无效');
    }

    return MemberBackupParseResult(
      document: MemberBackupDocument(
        memberId: memberId,
        exportedAtMs: exportedAtMs,
        favorites: parsedLists['favorites']!,
        history: parsedLists['history']!,
        deletedHistory: parsedLists['deletedHistory']!,
        episodeStates: parsedLists['episodeStates']!,
        bookmarks: parsedLists['bookmarks']!,
        followBook: followBook == null
            ? null
            : Map<String, dynamic>.from(followBook),
        subscriptionId: subscriptionId as String?,
        historyClearVersion: historyClearVersion as String?,
        viewingEvents: List<Map<String, dynamic>>.unmodifiable(events),
        includeReminders: includeReminders,
        reminderSettings: reminderSettings == null
            ? null
            : Map<String, dynamic>.from(reminderSettings),
        statsStartAtMs: statsStartAtMs as int?,
      ),
    );
  }

  /// 恢复预览：逐类数量与必须保持关闭的行为。
  MemberBackupPreview preview() {
    var deletionVersionsMissing = 0;
    for (final item in deletedHistory) {
      final version = item['deletedVersion'];
      if (version is! String || !_isHistoryVersion(version)) {
        deletionVersionsMissing++;
      }
    }
    return MemberBackupPreview(
      memberId: memberId,
      favorites: favorites.length,
      history: history.length,
      deletedHistory: deletedHistory.length,
      episodeStates: episodeStates.length,
      bookmarks: bookmarks.length,
      followGroups: followBook == null ? 0 : 1,
      viewingEvents: viewingEvents.length,
      includeReminders: includeReminders,
      hasStatsStart: statsStartAtMs != null,
      followSubscriptionId: followBook == null ? null : subscriptionId,
      deletionVersionsMissing: deletionVersionsMissing,
      hasHistoryClear: historyClearVersion != null,
    );
  }

  /// 去重后用于事务写入：同一 key / 事件 id 只保留最后一条。
  MemberBackupDocument deduped() => MemberBackupDocument(
    memberId: memberId,
    exportedAtMs: exportedAtMs,
    favorites: _dedupeBy(favorites, (item) => '${item['key']}'),
    history: _dedupeBy(history, (item) => '${item['key']}'),
    deletedHistory: _dedupeBy(deletedHistory, (item) => '${item['key']}'),
    episodeStates: _dedupeBy(episodeStates, (item) => '${item['key']}'),
    bookmarks: _dedupeBy(
      bookmarks,
      (item) => '${item['workId']}|${item['episodeId']}|${item['positionMs']}',
    ),
    followBook: followBook,
    subscriptionId: subscriptionId,
    historyClearVersion: historyClearVersion,
    viewingEvents: _dedupeBy(viewingEvents, (item) => '${item['id']}'),
    includeReminders: includeReminders,
    reminderSettings: reminderSettings,
    statsStartAtMs: statsStartAtMs,
  );

  static List<Map<String, dynamic>> _dedupeBy(
    List<Map<String, dynamic>> items,
    String Function(Map<String, dynamic>) keyOf,
  ) {
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final item in items.reversed) {
      if (!seen.add(keyOf(item))) continue;
      out.add(item);
    }
    return List<Map<String, dynamic>>.unmodifiable(out.reversed);
  }

  /// 版本号形如 `<16 位零填充毫秒>|<eventId>`，必须保留事件序号。
  static bool _isHistoryVersion(String value) =>
      RegExp(r'^\d{16}\|.+$').hasMatch(value);

  static bool _validItem(Map<String, dynamic> item, Set<String> allowed) {
    for (final key in item.keys) {
      if (!allowed.contains(key)) return false;
      if (_forbiddenKeys.contains(key.toLowerCase())) return false;
    }
    return true;
  }

  static bool _safeNested(Map<String, dynamic> map) {
    for (final entry in map.entries) {
      if (_forbiddenKeys.contains(entry.key.toLowerCase())) return false;
      final value = entry.value;
      if (value is Map) {
        if (!_safeNested(Map<String, dynamic>.from(value))) return false;
      } else if (value is List) {
        for (final item in value) {
          if (item is Map && !_safeNested(Map<String, dynamic>.from(item))) {
            return false;
          }
        }
      }
    }
    return true;
  }

  /// 旧格式（无 format/version，个人数据在顶层）迁移到 v1。
  static Map<String, dynamic>? _migrateLegacyV0(Map<String, dynamic> raw) {
    final memberId = raw['memberId'];
    if (memberId is! String || memberId.isEmpty) return null;
    List<dynamic> listOf(String key) {
      final value = raw[key];
      return value is List ? value : const [];
    }

    return {
      'format': kMemberBackupFormat,
      'version': kMemberBackupVersion,
      'memberId': memberId,
      'exportedAtMs': raw['exportedAtMs'] is int ? raw['exportedAtMs'] : 0,
      'lists': {
        'favorites': listOf('favorites'),
        'history': listOf('history'),
        'deletedHistory': listOf('deletedHistory'),
        'episodeStates': listOf('episodeStates'),
        'bookmarks': listOf('bookmarks'),
      },
      'viewingEvents': listOf('viewingEvents'),
      'includeReminders': false,
    };
  }
}

class MemberBackupPreview {
  const MemberBackupPreview({
    required this.memberId,
    required this.favorites,
    required this.history,
    required this.deletedHistory,
    required this.episodeStates,
    required this.bookmarks,
    required this.followGroups,
    required this.viewingEvents,
    required this.includeReminders,
    required this.hasStatsStart,
    this.followSubscriptionId,
    this.deletionVersionsMissing = 0,
    this.hasHistoryClear = false,
  });

  final String memberId;
  final int favorites;
  final int history;
  final int deletedHistory;
  final int episodeStates;
  final int bookmarks;
  final int followGroups;
  final int viewingEvents;
  final bool includeReminders;
  final bool hasStatsStart;

  /// 追剧分组原订阅；null 表示备份没有可靠归属，恢复必须跳过。
  final String? followSubscriptionId;
  final int deletionVersionsMissing;
  final bool hasHistoryClear;

  bool get followScopeMissing =>
      followGroups > 0 && followSubscriptionId == null;

  List<({String label, int count})> get categories => [
    (label: '收藏', count: favorites),
    (label: '观看历史', count: history),
    (label: '历史删除记录', count: deletedHistory),
    (label: '逐集状态', count: episodeStates),
    (label: '书签', count: bookmarks),
    if (followGroups > 0) (label: '追剧分组', count: followGroups),
    if (viewingEvents > 0) (label: '观看事件（按事件去重）', count: viewingEvents),
  ];

  List<String> get notes => [
    '只恢复该成员的个人数据，其他成员与设备账号不受影响',
    '不包含口令、凭据、临时播放地址与请求头',
    '导入不会自动授权系统通知，也不会放宽儿童限制或开启下载',
    if (includeReminders) '提醒设置随备份恢复，但不会自动获得通知权限',
    if (hasStatsStart) '年度统计只从备份标注的统计起点开始，不反推更早历史',
    if (followGroups > 0 && followSubscriptionId != null)
      '追剧分组恢复到导出时的订阅「$followSubscriptionId」，不会写入当前订阅',
    if (followScopeMissing) '追剧分组缺少订阅归属，恢复时将跳过，不会套用当前订阅',
    if (deletionVersionsMissing > 0)
      '有 $deletionVersionsMissing 条删除记录缺少完整版本，恢复时跳过并保留本地较新的删除信息',
    if (hasHistoryClear) '备份包含整库清空版本，恢复会按版本顺序阻止旧记录复活',
  ];
}
