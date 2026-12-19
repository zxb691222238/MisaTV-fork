// 01C-2 备份导入决策（纯 Dart；普通设置与沉浸设置共用）。
//
// 边界：
// - 在 BackupData.parse 归一化之前按原始备份来源检查四类个人数据；
// - 逐项校验元素关键字段与类型，混合好坏条目按整类损坏处理并拒绝导入；
// - Win-Box 令牌值必须是非空字符串，绝不把数字/对象 toString 后当凭据；
// - 合法显式空列表只有确认覆盖后才清空；缺失/未知格式保留本地。
import 'dart:convert';

enum BackupImportFormat { nativeMisa, winBoxBackup, winBoxUserConfig, unknown }

enum BackupFieldPresence { missing, explicitEmpty, present, corrupted }

enum BackupImportAction {
  keepLocal,
  clearLocal,
  replaceWithImported,
  rejectCorrupted,
  needsConfirmation,
}

class BackupCategoryDecision {
  const BackupCategoryDecision({
    required this.category,
    required this.presence,
    required this.action,
    this.importedValue = const [],
    this.reason,
  });

  final String category;
  final BackupFieldPresence presence;
  final BackupImportAction action;
  final List<dynamic> importedValue;
  final String? reason;

  @override
  String toString() =>
      'BackupCategoryDecision($category, ${presence.name}, ${action.name}${reason == null ? '' : ', $reason'})';
}

class BackupImportDecision {
  const BackupImportDecision({required this.format, required this.categories});

  final BackupImportFormat format;
  final List<BackupCategoryDecision> categories;

  BackupCategoryDecision byCategory(String category) =>
      categories.firstWhere((e) => e.category == category);

  bool get hasCorrupted =>
      categories.any((e) => e.action == BackupImportAction.rejectCorrupted);

  bool get formatKnown => format != BackupImportFormat.unknown;

  /// 是否允许进入确认 / 执行：未知格式或任一分类损坏一律拒绝。
  bool get canImport => formatKnown && !hasCorrupted;

  /// 脱敏预览行：只说保留 / 替换 N 条 / 清空 / 拒绝，不显示任何凭据内容。
  List<String> previewLines() {
    final lines = <String>[];
    lines.add('格式：${_formatLabel(format)}');
    for (final c in categories) {
      final label = _categoryLabel(c.category);
      switch (c.action) {
        case BackupImportAction.keepLocal:
          lines.add('$label：缺失或格式未携带 → 保留本地');
        case BackupImportAction.rejectCorrupted:
          lines.add('$label：内容损坏（${c.reason ?? 'invalid'}）→ 拒绝导入');
        case BackupImportAction.needsConfirmation:
          if (c.presence == BackupFieldPresence.explicitEmpty) {
            lines.add('$label：备份显式为空白 → 确认后清空本地');
          } else {
            lines.add('$label：备份含 ${c.importedValue.length} 条 → 确认后替换本地');
          }
        case BackupImportAction.clearLocal:
          lines.add('$label：确认清空本地');
        case BackupImportAction.replaceWithImported:
          lines.add('$label：将替换为导入的 ${c.importedValue.length} 条');
      }
    }
    return lines;
  }

  String get previewSummary => previewLines().join('\n');

  static String _formatLabel(BackupImportFormat format) => switch (format) {
    BackupImportFormat.nativeMisa => 'MisaTV 原生备份',
    BackupImportFormat.winBoxBackup => '旧版 Win-Box 备份',
    BackupImportFormat.winBoxUserConfig => '旧版 Win-Box user-config',
    BackupImportFormat.unknown => '无法识别的文件',
  };

  static String _categoryLabel(String category) => switch (category) {
    'favorites' => '收藏',
    'history' => '观看历史',
    'searchHistory' => '搜索历史',
    'driveAccounts' => '网盘账号',
    _ => category,
  };
}

class _FieldState {
  const _FieldState(this.presence, {this.value = const [], this.reason});

  final BackupFieldPresence presence;
  final List<dynamic> value;
  final String? reason;
}

class _SourceView {
  const _SourceView(
    this.format, {
    this.root,
    this.driveTokens,
    this.driveTokensCorrupted = false,
    this.unsupportedVersion = false,
  });

  final BackupImportFormat format;
  final Map<String, dynamic>? root;
  final Map<String, dynamic>? driveTokens;
  final bool driveTokensCorrupted;
  final bool unsupportedVersion;
}

/// 四个本地个人数据类别（与 AppState.restoreBackupData 的替换项对应）。
const List<String> kBackupProtectedCategories = [
  'favorites',
  'history',
  'searchHistory',
  'driveAccounts',
];

Map<String, dynamic>? _decodeMap(dynamic raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
  }
  return null;
}

Map<String, dynamic>? _decodeUserConfig(dynamic raw) {
  final map = _decodeMap(raw);
  if (map == null) return null;
  if (map.containsKey('sources') || map.containsKey('profiles')) return map;
  if (map.containsKey('user-config')) {
    return _decodeMap(map['user-config']);
  }
  return null;
}

_SourceView _parseSource(String rawText) {
  dynamic decoded;
  try {
    decoded = jsonDecode(rawText);
  } catch (_) {
    return const _SourceView(BackupImportFormat.unknown);
  }
  if (decoded is! Map) {
    return const _SourceView(BackupImportFormat.unknown);
  }
  final map = Map<String, dynamic>.from(decoded);
  if (map['kind'] == 'kniephos-backup' || map['format'] == 'kniephos-backup') {
    final versionRaw = map['version'];
    final version = versionRaw is num ? versionRaw.toInt() : null;
    final unsupported = version == null || version < 1 || version > 1;
    return _SourceView(
      BackupImportFormat.nativeMisa,
      root: map,
      unsupportedVersion: unsupported,
    );
  }
  if (map['kind'] == 'win-box-backup' || map['app'] == 'win-box') {
    final settings = map['settings'] is Map
        ? Map<String, dynamic>.from(map['settings'] as Map)
        : null;
    final userConfig = _decodeUserConfig(settings?['userConfig']);
    final tokensRaw = settings?['driveTokens'];
    final bool tokensCorrupted = switch (tokensRaw) {
      null => false,
      Map() => false,
      _ => true,
    };
    final tokens = tokensRaw is Map
        ? Map<String, dynamic>.from(tokensRaw)
        : null;
    return _SourceView(
      BackupImportFormat.winBoxBackup,
      root: userConfig,
      driveTokens: tokens,
      driveTokensCorrupted: tokensCorrupted,
    );
  }
  final userConfig = _decodeUserConfig(map);
  if (userConfig != null) {
    return _SourceView(BackupImportFormat.winBoxUserConfig, root: userConfig);
  }
  return const _SourceView(BackupImportFormat.unknown);
}

bool _isNonEmptyString(dynamic v) => v is String && v.trim().isNotEmpty;

bool _isOptionalString(dynamic v) => v == null || v is String;

bool _isOptionalNum(dynamic v) => v == null || v is num;

bool _isOptionalBool(dynamic v) => v == null || v is bool;

bool _validFavoriteItem(dynamic raw) {
  if (raw is! Map) return false;
  if (!_isNonEmptyString(raw['key'])) return false;
  if (raw.containsKey('name') && !_isOptionalString(raw['name'])) return false;
  if (!_isOptionalNum(raw['createdAt'])) return false;
  if (!_isOptionalNum(raw['updatedAt'])) return false;
  if (raw.containsKey('hasUpdate') && !_isOptionalBool(raw['hasUpdate'])) {
    return false;
  }
  for (final field in const [
    'sourceKey',
    'sourceName',
    'vodId',
    'pic',
    'remarks',
    'year',
    'type',
    'title',
    'note',
    'updateSignature',
    'updateNote',
  ]) {
    if (raw.containsKey(field) && raw[field] != null && raw[field] is! String) {
      return false;
    }
  }
  return true;
}

bool _validHistoryItem(dynamic raw) {
  if (raw is! Map) return false;
  if (!_isNonEmptyString(raw['key'])) return false;
  if (raw['name'] is! String) return false;
  if (!_isOptionalNum(raw['updatedAt'])) return false;
  for (final field in const ['episodeIndex', 'positionMs', 'durationMs']) {
    final v = raw[field];
    if (v != null) {
      if (v is! num) return false;
      if (v < 0) return false;
      if (v != v.roundToDouble() && v is double) return false;
    }
  }
  if (raw['headers'] != null && raw['headers'] is! Map) {
    return false;
  }
  for (final field in const [
    'sourceKey',
    'sourceName',
    'vodId',
    'detailRequestId',
    'pic',
    'remarks',
    'flag',
    'episodeName',
    'url',
    'rawUrl',
  ]) {
    if (raw.containsKey(field) && raw[field] != null && raw[field] is! String) {
      return false;
    }
  }
  return true;
}

bool _validSearchHistoryItem(dynamic raw) =>
    raw is String && raw.trim().isNotEmpty;

bool _validDriveAccountItem(dynamic raw) {
  if (raw is! Map) return false;
  if (!_isNonEmptyString(raw['provider'])) return false;
  final cookie = raw['cookie'];
  if (cookie != null && cookie is! String) return false;
  if (raw.containsKey('username') &&
      raw['username'] != null &&
      raw['username'] is! String) {
    return false;
  }
  if (raw.containsKey('updatedAt') &&
      raw['updatedAt'] != null &&
      raw['updatedAt'] is! num) {
    return false;
  }
  final extraRaw = raw['extra'];
  if (extraRaw != null && extraRaw is! Map) return false;
  final extra = <String, String>{};
  if (extraRaw is Map) {
    for (final entry in extraRaw.entries) {
      if (entry.key is! String || entry.value is! String) return false;
      extra[(entry.key as String).trim()] = entry.value as String;
    }
  }
  // 有效凭据：非空 cookie 或 extra 中的非空 token（例如 UC TV 令牌）。
  final hasCookie = cookie is String && cookie.trim().isNotEmpty;
  final hasToken =
      (extra['token']?.trim().isNotEmpty ?? false) ||
      (extra['cookie']?.trim().isNotEmpty ?? false);
  if (!hasCookie && !hasToken) return false;
  return true;
}

_FieldState _inspectNativeList(
  Map<String, dynamic> root,
  String key,
  bool Function(dynamic item) validItem,
) {
  if (!root.containsKey(key)) {
    return const _FieldState(
      BackupFieldPresence.missing,
      reason: 'fieldMissing',
    );
  }
  final value = root[key];
  if (value is! List) {
    return const _FieldState(
      BackupFieldPresence.corrupted,
      reason: 'fieldNotList',
    );
  }
  for (final item in value) {
    if (!validItem(item)) {
      return const _FieldState(
        BackupFieldPresence.corrupted,
        reason: 'invalidItem',
      );
    }
  }
  if (value.isEmpty) {
    return const _FieldState(
      BackupFieldPresence.explicitEmpty,
      reason: 'explicitEmptyList',
    );
  }
  return _FieldState(
    BackupFieldPresence.present,
    value: List<dynamic>.from(value),
  );
}

_FieldState _inspectWinBoxDriveAccounts(_SourceView source) {
  if (source.driveTokensCorrupted) {
    return const _FieldState(
      BackupFieldPresence.corrupted,
      reason: 'winBoxTokensNotMap',
    );
  }
  final tokens = source.driveTokens;
  if (tokens == null) {
    // Win-Box 没有令牌：旧解析函数会补空列表，但来源里没有这个数据，必须保留本地。
    return const _FieldState(
      BackupFieldPresence.missing,
      reason: 'winBoxNoTokens',
    );
  }
  if (tokens.isEmpty) {
    return const _FieldState(
      BackupFieldPresence.missing,
      reason: 'winBoxNoTokens',
    );
  }
  final accounts = <Map<String, dynamic>>[];
  for (final entry in tokens.entries) {
    final provider = entry.key;
    final rawValue = entry.value;
    if (!_isNonEmptyString(provider)) {
      return const _FieldState(
        BackupFieldPresence.corrupted,
        reason: 'winBoxProviderInvalid',
      );
    }
    // 绝不把非字符串值 toString 后当令牌。
    if (rawValue is! String) {
      return const _FieldState(
        BackupFieldPresence.corrupted,
        reason: 'winBoxTokenNotString',
      );
    }
    final cookie = rawValue.trim();
    if (cookie.isEmpty) {
      return const _FieldState(
        BackupFieldPresence.corrupted,
        reason: 'winBoxTokenEmpty',
      );
    }
    accounts.add({'provider': provider.trim(), 'cookie': cookie});
  }
  if (accounts.isEmpty) {
    return const _FieldState(
      BackupFieldPresence.missing,
      reason: 'winBoxNoTokens',
    );
  }
  return _FieldState(BackupFieldPresence.present, value: accounts);
}

BackupCategoryDecision _decideCategory({
  required String category,
  required _FieldState field,
  required bool overwriteConfirmed,
}) {
  switch (field.presence) {
    case BackupFieldPresence.missing:
      return BackupCategoryDecision(
        category: category,
        presence: field.presence,
        action: BackupImportAction.keepLocal,
        reason: field.reason ?? 'fieldMissing',
      );
    case BackupFieldPresence.corrupted:
      return BackupCategoryDecision(
        category: category,
        presence: field.presence,
        action: BackupImportAction.rejectCorrupted,
        reason: field.reason ?? 'invalidField',
      );
    case BackupFieldPresence.explicitEmpty:
      if (!overwriteConfirmed) {
        return BackupCategoryDecision(
          category: category,
          presence: field.presence,
          action: BackupImportAction.needsConfirmation,
          reason: 'explicitEmptyNeedsOverwriteConfirm',
        );
      }
      return BackupCategoryDecision(
        category: category,
        presence: field.presence,
        action: BackupImportAction.clearLocal,
        reason: 'explicitEmptyConfirmed',
      );
    case BackupFieldPresence.present:
      if (!overwriteConfirmed) {
        return BackupCategoryDecision(
          category: category,
          presence: field.presence,
          action: BackupImportAction.needsConfirmation,
          reason: 'overwriteNeedsConfirm',
        );
      }
      return BackupCategoryDecision(
        category: category,
        presence: field.presence,
        action: BackupImportAction.replaceWithImported,
        importedValue: field.value,
      );
  }
}

/// 纯函数：在归一化之前按原始备份来源判断四类本地数据该如何处理。
BackupImportDecision decideBackupImport({
  required String rawBackupText,
  required bool overwriteConfirmed,
}) {
  final source = _parseSource(rawBackupText);
  final categories = <BackupCategoryDecision>[];
  for (final category in kBackupProtectedCategories) {
    _FieldState field;
    if (source.unsupportedVersion) {
      field = const _FieldState(
        BackupFieldPresence.corrupted,
        reason: 'unsupportedVersion',
      );
    } else if (source.format == BackupImportFormat.nativeMisa &&
        source.root != null) {
      switch (category) {
        case 'favorites':
          field = _inspectNativeList(
            source.root!,
            category,
            _validFavoriteItem,
          );
        case 'history':
          field = _inspectNativeList(source.root!, category, _validHistoryItem);
        case 'searchHistory':
          field = _inspectNativeList(
            source.root!,
            category,
            _validSearchHistoryItem,
          );
        case 'driveAccounts':
          field = _inspectNativeList(
            source.root!,
            category,
            _validDriveAccountItem,
          );
        default:
          field = const _FieldState(
            BackupFieldPresence.missing,
            reason: 'unsupportedCategory',
          );
      }
    } else if (source.format == BackupImportFormat.winBoxBackup) {
      if (category == 'driveAccounts') {
        field = _inspectWinBoxDriveAccounts(source);
      } else {
        // 旧 Win-Box 备份不携带收藏/历史/搜索；归一化补出的空列表不代表清空。
        field = const _FieldState(
          BackupFieldPresence.missing,
          reason: 'winBoxFormatHasNoSuchField',
        );
      }
    } else if (source.format == BackupImportFormat.winBoxUserConfig) {
      field = const _FieldState(
        BackupFieldPresence.missing,
        reason: 'userConfigFormatHasNoSuchField',
      );
    } else {
      field = const _FieldState(
        BackupFieldPresence.missing,
        reason: 'unknownOrInvalidBackup',
      );
    }
    categories.add(
      _decideCategory(
        category: category,
        field: field,
        overwriteConfirmed: overwriteConfirmed,
      ),
    );
  }
  return BackupImportDecision(format: source.format, categories: categories);
}

/// 把决策应用到本地合成数据；未确认/缺失/损坏一律保留本地，重复应用结果一致。
Map<String, List<dynamic>> applyBackupImportDecision({
  required Map<String, List<dynamic>> localData,
  required BackupImportDecision decision,
}) {
  final next = <String, List<dynamic>>{
    for (final entry in localData.entries)
      entry.key: List<dynamic>.from(entry.value),
  };
  for (final category in decision.categories) {
    switch (category.action) {
      case BackupImportAction.keepLocal:
      case BackupImportAction.rejectCorrupted:
      case BackupImportAction.needsConfirmation:
        break;
      case BackupImportAction.clearLocal:
        next[category.category] = [];
      case BackupImportAction.replaceWithImported:
        next[category.category] = List<dynamic>.from(category.importedValue);
    }
  }
  return next;
}

/// 生成交给真实恢复函数的数据：缺失/损坏/未确认的分类从 payload 中移除（保留本地），
/// 合法显式空且已确认的分类写入空列表（清空），确认后的替换写入导入值。
Map<String, dynamic> prepareBackupRestoreData({
  required Map<String, dynamic> normalizedData,
  required BackupImportDecision decision,
}) {
  final out = Map<String, dynamic>.from(normalizedData);
  for (final category in decision.categories) {
    switch (category.action) {
      case BackupImportAction.keepLocal:
      case BackupImportAction.rejectCorrupted:
      case BackupImportAction.needsConfirmation:
        out.remove(category.category);
      case BackupImportAction.clearLocal:
        out[category.category] = <dynamic>[];
      case BackupImportAction.replaceWithImported:
        out[category.category] = List<dynamic>.from(category.importedValue);
    }
  }
  return out;
}
